import Synchronization

@testable import EscanKit

/// Scripted `ScannerService`: records what the session asked for, emits canned
/// events, can fail, and can hold a scan open so busy states can be observed.
final class FakeScannerService: ScannerService {
  private struct State {
    var identifyHosts: [String] = []
    var scanHosts: [String] = []
    var parameters: [ScanParameters] = []
    var identifyError: (any Error)?
    var scanError: (any Error)?
    var events: [ScanEvent] = []
    var failAfterEvents = false
    var suspends = false
    var suspended = false
    var released = false
    var sawCancellation = false
    var identifyDelay: Duration = .zero
    var identifyInFlight = 0
    var maxIdentifyInFlight = 0
  }
  private let state = Mutex(State())
  let device: Device

  init(device: Device) { self.device = device }

  var identifyHosts: [String] { state.withLock { $0.identifyHosts } }
  var scanHosts: [String] { state.withLock { $0.scanHosts } }
  var parameters: [ScanParameters] { state.withLock { $0.parameters } }
  var isSuspended: Bool { state.withLock { $0.suspended } }
  var sawCancellation: Bool { state.withLock { $0.sawCancellation } }

  /// Makes every identify take this long, so overlapping checks can be observed.
  func delayIdentify(by delay: Duration) { state.withLock { $0.identifyDelay = delay } }
  var maxConcurrentIdentifies: Int { state.withLock { $0.maxIdentifyInFlight } }

  func failIdentify(with error: any Error) { state.withLock { $0.identifyError = error } }
  func clearIdentifyFailure() { state.withLock { $0.identifyError = nil } }

  /// Emits `events`, then throws `error` (when given), or suspends (when `suspendAfterEvents`).
  func script(
    events: [ScanEvent], thenFail error: (any Error)? = nil, suspendAfterEvents: Bool = false
  ) {
    state.withLock {
      $0.events = events
      $0.scanError = error
      $0.suspends = suspendAfterEvents
      $0.suspended = false
      $0.released = false
    }
  }

  func release() { state.withLock { $0.released = true } }

  func identify(host: String, timeout: Duration) async throws -> Device {
    let (error, delay) = state.withLock {
      $0.identifyHosts.append(host)
      $0.identifyInFlight += 1
      $0.maxIdentifyInFlight = max($0.maxIdentifyInFlight, $0.identifyInFlight)
      return ($0.identifyError, $0.identifyDelay)
    }
    defer { state.withLock { $0.identifyInFlight -= 1 } }
    if delay > .zero { try? await Task.sleep(for: delay) }
    if let error { throw error }
    return device
  }

  func scan(
    host: String, timeout: Duration,
    makeParameters: @Sendable (Device) throws -> ScanParameters,
    onEvent: @Sendable (ScanEvent) async -> Void
  ) async throws -> ScanResult {
    state.withLock { $0.scanHosts.append(host) }
    let p = try makeParameters(device)
    state.withLock { $0.parameters.append(p) }
    let (events, error, suspends) = state.withLock { ($0.events, $0.scanError, $0.suspends) }
    for event in events { await onEvent(event) }
    if let error { throw error }
    if suspends {
      state.withLock { $0.suspended = true }
      while !state.withLock({ $0.released }) {
        if Task.isCancelled {
          state.withLock { $0.sawCancellation = true }
          throw ScanError.cancelled
        }
        try? await Task.sleep(for: .milliseconds(5))
      }
    }
    // Two rows are enough for an image; the real size is not what is under test.
    let pixels = [UInt8](repeating: 0x80, count: p.width * p.bytesPerPixel * 2)
    return ScanResult(device: device, parameters: p, pixels: pixels)
  }
}
