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
    #expect(try await connection.transact([], replyLength: 2) == [3, 4])
  }

  @Test func transactRejectsZeroReplyLength() async throws {
    let connection = ScannerConnection(stream: ScriptedStream())
    await #expect(throws: TransportError.invalidReplyLength) {
      _ = try await connection.transact([0x1b], replyLength: 0)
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
