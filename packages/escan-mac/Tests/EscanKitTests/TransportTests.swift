import Synchronization
import Testing

@testable import EscanKit

private let lockPacket: [UInt8] = [
  0x49, 0x53, 0x21, 0x00, 0x00, 0x0c, 0, 0, 0, 1, 0x00, 0x00, 0x01,
]
private let unlockPacket: [UInt8] = [0x49, 0x53, 0x21, 0x01, 0x00, 0x0c, 0, 0, 0, 0, 0x00, 0x00]

@Suite struct TransportTests {
  @Test func transactEncodesReplyLengthAndJoinsSplitReplies() async throws {
    let stream = ScriptedStream()
    stream.queuePacket([1, 2, 3])
    stream.queuePacket([4, 5, 6])
    let reply = try await ScannerConnection(stream: stream).transact([0x1b, 0x49], replyLength: 6)
    #expect(reply == [1, 2, 3, 4, 5, 6])
    #expect(
      stream.sent == [
        0x49, 0x53, 0x20, 0x00, 0x00, 0x0c, 0, 0, 0, 10, 0x00, 0x00,
        0, 0, 0, 2, 0, 0, 0, 6, 0x1b, 0x49,
      ])
  }

  @Test func transactKeepsOverDeliveredBytes() async throws {
    let stream = ScriptedStream()
    stream.queuePacket([1, 2, 3, 4])
    let connection = ScannerConnection(stream: stream)
    #expect(try await connection.transact([], replyLength: 2) == [1, 2])
    // Served from the surplus: no second packet is queued, so a read would fail.
    #expect(try await connection.transact([], replyLength: 2) == [3, 4])
  }

  @Test func transactSendsNothingWhenTheTaskIsAlreadyCancelled() async throws {
    // A command written after Cancel (e.g. FS G) would start a scan whose CAN
    // is never sent, because the error escapes before the block loop.
    let stream = ScriptedStream()
    stream.queuePacket([1, 2])
    let connection = ScannerConnection(stream: stream)
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await connection.transact([0x1b, 0x49], replyLength: 2)
    }
    await #expect(throws: CancellationError.self) { _ = try await task.value }
    #expect(stream.sent.isEmpty)
  }

  @Test func transactRejectsZeroReplyLength() async throws {
    let connection = ScannerConnection(stream: ScriptedStream())
    await #expect(throws: TransportError.invalidReplyLength) {
      _ = try await connection.transact([0x1b], replyLength: 0)
    }
  }

  @Test func transactRejectsOversizedReplyLength() async throws {
    let connection = ScannerConnection(stream: ScriptedStream())
    await #expect(throws: TransportError.packetTooLarge(ScannerConnection.maxPacketSize + 1)) {
      _ = try await connection.transact([0x1b], replyLength: ScannerConnection.maxPacketSize + 1)
    }
  }

  @Test func openDrainsGreetingAndLocks() async throws {
    let stream = ScriptedStream()
    stream.queuePacket([0x00, 0x01, 0x02])
    stream.queuePacket([0x06])
    _ = try await ScannerConnection.open(stream: stream)
    #expect(stream.sent == lockPacket)
  }

  @Test func openReportsLockRefused() async throws {
    let stream = ScriptedStream()
    stream.queuePacket([0x00])
    stream.queuePacket([0x15])
    await #expect(throws: TransportError.lockRefused(reply: [0x15])) {
      _ = try await ScannerConnection.open(stream: stream)
    }
    #expect(
      TransportError.lockRefused(reply: [0x15]).localizedDescription.contains(
        "in use by another computer"))
    #expect(stream.isClosed)
  }

  @Test func closeSendsUnlock() async throws {
    let stream = ScriptedStream()
    let connection = ScannerConnection(stream: stream)
    await connection.close()
    #expect(Array(stream.sent.suffix(unlockPacket.count)) == unlockPacket)
    #expect(stream.isClosed)
  }

  @Test func rejectsBadMagic() async throws {
    let stream = ScriptedStream()
    stream.queue(raw: [0x58, 0x53, 0xa0, 0x00, 0x30, 0x0c, 0, 0, 0, 1, 0, 0, 0x06])
    let connection = ScannerConnection(stream: stream)
    await #expect(throws: TransportError.self) {
      _ = try await connection.transact([], replyLength: 1)
    }
  }

  @Test func rejectsPacketsOver64MiB() async throws {
    let stream = ScriptedStream()
    // 64 MiB + 1 = 0x04000001
    stream.queue(raw: [0x49, 0x53, 0xa0, 0x00, 0x30, 0x0c, 0x04, 0x00, 0x00, 0x01, 0, 0])
    let connection = ScannerConnection(stream: stream)
    await #expect(throws: TransportError.packetTooLarge(67_108_865)) {
      _ = try await connection.transact([], replyLength: 1)
    }
  }

  @Test func connectToClosedPortFailsAsUnreachable() async throws {
    do {
      _ = try await TCPStream.connect(host: "127.0.0.1", port: 1, timeout: .seconds(2))
      Issue.record("connect unexpectedly succeeded")
    } catch let error as TransportError {
      guard case .unreachable = error else {
        Issue.record("expected .unreachable, got \(error)")
        return
      }
    }
  }
}

/// Serves an endless trickle of one-byte reply packets, yielding between them,
/// to model a peer that never completes a large reply.
private final class TrickleStream: ByteStream {
  private let phase = Mutex(0)
  func send(_ bytes: [UInt8]) async throws {}
  func receive(exactly count: Int) async throws -> [UInt8] {
    await Task.yield()
    let n = phase.withLock { s -> Int in
      s += 1
      return s
    }
    if n % 2 == 1 {
      return [0x49, 0x53, 0xa0, 0x00, 0x30, 0x0c, 0, 0, 0, 1, 0, 0]
    }
    return [0x00]
  }
  func close() async {}
}

@Suite struct TransportRobustnessTests {
  @Test func transactRejectsZeroLengthReplyPacket() async throws {
    let stream = ScriptedStream()
    stream.queue(raw: [0x49, 0x53, 0xa0, 0x00, 0x30, 0x0c, 0, 0, 0, 0, 0x00, 0x00])
    let connection = ScannerConnection(stream: stream)
    await #expect(
      throws: TransportError.badHeader([0x49, 0x53, 0xa0, 0x00, 0x30, 0x0c, 0, 0, 0, 0, 0, 0])
    ) {
      _ = try await connection.transact([], replyLength: 4)
    }
  }

  @Test func cancellingDuringReplyLoopEndsTheCall() async throws {
    let connection = ScannerConnection(stream: TrickleStream())
    let task = Task { try await connection.transact([], replyLength: 50_000_000) }
    try await Task.sleep(for: .milliseconds(50))
    task.cancel()
    await #expect(throws: CancellationError.self) { _ = try await task.value }
  }
}
