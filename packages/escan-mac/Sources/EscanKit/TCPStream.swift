import Foundation
import Network
import Synchronization

/// `ByteStream` over an `NWConnection`. Every send and receive is raced against
/// a timeout so a dropped Wi-Fi link surfaces as an error instead of a hang.
public final class TCPStream: ByteStream {
  private let connection: NWConnection
  private let timeout: Duration

  private init(connection: NWConnection, timeout: Duration) {
    self.connection = connection
    self.timeout = timeout
  }

  public static func connect(host: String, port: UInt16, timeout: Duration) async throws
    -> TCPStream
  {
    guard let nwPort = NWEndpoint.Port(rawValue: port) else {
      throw TransportError.unreachable(host: host, reason: "invalid port \(port)")
    }
    let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
    do {
      try await race(timeout: timeout, cancelling: connection) {
        try await waitUntilReady(connection)
      }
    } catch TransportError.timedOut {
      throw TransportError.unreachable(host: host, reason: "connection timed out")
    } catch {
      connection.cancel()
      throw TransportError.unreachable(host: host, reason: error.localizedDescription)
    }
    return TCPStream(connection: connection, timeout: timeout)
  }

  public func send(_ bytes: [UInt8]) async throws {
    try await Self.race(timeout: timeout, cancelling: connection) { [connection] in
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, Error>) in
        connection.send(
          content: Data(bytes),
          completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
          })
      }
    }
  }

  public func receive(exactly count: Int) async throws -> [UInt8] {
    try await Self.race(timeout: timeout, cancelling: connection) { [connection] in
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<[UInt8], Error>) in
        connection.receive(minimumIncompleteLength: count, maximumLength: count) {
          data, _, _, error in
          if let error {
            continuation.resume(throwing: error)
          } else if let data, data.count == count {
            continuation.resume(returning: [UInt8](data))
          } else {
            // EOF before the requested bytes: the scanner hung up mid-reply.
            continuation.resume(throwing: TransportError.connectionClosed)
          }
        }
      }
    }
  }

  public func close() async {
    connection.cancel()
  }

  private static func waitUntilReady(_ connection: NWConnection) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      let resumed = Mutex(false)
      let resumeOnce: @Sendable (Result<Void, Error>) -> Void = { result in
        let first = resumed.withLock { done -> Bool in
          defer { done = true }
          return !done
        }
        if first { continuation.resume(with: result) }
      }
      connection.stateUpdateHandler = { state in
        switch state {
        case .ready: resumeOnce(.success(()))
        // .waiting is what a refused connection reports on macOS; waiting for a
        // retry would only turn a clear failure into a timeout.
        case .waiting(let error), .failed(let error): resumeOnce(.failure(error))
        case .cancelled: resumeOnce(.failure(TransportError.connectionClosed))
        default: break
        }
      }
      connection.start(queue: .global())
    }
  }

  /// Runs `operation` against a deadline that task cancellation cannot disarm. The deadline is a
  /// dispatch timer, not a child task: a cancelled caller would make `Task.sleep` throw at once
  /// and skip the connection cancel, leaving a stalled link blocked forever on a continuation
  /// that ignores cancellation. Cancellation of the caller is handled by the protocol layer
  /// at block boundaries, so I/O is only ever bounded by `timeout`.
  private static func race<T: Sendable>(
    timeout: Duration,
    cancelling connection: NWConnection,
    operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    let timedOut = Mutex(false)
    let components = timeout.components
    let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
    let deadline = DispatchWorkItem {
      timedOut.withLock { $0 = true }
      // Fails the pending NW completion, which resumes the operation's continuation.
      connection.cancel()
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: deadline)
    defer { deadline.cancel() }
    do {
      return try await operation()
    } catch {
      if timedOut.withLock({ $0 }) { throw TransportError.timedOut }
      throw error
    }
  }
}
