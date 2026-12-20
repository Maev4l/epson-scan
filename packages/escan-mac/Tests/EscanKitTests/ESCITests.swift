import Foundation
import Synchronization
import Testing

@testable import EscanKit

private final class EventLog: Sendable {
  private let items = Mutex<[ScanEvent]>([])
  func add(_ e: ScanEvent) { items.withLock { $0.append(e) } }
  var events: [ScanEvent] { items.withLock { $0 } }
}

private func le32(_ v: Int) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xff) } }

private let colorParams = ScanParameters(
  dpi: 75, color: true, x: 0, y: 0, width: 1, height: 5, gamma: 2.2)

@Suite struct ESCITests {
  @Test func scanWarmsUpAndStreamsAllBlocks() async throws {
    let fake = FakeScanner(
      blocks: [[1, 2, 3, 4, 5, 6], [7, 8, 9, 10, 11, 12], [13, 14, 15]], warmingUp: true)
    let log = EventLog()
    let pixels = try await ESCI.scan(
      fake, colorParams, warmUpPollInterval: .zero, onEvent: { log.add($0) })
    #expect(pixels == Array(1...15))
    #expect(
      fake.sent[1].first == UInt8(ascii: "R") && fake.sent[3].first == UInt8(ascii: "G")
        && fake.sent[5].first == UInt8(ascii: "B") && fake.sent[1].count == 257)
    #expect(
      log.events == [
        .warmingUp, .progress(done: 1, total: 3), .progress(done: 2, total: 3),
        .progress(done: 3, total: 3),
      ])
    #expect(fake.blockRequests == [[], [0x06], [0x06]])
  }

  @Test func scanSendsCANWhenTaskIsCancelled() async throws {
    let fake = FakeScanner(blocks: [[1, 2, 3, 4, 5], [6, 7, 8, 9, 10], [11, 12, 13, 14, 15]])
    // The hook is installed before the scan starts and runs synchronously inside
    // transact on the scanning task, so cancelling "the current task" cannot race
    // with the scan running ahead of the hook.
    fake.onBlockServed { n in if n == 1 { withUnsafeCurrentTask { $0?.cancel() } } }
    let task = Task {
      try await ESCI.scan(fake, colorParams, warmUpPollInterval: .zero, onEvent: { _ in })
    }
    await #expect(throws: ScanError.cancelled) { try await task.value }
    #expect(fake.cancelSeen)
    #expect(fake.nextBlock == 1)
  }

  @Test func scanSendsCANWhenCancelledInsideABlockTransfer() async throws {
    let fake = FakeScanner(blocks: [[1, 2, 3, 4, 5], [6, 7, 8, 9, 10], [11, 12, 13, 14, 15]])
    fake.interruptBlock(2)
    await #expect(throws: ScanError.cancelled) {
      try await ESCI.scan(fake, colorParams, warmUpPollInterval: .zero, onEvent: { _ in })
    }
    #expect(fake.cancelSeen)
  }

  @Test func scanStopsWhenDeviceRequestsCancel() async throws {
    let fake = FakeScanner(blocks: [[1, 2, 3, 4, 5], [6, 7, 8, 9, 10], [11, 12, 13, 14, 15]])
    fake.failBlock(1, with: 0x10)
    await #expect(throws: ScanError.cancelled) {
      try await ESCI.scan(fake, colorParams, warmUpPollInterval: .zero, onEvent: { _ in })
    }
    #expect(fake.cancelSeen)
    #expect(fake.nextBlock == 1)
  }

  @Test func scanReportsFatalBlockError() async throws {
    let fake = FakeScanner(blocks: [[1, 2, 3, 4, 5], [6, 7, 8, 9, 10], [11, 12, 13, 14, 15]])
    fake.failBlock(2, with: 0x80)
    await #expect(throws: ScanError.deviceError(code: 0x80, block: 2)) {
      try await ESCI.scan(fake, colorParams, warmUpPollInterval: .zero, onEvent: { _ in })
    }
  }

  @Test func grayScanUploadsOneMonochromeTable() async throws {
    let fake = FakeScanner(blocks: [[1, 2, 3], [4, 5]])
    var p = colorParams
    p.color = false
    _ = try await ESCI.scan(fake, p, warmUpPollInterval: .zero, onEvent: { _ in })
    let tables = fake.sent.filter { $0.count == 257 }
    #expect(tables.count == 1)
    #expect(tables[0].first == UInt8(ascii: "M"))
    #expect(fake.sent.filter { $0 == [0x1b, UInt8(ascii: "z")] }.count == 1)
  }

  @Test func scanRejectsHugeBlockCountWithoutAllocating() async throws {
    let fake = FakeScanner(blocks: [[1, 2, 3, 4, 5, 6]])
    fake.announceGeometry(size: 6, count: 0xFFFF_FFFF, last: 0)
    await #expect(throws: ScanError.implausibleBlocks) {
      try await ESCI.scan(fake, colorParams, warmUpPollInterval: .zero, onEvent: { _ in })
    }
  }

  @Test func scanRejectsHugeBlockSize() async throws {
    let fake = FakeScanner(blocks: [[1, 2, 3, 4, 5, 6]])
    fake.announceGeometry(size: 0xFFFF_FFF0, count: 1, last: 0)
    await #expect(throws: ScanError.implausibleBlocks) {
      try await ESCI.scan(fake, colorParams, warmUpPollInterval: .zero, onEvent: { _ in })
    }
  }

  @Test func scanRejectsBlocksSmallerThanOneRow() async throws {
    // 15 one-byte blocks add up to the 1 x 5 RGB area, but a real scanner never
    // sends less than a 3-byte row per block: a hostile device could use tiny
    // blocks to force a huge block count.
    let fake = FakeScanner(blocks: (1...15).map { [UInt8($0)] })
    await #expect(throws: ScanError.implausibleBlocks) {
      try await ESCI.scan(fake, colorParams, warmUpPollInterval: .zero, onEvent: { _ in })
    }
    #expect(fake.blockRequests.isEmpty)
  }

  @Test func scanRejectsGeometryThatDoesNotMatchTheArea() async throws {
    // 3 + 3 + 3 = 9 bytes announced, the 1 x 5 RGB area needs 15.
    let fake = FakeScanner(blocks: [[1, 2, 3], [4, 5, 6], [7, 8, 9]])
    await #expect(throws: ScanError.implausibleBlocks) {
      try await ESCI.scan(fake, colorParams, warmUpPollInterval: .zero, onEvent: { _ in })
    }
  }

  @Test func encodeParametersMatchesVueScan() {
    let want: [UInt8] = [
      0x2c, 0x01, 0, 0, 0x2c, 0x01, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0xb0, 0x09, 0, 0, 0xb4, 0x0d, 0, 0, 0x13, 0x08, 0x00, 0x01, 0x08, 0x03, 0x00, 0x80,
    ]
    let got = ESCI.encodeParameters(
      ScanParameters(dpi: 300, color: true, x: 0, y: 0, width: 2480, height: 3508, gamma: 2.2))
    #expect(Array(got[..<32]) == want)
    #expect(Array(got[32...]) == [UInt8](repeating: 0, count: 32))
  }

  @Test func gammaTableEndpoints() {
    let g = ESCI.gammaTable(2.2)
    #expect(g.count == 256)
    #expect(g[0] == 0 && g[255] == 255)
    #expect((180...190).contains(Int(g[128])))
  }

  @Test func identifyReadsBedAndProduct() async throws {
    let t = IdentifyFake(optical: 2400)
    let d = try await ESCI.identify(t)
    #expect(d.commandLevel == "B8")
    #expect(d.opticalDPI == 2400 && d.minDPI == 50 && d.maxDPI == 4800)
    #expect(d.flatbedPixels == 20400 && d.flatbedLines == 28080)
    #expect(d.product == "PID 0852")
    #expect(d.displayName == "EPSON PX710W")
    #expect(abs(d.widthMM - 215.9) < 0.01)
    #expect(abs(d.heightMM - 297.18) < 0.01)
  }

  @Test func identifyRejectsZeroOpticalDPI() async throws {
    await #expect(throws: ScanError.implausibleIdentify) {
      try await ESCI.identify(IdentifyFake(optical: 0))
    }
  }

  @Test func identifyRejectsImplausibleGeometry() async throws {
    // A spoofed peer reporting 1 dpi and a 0xFFFFFFFF bed would overflow the size maths.
    for fake in [
      IdentifyFake(optical: 1, pixels: 0xFFFF_FFFF, lines: 0xFFFF_FFFF),
      IdentifyFake(optical: 2400, pixels: 0xFFFF_FFFF, lines: 28080),
      IdentifyFake(optical: 2400, pixels: 20400, lines: 0),
      IdentifyFake(optical: 100_000, pixels: 20400, lines: 28080),
    ] {
      await #expect(throws: ScanError.implausibleIdentify) { try await ESCI.identify(fake) }
    }
  }

  @Test func displayNameFallbacks() {
    var d = Device(
      product: "", commandLevel: "B8", opticalDPI: 1, minDPI: 1, maxDPI: 1, flatbedPixels: 1,
      flatbedLines: 1)
    #expect(d.displayName == "Epson scanner")
    d.product = "Other"
    #expect(d.displayName == "Other")
  }
}

private struct IdentifyFake: Transactor {
  let optical: Int
  var pixels = 20400
  var lines = 28080
  func transact(_ payload: [UInt8], replyLength: Int) async throws -> [UInt8] {
    if payload == [0x1c, UInt8(ascii: "I")] {
      var b = [UInt8](repeating: 0, count: 0x50)
      b[0] = UInt8(ascii: "B")
      b[1] = UInt8(ascii: "8")
      b.replaceSubrange(4..<8, with: le32(optical))
      b.replaceSubrange(8..<12, with: le32(50))
      b.replaceSubrange(12..<16, with: le32(4800))
      b.replaceSubrange(20..<24, with: le32(pixels))
      b.replaceSubrange(24..<28, with: le32(lines))
      return b
    }
    var f = [UInt8](repeating: 0, count: 46)
    let name = Array("PID 0852".utf8) + [UInt8](repeating: 0x20, count: 8)
    f.replaceSubrange(30..<46, with: name)
    return f
  }
}
