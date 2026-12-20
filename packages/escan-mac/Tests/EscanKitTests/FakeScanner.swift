import Synchronization

@testable import EscanKit

/// Emulates the PX710W replies seen in VueScan's log: FS G fails once while the
/// lamp warms up, FS F reports "warming up" once, then data blocks flow.
final class FakeScanner: Transactor {
  private struct State {
    var sent: [[UInt8]] = []
    var blockRequests: [[UInt8]] = []
    var warmingUp = false
    var fsFCalls = 0
    var nextBlock = 0
    var cancelSeen = false
    var trailingByte: UInt8 = 0
    var trailingBlock = 0
    var onBlock: (@Sendable (Int) -> Void)?
    var interruptBlock: Int?
    var fsGGeometry: (size: Int, count: Int, last: Int)?
  }
  private let state = Mutex(State())
  private let blocks: [[UInt8]]

  init(blocks: [[UInt8]], warmingUp: Bool = false) {
    self.blocks = blocks
    state.withLock { $0.warmingUp = warmingUp }
  }

  var sent: [[UInt8]] { state.withLock { $0.sent } }
  var blockRequests: [[UInt8]] { state.withLock { $0.blockRequests } }
  var nextBlock: Int { state.withLock { $0.nextBlock } }
  var cancelSeen: Bool { state.withLock { $0.cancelSeen } }

  /// Makes block number `block` (1-based) end with the given error byte.
  func failBlock(_ block: Int, with byte: UInt8) {
    state.withLock {
      $0.trailingBlock = block
      $0.trailingByte = byte
    }
  }

  /// Makes FS G announce this geometry instead of the one of the served blocks.
  func announceGeometry(size: Int, count: Int, last: Int) {
    state.withLock { $0.fsGGeometry = (size, count, last) }
  }

  /// Makes the request for block number `block` (1-based) fail with a cancellation,
  /// as the real transport does when cancelled mid-reply.
  func interruptBlock(_ block: Int) {
    state.withLock { $0.interruptBlock = block }
  }

  /// Runs `hook` with the 1-based block number each time a block is served.
  func onBlockServed(_ hook: @escaping @Sendable (Int) -> Void) {
    state.withLock { $0.onBlock = hook }
  }

  func transact(_ payload: [UInt8], replyLength: Int) async throws -> [UInt8] {
    let fs: UInt8 = 0x1c
    let interrupted = state.withLock { s in
      (payload.isEmpty || payload == [0x06]) && s.interruptBlock == s.nextBlock + 1
    }
    if interrupted { throw CancellationError() }
    let reply: [UInt8] = state.withLock { s in
      s.sent.append(payload)
      switch payload {
      case [fs, UInt8(ascii: "G")]:
        var h = [UInt8](repeating: 0, count: 14)
        h[0] = 0x02
        if s.warmingUp {
          h[1] = 0x82
          return h
        }
        h[1] = 0x02
        func put(_ v: Int, at i: Int) {
          for k in 0..<4 { h[i + k] = UInt8((v >> (8 * k)) & 0xff) }
        }
        if let g = s.fsGGeometry {
          put(g.size, at: 2)
          put(g.count, at: 6)
          put(g.last, at: 10)
        } else {
          put(blocks[0].count, at: 2)
          put(blocks.count - 1, at: 6)
          put(blocks[blocks.count - 1].count, at: 10)
        }
        return h
      case [fs, UInt8(ascii: "F")]:
        s.fsFCalls += 1
        var r = [UInt8](repeating: 0, count: 16)
        if s.fsFCalls == 1 {
          r[0] = 0x03
        } else {
          r[0] = 0x01
          s.warmingUp = false
        }
        return r
      case [], [0x06]:
        s.blockRequests.append(payload)
        let b = blocks[s.nextBlock]
        s.nextBlock += 1
        let trailing: UInt8 = s.nextBlock == s.trailingBlock ? s.trailingByte : 0
        s.onBlock?(s.nextBlock)
        return b + [trailing]
      case [0x18]:
        s.cancelSeen = true
        return [0x06]
      default:
        return [0x06]
      }
    }
    return reply
  }
}
