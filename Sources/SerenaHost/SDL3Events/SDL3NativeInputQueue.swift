internal import SerenaHostSPI
private import Synchronization

/// A window-scoped SDL user event marks the exact queue position of each Cocoa responder
/// transition, intercepted key or chrome pointer. Only a scalar ticket crosses the C ABI.
/// The corresponding values stay owned by the window, even across split and routed batches.
internal final class SDL3NativeInputQueue: Sendable {
  private struct Storage: Sendable {
    var isClosed = false
    var sequence: Int32 = 0
    var pending: [Int32: MacInputSample] = [:]
    var overflow: [MacInputSample] = []
  }
  private let storage = Mutex(Storage())

  var hasPendingOverflow: Bool {
    storage.withLock { !$0.overflow.isEmpty }
  }

  var pendingCount: Int {
    storage.withLock { $0.pending.count }
  }

  var overflowCount: Int {
    storage.withLock { $0.overflow.count }
  }

  func capture(_ input: MacInputSample, wake: SDL3WakeHandle.SharedState) -> Bool {
    switch input {
    case .pointer, .shortcut, .panelFocus, .childFocused, .childResigned: break
    default: return false
    }
    let ticket = storage.withLock { current -> Int32 in
      guard !current.isClosed else { return 0 }
      repeat {
        current.sequence &+= 1
      } while current.sequence == 0 || current.pending[current.sequence] != nil
      current.pending[current.sequence] = input
      return current.sequence
    }
    guard ticket != 0 else { return false }
    if !wake.post(ticket: ticket) {
      // SDL's bounded queue was already full. Keep the tail of the native stream
      // until the host drains a complete batch, then signal fallback outside locks.
      let publishedFallback = storage.withLock { current -> Bool in
        current.pending[ticket] = nil
        guard !current.isClosed else { return false }
        if current.overflow.count == SDL3MacScrollBridge.drainBufferCapacity {
          current.overflow.removeFirst()
        }
        current.overflow.append(input)
        return true
      }
      if publishedFallback {
        wake.signalFallbackWake()
      }
    }
    return true
  }

  func take(_ ticket: Int32) -> MacInputSample? {
    storage.withLock { $0.pending.removeValue(forKey: ticket) }
  }

  /// Discards an orphaned pending ticket (such as one evicted from a full router inbox).
  func discard(_ ticket: Int32) {
    _ = storage.withLock { $0.pending.removeValue(forKey: ticket) }
  }

  func drainOverflow() -> [MacInputSample] {
    storage.withLock {
      var result: [MacInputSample] = []
      swap(&result, &$0.overflow)
      return result
    }
  }

  func clearOnClose() {
    storage.withLock { current in
      current.isClosed = true
      current.pending.removeAll(keepingCapacity: false)
      current.overflow.removeAll(keepingCapacity: false)
    }
  }
}
