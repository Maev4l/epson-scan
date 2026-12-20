import Foundation

/// A bidirectional byte pipe to the scanner. Kept as a protocol so the framing
/// logic can be tested against a scripted fake instead of a real socket.
public protocol ByteStream: Sendable {
  func send(_ bytes: [UInt8]) async throws
  /// Returns exactly `count` bytes or throws; never a short read.
  func receive(exactly count: Int) async throws -> [UInt8]
  func close() async
}

/// One request/reply exchange with the scanner. Higher layers (ESC/I) depend on
/// this instead of the concrete connection so they can be tested without hardware.
public protocol Transactor: Sendable {
  func transact(_ payload: [UInt8], replyLength: Int) async throws -> [UInt8]
}

public enum TransportError: Error, Equatable, LocalizedError {
  case unreachable(host: String, reason: String)
  case timedOut
  case lockRefused(reply: [UInt8])
  case badHeader([UInt8])
  case packetTooLarge(Int)
  case invalidReplyLength
  case connectionClosed

  public var errorDescription: String? {
    switch self {
    case .unreachable(let host, let reason):
      return "Cannot reach the scanner at \(host): \(reason)"
    case .timedOut:
      return "The scanner stopped responding (timed out)."
    case .lockRefused:
      // A refused lock is the scanner's way of saying someone else holds it;
      // say so instead of showing a protocol detail the user cannot act on.
      return "The scanner is in use by another computer."
    case .badHeader:
      return "The scanner sent an unexpected reply."
    case .packetTooLarge(let size):
      return "The scanner sent an oversized packet (\(size) bytes)."
    case .invalidReplyLength:
      return "Internal error: a scanner command must ask for a positive reply length."
    case .connectionClosed:
      return "The scanner closed the connection."
    }
  }
}

/// An exclusive (locked) session with a networked Epson scanner on TCP 1865.
///
/// Every message in both directions is wrapped in a 12-byte header starting with
/// "IS". A request that expects an answer carries an extra 8-byte block with the
/// reply size, because the scanner never volunteers data.
public actor ScannerConnection: Transactor {
  public static let defaultPort: UInt16 = 1865

  private static let headerLength = 12
  // A corrupt length must not make us allocate gigabytes; the largest real
  // reply is one scan block, far below this bound.
  static let maxPacketSize = 64 << 20
  private static let magic: [UInt8] = [0x49, 0x53]  // "IS"

  // 0x2000 carries a raw ESC/I command; lock and unlock reserve the scanner so
  // another computer cannot interleave commands mid-scan.
  private static let cmdData: UInt16 = 0x2000
  private static let cmdLock: UInt16 = 0x2100
  private static let cmdUnlock: UInt16 = 0x2101
  private static let ack: UInt8 = 0x06

  private let stream: any ByteStream
  // Bytes of a packet beyond what the current exchange asked for. The next
  // exchange consumes them first; dropping them would desynchronise the stream.
  // Bounded by maxPacketSize because every packet is.
  private var pending: [UInt8] = []

  /// Wraps a stream without the greeting/lock handshake.
  public init(stream: any ByteStream) {
    self.stream = stream
  }

  /// Connects over TCP, then performs the greeting + lock handshake. `timeout`
  /// bounds each network exchange, not the session: a 2400 dpi scan can take minutes.
  public static func open(host: String, timeout: Duration) async throws -> ScannerConnection {
    let stream = try await TCPStream.connect(host: host, port: defaultPort, timeout: timeout)
    return try await open(stream: stream)
  }

  /// Drains the scanner's greeting and locks it. Closes the stream on failure so
  /// a refused lock does not leave a dangling socket.
  public static func open(stream: any ByteStream) async throws -> ScannerConnection {
    let connection = ScannerConnection(stream: stream)
    do {
      try await connection.handshake()
    } catch {
      await stream.close()
      throw error
    }
    return connection
  }

  private func handshake() async throws {
    // The scanner speaks first with an unsolicited greeting; it must be drained
    // or it would be mistaken for the reply to our first command.
    _ = try await readPacket()
    try await writePacket(command: Self.cmdLock, payload: [0x01], replyLength: 0)
    let reply = try await readPacket()
    guard reply == [Self.ack] else { throw TransportError.lockRefused(reply: reply) }
  }

  /// Sends one ESC/I payload (possibly empty, to pull more of a previous reply)
  /// and returns exactly `replyLength` bytes. The protocol cannot send a command
  /// without stating the reply size, hence the positive-length requirement.
  public func transact(_ payload: [UInt8], replyLength: Int) async throws -> [UInt8] {
    guard replyLength > 0 else { throw TransportError.invalidReplyLength }
    // reserveCapacity below runs before any byte arrives; without this bound a
    // caller fed by a hostile reply could request gigabytes (or overflow the u32).
    guard replyLength <= Self.maxPacketSize else {
      throw TransportError.packetTooLarge(replyLength)
    }
    // Checked before the write: after Cancel, a command such as FS G would still
    // reach the scanner and start a scan, but the CancellationError would escape
    // outside the block loop, so no CAN would be sent before the unlock.
    try Task.checkCancellation()
    try await writePacket(command: Self.cmdData, payload: payload, replyLength: replyLength)

    var out: [UInt8] = []
    out.reserveCapacity(replyLength)

    // Surplus from the previous exchange comes first.
    let carried = min(pending.count, replyLength)
    out += pending[..<carried]
    pending.removeFirst(carried)

    // A large reply is not guaranteed to fit in one packet.
    while out.count < replyLength {
      // A stalled or hostile peer can trickle packets forever; this is the only
      // point where Cancel and quit can break out of the exchange.
      try Task.checkCancellation()
      let packet = try await readPacket(allowEmpty: false)
      let needed = replyLength - out.count
      out += packet.prefix(needed)
      if packet.count > needed { pending = Array(packet[needed...]) }
    }
    return out
  }

  /// Releases the scanner lock (best effort) and closes the stream. A scanner
  /// left locked refuses other clients until it notices the dropped connection.
  public func close() async {
    try? await writePacket(command: Self.cmdUnlock, payload: [], replyLength: 0)
    await stream.close()
  }

  private func writePacket(command: UInt16, payload: [UInt8], replyLength: Int) async throws {
    var packet = Self.magic
    packet += Self.bigEndian(command)
    // Bytes 4-5 are the header length (12); the scanner rejects other values.
    packet += [0x00, 0x0c]
    if replyLength > 0 {
      packet += Self.bigEndian(UInt32(payload.count + 8))
      packet += [0x00, 0x00]
      packet += Self.bigEndian(UInt32(payload.count))
      packet += Self.bigEndian(UInt32(replyLength))
    } else {
      packet += Self.bigEndian(UInt32(payload.count))
      packet += [0x00, 0x00]
    }
    packet += payload
    try await stream.send(packet)
  }

  /// An empty payload is legal only for the greeting; as part of a reply it
  /// would make no progress, so a peer sending them could hold the loop forever.
  private func readPacket(allowEmpty: Bool = true) async throws -> [UInt8] {
    let header = try await stream.receive(exactly: Self.headerLength)
    guard Array(header[0..<2]) == Self.magic else { throw TransportError.badHeader(header) }
    let size = header[6..<10].reduce(0) { ($0 << 8) | Int($1) }
    guard size <= Self.maxPacketSize else { throw TransportError.packetTooLarge(size) }
    if size == 0 {
      guard allowEmpty else { throw TransportError.badHeader(header) }
      return []
    }
    return try await stream.receive(exactly: size)
  }

  private static func bigEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value.bigEndian) { Array($0) }
  }
}
