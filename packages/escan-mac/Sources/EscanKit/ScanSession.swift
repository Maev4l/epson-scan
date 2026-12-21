import CoreGraphics
import Foundation
import Observation

/// Model behind the main window: settings, scanner status, the running
/// operation and the messages the UI shows. No SwiftUI, so it is tested directly.
@MainActor @Observable
public final class ScanSession {
  public enum ConnectionStatus: Equatable {
    case checking
    case ready(Device)
    case unreachable(String)
  }

  public enum Phase: Equatable {
    case starting
    case warmingUp
    case progress(Double)
  }

  public enum Activity: Equatable {
    case idle
    case previewing(Phase)
    case scanning(Phase)
  }

  public enum Banner: Equatable {
    case saved(URL)
    case failed(String)
    case cancelled

    /// Only banners about a scan that did not produce a file carry Dismiss; the saved
    /// banner offers Show in Finder alone and goes away with the next operation.
    public var isDismissable: Bool {
      if case .saved = self { return false }
      return true
    }
  }

  public var settings: ScanSettings {
    didSet {
      guard settings != oldValue else { return }
      persist()
      if settings.host != oldValue.host || settings.timeoutSeconds != oldValue.timeoutSeconds {
        startConnect()
      }
    }
  }

  public private(set) var status: ConnectionStatus = .checking
  public private(set) var activity: Activity = .idle
  public private(set) var previewImage: CGImage?
  public private(set) var banner: Banner?

  @ObservationIgnored private let service: any ScannerService
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private var operation: Task<Void, Never>?
  @ObservationIgnored private var connectTask: Task<Void, Never>?
  /// Lets a superseded connect() (the host changed meanwhile) drop its answer.
  @ObservationIgnored private var connectGeneration = 0
  /// Kept across re-checks so the outline and labels do not vanish while checking.
  private var lastDevice: Device?
  private var lockRefused = false
  /// A check requested while an operation holds the scanner lock; it runs when that ends.
  @ObservationIgnored private var recheckPending = false

  private static let settingsKey = "settings"
  private static let port = ScannerConnection.defaultPort

  public init(
    service: any ScannerService, defaults: UserDefaults = .standard,
    now: @escaping () -> Date = Date.init
  ) {
    self.service = service
    self.defaults = defaults
    self.now = now
    if let data = defaults.data(forKey: Self.settingsKey),
      let saved = try? JSONDecoder().decode(ScanSettings.self, from: data)
    {
      settings = saved
    } else {
      settings = ScanSettings()
    }
  }

  // MARK: - Derived state

  public var isBusy: Bool { activity != .idle }

  public var canStart: Bool {
    guard case .ready(let device) = status, !isBusy else { return false }
    return settings.gamma > 0 && settings.gamma.isFinite
      && settings.area.rectMM(bedWidthMM: device.widthMM, bedHeightMM: device.heightMM) != nil
  }

  public var statusText: String {
    switch status {
    case .checking: "Checking scanner…"
    case .unreachable: "Scanner not reachable"
    case .ready(let device):
      switch activity {
      case .idle: "\(device.displayName) — ready"
      case .previewing: "\(device.displayName) — busy"
      case .scanning: "\(device.displayName) — scanning"
      }
    }
  }

  public var overlayText: String? {
    switch activity {
    case .idle:
      nil
    case .previewing(let phase):
      Self.overlay(verb: "Previewing", phase: phase)
    case .scanning(let phase):
      Self.overlay(verb: "Scanning at \(settings.dpi) dpi", phase: phase)
    }
  }

  public var bannerText: String? {
    switch banner {
    case nil: return nil
    case .saved(let url): return "Saved \(url.lastPathComponent)"
    case .cancelled: return "Scan cancelled. Nothing was saved."
    case .failed(let reason):
      // Reasons usually end with a period already; avoid "..".
      let trimmed = reason.hasSuffix(".") ? String(reason.dropLast()) : reason
      return "Scan failed: \(trimmed). Nothing was saved."
    }
  }

  public var unreachableExplanation: String {
    if lockRefused {
      return
        "The scanner is in use by another computer. Close the other scanning program, then retry."
    }
    return
      "Can't reach \(settings.host) on port \(Self.port). Check that the printer is on and on the same Wi-Fi, or set its IP address in Settings."
  }

  public var outline: CGRect? {
    lastDevice.flatMap { Geometry.outline(area: settings.area, device: $0) }
  }

  public var areaLabel: String? {
    lastDevice.map {
      settings.area.label(bedWidthMM: $0.widthMM, bedHeightMM: $0.heightMM)
    }
  }

  /// Glass size of the last identified scanner; nil until one answered.
  public var bedSizeMM: CGSize? {
    lastDevice.map { CGSize(width: $0.widthMM, height: $0.heightMM) }
  }

  /// Only the Custom area is draggable, and not while an operation runs: the running
  /// scan was started with a snapshot, so a late edit would silently not apply to it.
  public var canDragArea: Bool {
    settings.area.paper == .custom && lastDevice != nil && !isBusy
  }

  /// Text of the empty preview; the top-left hint is only true for paper sizes,
  /// since a Custom area can sit anywhere on the glass.
  public var placeholderText: String {
    let position = settings.area.paper == .custom ? "on the glass" : "in the top-left corner"
    return "No preview yet. Place the document face down \(position), then click Preview."
  }

  // MARK: - Actions

  /// Checks the scanner against the current host; also the Retry action.
  /// Checks run one at a time and never while this app holds the scanner lock:
  /// the scanner admits one client, so a second connection would be refused and
  /// misreported as "in use by another computer".
  public func connect() async {
    startConnect()
    await connectTask?.value
  }

  public func preview() {
    start(.previewing(.starting))
  }

  public func scan() {
    start(.scanning(.starting))
  }

  public func cancel() {
    operation?.cancel()
  }

  /// `start` is the area when the drag began: the gesture reports a translation
  /// from that moment, not from the previous event.
  public func moveArea(from start: ScanArea, by deltaMM: CGSize) {
    guard canDragArea, let bed = bedSizeMM else { return }
    settings.area = start.moved(by: deltaMM, bedWidthMM: bed.width, bedHeightMM: bed.height)
  }

  public func resizeArea(corner: AreaCorner, to pointMM: CGPoint) {
    guard canDragArea, let bed = bedSizeMM else { return }
    settings.area = settings.area.resized(
      corner: corner, to: pointMM, bedWidthMM: bed.width, bedHeightMM: bed.height)
  }

  public func dismissBanner() {
    banner = nil
  }

  /// Stops any operation and waits until the scanner got CAN and was unlocked,
  /// so quitting never leaves the device locked.
  public func shutdown() async {
    connectTask?.cancel()
    operation?.cancel()
    await operation?.value
    await connectTask?.value
  }

  // MARK: - Internals

  private func startConnect() {
    guard !isBusy else {
      recheckPending = true
      return
    }
    recheckPending = false
    // Chained, not cancelled: TCPStream ignores cancellation, so an earlier check
    // may still hold the scanner lock and must finish (and unlock) first.
    let previous = connectTask
    connectTask = Task { [weak self] in
      await previous?.value
      await self?.check()
    }
  }

  private func check() async {
    // A newer request supersedes this one; its answer is dropped by the counter.
    connectGeneration += 1
    let generation = connectGeneration
    status = .checking
    lockRefused = false
    let host = settings.host
    do {
      let device = try await service.identify(host: host, timeout: settings.timeout)
      guard generation == connectGeneration else { return }
      lastDevice = device
      status = .ready(device)
    } catch {
      guard generation == connectGeneration else { return }
      markUnreachable(error)
    }
  }

  private func persist() {
    if let data = try? JSONEncoder().encode(settings) {
      defaults.set(data, forKey: Self.settingsKey)
    }
  }

  private func markUnreachable(_ error: any Error) {
    if case TransportError.lockRefused = error { lockRefused = true }
    status = .unreachable(error.localizedDescription)
  }

  private static func overlay(verb: String, phase: Phase) -> String {
    switch phase {
    case .starting: "\(verb)…"
    case .warmingUp: "Warming up the lamp…"
    case .progress(let fraction): "\(verb)… \(Int((fraction * 100).rounded()))%"
    }
  }

  private func start(_ initial: Activity) {
    guard canStart else { return }
    banner = nil
    activity = initial
    let snapshot = settings
    let isScan = initial == .scanning(.starting)
    operation = Task { [weak self] in
      await self?.run(scan: isScan, settings: snapshot)
    }
  }

  private func run(scan isScan: Bool, settings s: ScanSettings) async {
    defer {
      activity = .idle
      // A host or timeout change arrived while the scanner was locked by this operation.
      if recheckPending { startConnect() }
    }
    do {
      let result = try await service.scan(
        host: s.host,
        timeout: s.timeout,
        makeParameters: { device in
          if isScan {
            return try Geometry.parameters(
              dpi: s.dpi, color: s.mode == .color, gamma: s.gamma, area: s.area, device: device)
          }
          return Geometry.previewParameters(gamma: s.gamma, device: device)
        },
        onEvent: { [weak self] event in await self?.handle(event, scan: isScan) })
      // A cancel that arrives while the scanner delivers its last block must
      // still discard the result, as the user was told nothing is saved.
      if Task.isCancelled { throw ScanError.cancelled }
      let image = try RawImage(
        pixels: result.pixels, width: result.parameters.width,
        bytesPerPixel: result.parameters.bytesPerPixel)
      if isScan {
        banner = .saved(
          try await Self.save(image, parameters: result.parameters, settings: s, date: now()))
      } else {
        // A new preview over an earlier one means the next document is on the
        // glass, so the area set up for the previous one no longer applies.
        // Resetting only once the new image arrives keeps the outline matching
        // the image under it, and a cancelled or failed preview keeps the area.
        if previewImage != nil { settings.area = ScanSettings().area }
        previewImage = image.cgImage()
      }
    } catch {
      report(error)
    }
  }

  private func handle(_ event: ScanEvent, scan isScan: Bool) {
    let phase: Phase
    switch event {
    case .warmingUp: phase = .warmingUp
    case .progress(let done, let total):
      phase = .progress(total > 0 ? Double(done) / Double(total) : 0)
    }
    activity = isScan ? .scanning(phase) : .previewing(phase)
  }

  private func report(_ error: any Error) {
    if Task.isCancelled || error is CancellationError || (error as? ScanError) == .cancelled {
      banner = .cancelled
      return
    }
    switch error {
    case TransportError.unreachable, TransportError.lockRefused:
      // The scanner is gone or taken since the last check: show the not
      // reachable state with Retry rather than a banner about this one scan.
      markUnreachable(error)
    default:
      banner = .failed(error.localizedDescription)
    }
  }

  /// Encoding a whole-bed image takes seconds; keep it off the main actor.
  @concurrent
  private static func save(
    _ image: RawImage, parameters: ScanParameters, settings: ScanSettings, date: Date
  ) async throws -> URL {
    let url = OutputNaming.nextURL(
      in: settings.saveFolder, format: settings.format, date: date,
      exists: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
    try OutputWriter.write(
      image, format: settings.format, dpi: parameters.dpi, quality: settings.jpegQuality, to: url)
    return url
  }
}
