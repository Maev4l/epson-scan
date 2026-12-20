import Foundation
import Network
import Synchronization
import Testing

@testable import EscanKit

/// Accepts connections and never answers, like a Wi-Fi link that stalled.
private final class SilentListener: @unchecked Sendable {
  let listener: NWListener
  private let accepted = DispatchQueue(label: "silent-listener")
  // Separate from `accepted`: the listener callbacks run there, so syncing on it would deadlock.
  private let state = Mutex<[NWConnection]>([])

  init() throws {
    listener = try NWListener(using: .tcp, on: .any)
    listener.newConnectionHandler = { [self] connection in
      state.withLock { $0.append(connection) }
      connection.start(queue: accepted)
    }
  }

  func start() async throws -> UInt16 {
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, Error>) in
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready: c.resume(returning: self.listener.port!.rawValue)
        case .failed(let e): c.resume(throwing: e)
        default: break
        }
      }
      listener.start(queue: accepted)
    }
  }

  func stop() {
    listener.cancel()
    for connection in state.withLock({ $0 }) { connection.cancel() }
  }
}

@Suite struct TCPStreamTimeoutTests {
  @Test func receiveStillTimesOutWhenCallingTaskIsCancelled() async throws {
    let silent = try SilentListener()
    let port = try await silent.start()
    defer { silent.stop() }
    let stream = try await TCPStream.connect(host: "127.0.0.1", port: port, timeout: .seconds(1))

    let clock = ContinuousClock()
    let start = clock.now
    let task = Task { try await stream.receive(exactly: 4) }
    try await Task.sleep(for: .milliseconds(100))
    task.cancel()

    // A watchdog fails the test instead of hanging it if the deadline is disarmed.
    let outcome = await withTaskGroup(of: String.self) { group in
      group.addTask {
        do {
          _ = try await task.value
          return "returned"
        } catch TransportError.timedOut {
          return "timedOut"
        } catch { return "other: \(error)" }
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(5))
        return "hung"
      }
      defer { group.cancelAll() }
      return await group.next()!
    }
    #expect(outcome == "timedOut")
    #expect(clock.now - start < .seconds(3))
    await stream.close()
  }
}
