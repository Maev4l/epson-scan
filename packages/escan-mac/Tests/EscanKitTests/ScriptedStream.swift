import Synchronization

@testable import EscanKit

/// Fake stream: records everything sent and serves queued reply packets, so
/// transport tests run without a scanner or a socket.
final class ScriptedStream: ByteStream {
  private struct State {
    var sent: [UInt8] = []
    var incoming: [UInt8] = []
    var closed = false
  }
  private let state = Mutex(State())

  var sent: [UInt8] { state.withLock { $0.sent } }
  var isClosed: Bool { state.withLock { $0.closed } }

  /// Queues raw bytes exactly as the scanner would put them on the wire.
  func queue(raw: [UInt8]) {
    state.withLock { $0.incoming += raw }
  }

  /// Queues one well-formed reply packet: "IS", 0xa0 0x00, 0x30 0x0c, u32 BE size, 0 0, payload.
  func queuePacket(_ payload: [UInt8]) {
    let size = UInt32(payload.count)
    queue(
      raw: [0x49, 0x53, 0xa0, 0x00, 0x30, 0x0c]
        + [
          UInt8(size >> 24), UInt8((size >> 16) & 0xff), UInt8((size >> 8) & 0xff),
          UInt8(size & 0xff),
        ]
        + [0x00, 0x00] + payload)
  }

  func send(_ bytes: [UInt8]) async throws {
    state.withLock { $0.sent += bytes }
  }

  func receive(exactly count: Int) async throws -> [UInt8] {
    try state.withLock { s in
      guard s.incoming.count >= count else { throw TransportError.connectionClosed }
      let out = Array(s.incoming.prefix(count))
      s.incoming.removeFirst(count)
      return out
    }
  }

  func close() async {
    state.withLock { $0.closed = true }
  }
}
