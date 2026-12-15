internal import SerenaHostSPI
private import Synchronization

/// A window-scoped SDL user event marks the exact queue position of each Cocoa responder
/// transition, intercepted key or chrome pointer. Only a scalar ticket crosses the C ABI.
/// The corresponding values stay owned by the window, even across split and routed batches.
internal final class SDL3NativeInputQueue: Sendable {
  private struct Storage: Sendable {
    var sequence: Int32 = 0
    var pending: [Int32: MacInputSample] = [:]
    var overflow: [MacInputSample] = []
  }
  private let storage = Mutex(Storage())

  func capture(_ input: MacInputSample, wake: SDL3WakeHandle.SharedState) -> Bool {
    switch input {
    case .pointer, .shortcut, .panelFocus, .childFocused, .childResigned: break
    default: return false
    }
    let ticket = storage.withLock { current in
      repeat {
        current.sequence &+= 1
      } while current.sequence == 0 || current.pending[current.sequence] != nil
      current.pending[current.sequence] = input
      return current.sequence
    }
    if !wake.post(ticket: ticket) {
      // SDL's bounded queue was already full. Keep the tail of the native stream
      // until the host drains a complete batch.
      storage.withLock { current in
        current.pending[ticket] = nil
        if current.overflow.count == SDL3MacScrollBridge.drainBufferCapacity {
          current.overflow.removeFirst()
        }
        current.overflow.append(input)
      }
    }
    return true
  }

  func take(_ ticket: Int32) -> MacInputSample? {
    storage.withLock { $0.pending.removeValue(forKey: ticket) }
  }

  func drainOverflow() -> [MacInputSample] {
    storage.withLock {
      var result: [MacInputSample] = []
      swap(&result, &$0.overflow)
      return result
    }
  }
}
