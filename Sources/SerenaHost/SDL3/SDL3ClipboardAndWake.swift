internal import SerenaCore
package import SerenaHostSPI
import Synchronization

/// Thread-safe handle pushing a registered SDL3 wake user event to unblock
/// `SDL3WindowHost.waitEvents(timeoutMilliseconds:)` and signaling any attached `MainLoopWakeSink`
/// strictly after committed enqueue and outside locks. Safe no-op after `close()`.
package struct SDL3WakeHandle: WindowWakeHandle, Sendable {
  internal final class SharedState: Sendable {
    struct Storage: Sendable {
      var pushEvent: (@Sendable (UInt32, Int32) -> Bool)?
      var windowID: UInt32
      var externalWakeSink: (any MainLoopWakeSink)?
      var droppedPushCount: UInt64 = 0
      var inFlightPushCount: Int = 0
      var isInvalidated: Bool = false
    }

    private let condition = OSConditionLock()
    let storage: Mutex<Storage>

    init(driver: SDL3Driver, windowID: UInt32) {
      self.storage = Mutex(
        Storage(
          pushEvent: { id, ticket in
            driver.pushWakeEvent(windowID: id, code: ticket)
          },
          windowID: windowID
        )
      )
    }

    internal init(
      windowID: UInt32,
      pushEvent: @escaping @Sendable (UInt32, Int32) -> Bool
    ) {
      self.storage = Mutex(Storage(pushEvent: pushEvent, windowID: windowID))
    }

    var droppedPushCount: UInt64 {
      storage.withLock { $0.droppedPushCount }
    }

    func setExternalWakeSink(_ sink: (any MainLoopWakeSink)?) {
      condition.withLock {
        storage.withLock { current in
          guard !current.isInvalidated && current.pushEvent != nil else {
            current.externalWakeSink = nil
            return
          }
          current.externalWakeSink = sink
        }
      }
    }

    func wake() {
      if !post(ticket: 0) {
        signalFallbackWake()
      }
    }

    func post(ticket: Int32) -> Bool {
      let claimed: ((@Sendable (UInt32, Int32) -> Bool)?, UInt32) = condition.withLock {
        storage.withLock { current in
          guard !current.isInvalidated, let pushEvent = current.pushEvent else {
            return (nil, 0)
          }
          current.inFlightPushCount += 1
          return (pushEvent, current.windowID)
        }
      }
      guard let pushEvent = claimed.0 else { return false }
      let ok = pushEvent(claimed.1, ticket)
      let sink: (any MainLoopWakeSink)? = condition.withLock {
        let captured = storage.withLock { current -> (Bool, (any MainLoopWakeSink)?) in
          if !ok {
            current.droppedPushCount &+= 1
          }
          current.inFlightPushCount -= 1
          let notify = current.inFlightPushCount == 0 && current.isInvalidated
          let activeSink = (ok && !current.isInvalidated) ? current.externalWakeSink : nil
          return (notify, activeSink)
        }
        if captured.0 {
          condition.broadcast()
        }
        return captured.1
      }
      if ok {
        sink?.signal(.synthetic)
      }
      return ok
    }

    func signalFallbackWake() {
      let sink = storage.withLock { $0.externalWakeSink }
      sink?.signal(.synthetic)
    }

    /// Atomically transitions to invalidated, pushes one final SDL wake outside locks (fenced
    /// against teardown via `inFlightPushCount`), signals `.stop` outside locks, and waits until
    /// all in-flight pushes have exited before dropping the push closure.
    func wakeForStopAndInvalidate() {
      let claimed: ((@Sendable (UInt32, Int32) -> Bool)?, UInt32, (any MainLoopWakeSink)?) =
        condition.withLock {
          storage.withLock { current in
            guard !current.isInvalidated else { return (nil, 0, nil) }
            current.isInvalidated = true
            let sink = current.externalWakeSink
            current.externalWakeSink = nil
            let push = current.pushEvent
            if push != nil {
              current.inFlightPushCount += 1
            }
            return (push, current.windowID, sink)
          }
        }
      if let pushEvent = claimed.0 {
        let ok = pushEvent(claimed.1, 0)
        condition.withLock {
          let notify = storage.withLock { current -> Bool in
            if !ok {
              current.droppedPushCount &+= 1
            }
            current.inFlightPushCount -= 1
            return current.inFlightPushCount == 0
          }
          if notify {
            condition.broadcast()
          }
        }
      }
      claimed.2?.signal(.stop)
      condition.withLock {
        condition.wait { storage.withLock { $0.inFlightPushCount > 0 } }
        storage.withLock { $0.pushEvent = nil }
      }
    }

    func invalidate() {
      condition.withLock {
        storage.withLock { current in
          current.isInvalidated = true
          current.externalWakeSink = nil
        }
        condition.wait { storage.withLock { $0.inFlightPushCount > 0 } }
        storage.withLock { $0.pushEvent = nil }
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
