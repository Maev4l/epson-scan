import Foundation

public struct ScanResult: Sendable {
  public let device: Device
  public let parameters: ScanParameters
  public let pixels: [UInt8]

  public init(device: Device, parameters: ScanParameters, pixels: [UInt8]) {
    self.device = device
    self.parameters = parameters
    self.pixels = pixels
  }
}

/// What the session needs from the scanner; a protocol so the session is tested without hardware.
public protocol ScannerService: Sendable {
  func identify(host: String, timeout: Duration) async throws -> Device

  /// `makeParameters` runs once the device is known, because the geometry depends on its bed.
  func scan(
    host: String,
    timeout: Duration,
    makeParameters: @Sendable (Device) throws -> ScanParameters,
    onEvent: @Sendable (ScanEvent) async -> Void
  ) async throws -> ScanResult
}

/// One connection per call: the scanner is locked while connected, so holding it
/// between operations would block other computers (and VueScan) for no reason.
public struct NetworkScannerService: ScannerService {
  public init() {}

  public func identify(host: String, timeout: Duration) async throws -> Device {
    try await withConnection(host: host, timeout: timeout) { try await ESCI.identify($0) }
  }

  public func scan(
    host: String,
    timeout: Duration,
    makeParameters: @Sendable (Device) throws -> ScanParameters,
    onEvent: @Sendable (ScanEvent) async -> Void
  ) async throws -> ScanResult {
    try await withConnection(host: host, timeout: timeout) { connection in
      let device = try await ESCI.identify(connection)
      let parameters = try makeParameters(device)
      let pixels = try await ESCI.scan(connection, parameters, onEvent: onEvent)
      return ScanResult(device: device, parameters: parameters, pixels: pixels)
    }
  }

  private func withConnection<T>(
    host: String, timeout: Duration, _ body: (ScannerConnection) async throws -> T
  ) async throws -> T {
    let connection = try await ScannerConnection.open(host: host, timeout: timeout)
    let result: T
    do {
      result = try await body(connection)
    } catch {
      await Self.release(connection)
      throw error
    }
    await Self.release(connection)
    return result
  }

  /// Closes in an unstructured task: a cancelled scan is the main reason to
  /// close, and the unlock must still go out, which a cancelled task could not do.
  private static func release(_ connection: ScannerConnection) async {
    await Task { await connection.close() }.value
  }
}
