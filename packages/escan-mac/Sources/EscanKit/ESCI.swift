import Foundation

/// Fixed capabilities of the scanner, read once with FS I and ESC f.
public struct Device: Sendable, Equatable {
  public var product: String
  public var commandLevel: String
  public var opticalDPI: Int
  public var minDPI: Int
  public var maxDPI: Int
  /// Bed width in pixels at `opticalDPI`.
  public var flatbedPixels: Int
  /// Bed height in lines at `opticalDPI`.
  public var flatbedLines: Int

  public init(
    product: String, commandLevel: String, opticalDPI: Int, minDPI: Int, maxDPI: Int,
    flatbedPixels: Int, flatbedLines: Int
  ) {
    self.product = product
    self.commandLevel = commandLevel
    self.opticalDPI = opticalDPI
    self.minDPI = minDPI
    self.maxDPI = maxDPI
    self.flatbedPixels = flatbedPixels
    self.flatbedLines = flatbedLines
  }

  public var widthMM: Double { Double(flatbedPixels) / Double(opticalDPI) * 25.4 }
  public var heightMM: Double { Double(flatbedLines) / Double(opticalDPI) * 25.4 }

  /// The product string is only a USB id ("PID 0852"), which means nothing to a
  /// user, so the one model this tool targets gets its marketing name.
  public var displayName: String {
    if product.contains("0852") { return "EPSON PX710W" }
    return product.isEmpty ? "Epson scanner" : product
  }
}

/// One scan request. Geometry is in pixels at `dpi`.
public struct ScanParameters: Sendable, Equatable {
  public var dpi: Int
  public var color: Bool
  public var x: Int
  public var y: Int
  public var width: Int
  public var height: Int
  /// Applied by the scanner through uploaded lookup tables: doing it on the
  /// device keeps the precision of its higher-bit ADC, which a gamma applied
  /// afterwards to 8-bit data would lose (banding in shadows).
  public var gamma: Double

  public init(dpi: Int, color: Bool, x: Int, y: Int, width: Int, height: Int, gamma: Double) {
    self.dpi = dpi
    self.color = color
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.gamma = gamma
  }

  public var bytesPerPixel: Int { color ? 3 : 1 }
}

public enum ScanEvent: Sendable, Equatable {
  case warmingUp
  case progress(done: Int, total: Int)
}

public enum ScanError: Error, Equatable, LocalizedError {
  case cancelled
  case rejected(command: String, reply: UInt8)
  case implausibleIdentify
  case deviceError(code: UInt8, block: Int)
  case cannotStart(status: UInt8)
  case warmUpTimedOut
  case implausibleBlocks

  public var errorDescription: String? {
    switch self {
    case .cancelled:
      return "The scan was cancelled."
    case .rejected(let command, let reply):
      return "The scanner rejected \(command) (reply 0x\(String(reply, radix: 16)))."
    case .implausibleIdentify:
      return "The device did not answer like an Epson scanner."
    case .deviceError(let code, let block):
      return "The scanner reported error 0x\(String(code, radix: 16)) in block \(block)."
    case .cannotStart:
      return "The scanner cannot start. Check the lid and that no other job is running."
    case .warmUpTimedOut:
      return "The scanner did not finish warming up."
    case .implausibleBlocks:
      return "The device announced a scan size that does not match the requested area."
    }
  }
}

/// ESC/I "FS" extended command sequence, as VueScan sends it to the PX710W.
public enum ESCI {
  /// Hard-coded: every PX710W reports the same list and other values are
  /// silently rounded by the firmware.
  public static let resolutions = [75, 150, 300, 600, 1200, 2400]

  private static let esc: UInt8 = 0x1b
  private static let fs: UInt8 = 0x1c
  private static let ack: UInt8 = 0x06
  private static let can: UInt8 = 0x18

  private static let statusFatal: UInt8 = 0x80
  private static let statusWarmingUp: UInt8 = 0x02  // FS F byte 0
  private static let blockCancelRequested: UInt8 = 0x10
  private static let fsGHeaderLength = 14
  private static let fsILength = 0x50
  private static let escFLength = 4 + 0x2a
  private static let warmUpDeadline = Duration.seconds(180)
  private static let maxStartRetries = 3

  private static func ascii(_ c: Character) -> UInt8 { c.asciiValue! }

  private static func le32(_ bytes: ArraySlice<UInt8>) -> Int {
    bytes.reversed().reduce(0) { ($0 << 8) | Int($1) }
  }

  public static func identify(_ t: any Transactor) async throws -> Device {
    let b = try await t.transact([fs, ascii("I")], replyLength: fsILength)
    // The values come from whoever answers on the LAN. Geometry.parameters scales
    // the bed by dpi / opticalDPI, so a tiny opticalDPI or a huge bed would make
    // the size maths overflow or drive terabyte allocations. Bound them to what a
    // real flatbed reports: a bed of at most 40 inches at the optical resolution.
    guard b.count >= fsILength else { throw ScanError.implausibleIdentify }
    let optical = le32(b[4..<8])
    let pixels = le32(b[20..<24])
    let lines = le32(b[24..<28])
    guard (300...4800).contains(optical),
      (1...(optical * 40)).contains(pixels), (1...(optical * 40)).contains(lines)
    else { throw ScanError.implausibleIdentify }
    // ESC f carries the product id string ("PID 0852") in a fixed slot. A
    // failure only loses the name, so it does not abort identification.
    var product = ""
    if let f = try? await t.transact([esc, ascii("f")], replyLength: escFLength),
      f.count >= escFLength
    {
      product = String(decoding: f[(4 + 26)..<(4 + 42)], as: UTF8.self)
        .trimmingCharacters(in: .whitespaces)
    }
    return Device(
      product: product,
      commandLevel: String(decoding: b[0..<2], as: UTF8.self),
      opticalDPI: le32(b[4..<8]),
      minDPI: le32(b[8..<12]),
      maxDPI: le32(b[12..<16]),
      flatbedPixels: le32(b[20..<24]),
      flatbedLines: le32(b[24..<28]))
  }

  /// Lookup table encoding linear sensor values with the given gamma (2.2
  /// matches what VueScan uploads to this scanner).
  public static func gammaTable(_ gamma: Double) -> [UInt8] {
    (0..<256).map { UInt8((255 * pow(Double($0) / 255, 1 / gamma)).rounded()) }
  }

  /// The 64-byte FS W parameter block.
  public static func encodeParameters(_ p: ScanParameters) -> [UInt8] {
    var b = [UInt8](repeating: 0, count: 64)
    func put(_ v: Int, at i: Int) {
      for k in 0..<4 { b[i + k] = UInt8((v >> (8 * k)) & 0xff) }
    }
    put(p.dpi, at: 0)  // main (horizontal) resolution
    put(p.dpi, at: 4)  // sub (vertical) resolution
    put(p.x, at: 8)
    put(p.y, at: 12)
    put(p.width, at: 16)
    put(p.height, at: 20)
    b[24] = p.color ? 0x13 : 0x00  // 24-bit pixel-interleaved RGB / gray
    b[25] = 8  // bits per sample
    b[26] = 0  // option unit: flatbed
    b[27] = 1  // scan mode, as sent by VueScan
    b[28] = 8  // lines per block: small blocks keep progress and cancel responsive
    b[29] = 0x03  // gamma: use the uploaded user tables
    b[30] = 0  // brightness: neutral
    b[31] = 0x80  // color correction: user-defined (identity, no ESC m sent)
    return b
  }

  /// Runs one scan and returns the whole image as packed rows (RGB or gray, 8
  /// bits per sample). Task cancellation stops the scanner at the next block.
  public static func scan(
    _ t: any Transactor,
    _ p: ScanParameters,
    warmUpPollInterval: Duration = .seconds(1),
    onEvent: @Sendable (ScanEvent) async -> Void
  ) async throws -> [UInt8] {
    try await uploadGamma(t, p)
    try await expectAck(t, "FS W", [fs, ascii("W")])
    try await expectAck(t, "scan parameters", encodeParameters(p))
    // Defence in depth: never let an overflowing product reach the block check.
    let (area, o1) = p.width.multipliedReportingOverflow(by: p.height)
    let (expectedBytes, o2) = area.multipliedReportingOverflow(by: p.bytesPerPixel)
    guard !o1, !o2 else { throw ScanError.implausibleBlocks }
    let blocks = try await start(
      t, expectedBytes: expectedBytes, rowBytes: p.width * p.bytesPerPixel,
      pollInterval: warmUpPollInterval, onEvent: onEvent)

    var pixels: [UInt8] = []
    // FS G only returned the block header; the first block must be pulled
    // explicitly with an empty payload, later ones are requested by the ACK.
    var payload: [UInt8] = []
    for i in 0..<blocks.total {
      let n = blocks.size(of: i)
      let b: [UInt8]
      do {
        b = try await t.transact(payload, replyLength: n + 1)
      } catch is CancellationError {
        // Cancelled mid-block: the scanner is still pushing data, so it must get
        // CAN before the caller unlocks and closes the socket.
        await sendCancel(t)
        throw ScanError.cancelled
      }
      let flags = b[n]
      if flags & statusFatal != 0 {
        throw ScanError.deviceError(code: flags, block: i + 1)
      }
      pixels += b[..<n]
      await onEvent(.progress(done: i + 1, total: blocks.total))
      if Task.isCancelled || flags & blockCancelRequested != 0 {
        // CAN replaces the ACK: the scanner stops and parks the head.
        await sendCancel(t)
        throw ScanError.cancelled
      }
      payload = [ack]
    }
    return pixels
  }

  /// Best-effort CAN. Runs detached because the scanning task is usually already
  /// cancelled, and the transport would abort the exchange before reading the reply.
  private static func sendCancel(_ t: any Transactor) async {
    let cancelByte = can
    await Task.detached { _ = try? await t.transact([cancelByte], replyLength: 1) }.value
  }

  private static func expectAck(_ t: any Transactor, _ what: String, _ payload: [UInt8])
    async throws
  {
    let r = try await t.transact(payload, replyLength: 1)
    guard r.first == ack else { throw ScanError.rejected(command: what, reply: r.first ?? 0) }
  }

  private static func uploadGamma(_ t: any Transactor, _ p: ScanParameters) async throws {
    let table = gammaTable(p.gamma)
    // 'M' is the single table used for gray scans.
    let channels: [Character] = p.color ? ["R", "G", "B"] : ["M"]
    for ch in channels {
      try await expectAck(t, "ESC z", [esc, ascii("z")])
      try await expectAck(t, "gamma table", [ascii(ch)] + table)
    }
  }

  /// Block layout announced by FS G: `count` full blocks of `size` bytes, then
  /// one shorter block of `last` bytes when `last` is not zero. Kept as three
  /// numbers rather than a list of sizes so a large count costs no memory.
  private struct BlockLayout {
    let size: Int
    let count: Int
    let last: Int
    var total: Int { count + (last > 0 ? 1 : 0) }
    func size(of index: Int) -> Int { index < count ? size : last }
  }

  /// Issues FS G and returns the block layout. The first FS G after idle fails
  /// with a fatal status while the lamp warms up; FS F then reports "warming
  /// up" until ready, after which FS G is retried (as seen in VueScan's log).
  private static func start(
    _ t: any Transactor, expectedBytes: Int, rowBytes: Int, pollInterval: Duration,
    onEvent: @Sendable (ScanEvent) async -> Void
  ) async throws -> BlockLayout {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: warmUpDeadline)
    var announced = false
    for attempt in 0... {
      let h = try await t.transact([fs, ascii("G")], replyLength: fsGHeaderLength)
      if h[1] & statusFatal == 0 {
        let size = le32(h[2..<6])
        let count = le32(h[6..<10])
        let last = le32(h[10..<14])
        // The geometry comes from the network: check it against the size the
        // requested area implies before it drives the read loop. Multiplying
        // in a wider-than-needed Int cannot overflow (u32 * u32 fits in 64 bits).
        // A real scanner fills every full block with whole rows, so a block
        // smaller than one row can only come from a hostile or broken device
        // trying to force millions of round trips; requiring a whole row caps
        // the block count at the number of rows.
        guard size >= rowBytes, size > 0, size <= ScannerConnection.maxPacketSize,
          last <= ScannerConnection.maxPacketSize,
          size * count + last == expectedBytes
        else { throw ScanError.implausibleBlocks }
        return BlockLayout(size: size, count: count, last: last)
      }
      if attempt >= maxStartRetries { throw ScanError.cannotStart(status: h[1]) }
      if !announced {
        announced = true
        await onEvent(.warmingUp)
      }
      try await waitReady(t, pollInterval: pollInterval, clock: clock, deadline: deadline)
    }
    fatalError("unreachable")
  }

  private static func waitReady(
    _ t: any Transactor, pollInterval: Duration, clock: ContinuousClock,
    deadline: ContinuousClock.Instant
  ) async throws {
    while true {
      let s = try await t.transact([fs, ascii("F")], replyLength: 16)
      if s[0] & statusWarmingUp == 0 { return }
      if clock.now > deadline { throw ScanError.warmUpTimedOut }
      // No CAN here: nothing has been started on the scanner yet. The sleep
      // itself throws on cancellation.
      do {
        try await Task.sleep(for: pollInterval)
      } catch {
        throw ScanError.cancelled
      }
    }
  }
}
