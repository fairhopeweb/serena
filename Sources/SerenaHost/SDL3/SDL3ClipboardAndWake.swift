package import SerenaHostSPI
import Synchronization

/// Thread-safe handle pushing a registered SDL3 wake user event to unblock
/// `SDL3WindowHost.waitEvents(timeoutMilliseconds:)`. Safe no-op after `close()`.
package struct SDL3WakeHandle: WindowWakeHandle, Sendable {
  internal final class SharedState: Sendable {
    struct Storage: Sendable {
      var driver: SDL3Driver?
      var windowID: UInt32
    }

    let storage: Mutex<Storage>

    init(driver: SDL3Driver, windowID: UInt32) {
      self.storage = Mutex(Storage(driver: driver, windowID: windowID))
    }

    func wake() {
      _ = post(ticket: 0)
    }

    func post(ticket: Int32) -> Bool {
      storage.withLock { current in
        guard let driver = current.driver else { return false }
        return driver.pushWakeEvent(windowID: current.windowID, code: ticket)
      }
    }

    func invalidate() {
      storage.withLock { current in
        current.driver = nil
      }
    }
  }

  private let shared: SharedState

  internal init(shared: SharedState) {
    self.shared = shared
  }

  package func wake() {
    shared.wake()
  }
}
