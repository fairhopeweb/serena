import Synchronization

/// Thread-safe handle pushing a registered SDL3 wake user event to unblock
/// `SDL3WindowHost.waitEvents(timeoutMilliseconds:)`. Safe no-op after `close()`.
public struct SDL3WakeHandle: WindowWakeHandle, Sendable {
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
      storage.withLock { current in
        guard let driver = current.driver else { return }
        _ = driver.pushWakeEvent(windowID: current.windowID)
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

  public func wake() {
    shared.wake()
  }
}

/// Thread-safe `ClipboardStore` synchronizing with SDL3's OS text clipboard strictly on the
/// main thread (Thread 0) while serving instant, lock-protected reads and writes from any actor.
///
/// Rich MIME types (`.html`, `.png`, `.uriList`, `.custom`, and `isConcealed`) are retained in
/// memory alongside the synchronized OS plain-text representation. Writes and clears trigger the
/// host wake handle so Thread 0 flushes them to `SDL_SetClipboardText` immediately.
public final class SDL3Clipboard: ClipboardStore, Sendable {
  private struct Storage: Sendable {
    var isOpen: Bool = true
    var cachedPayload: ClipboardPayload?
    var cachedOSText: String?
    var pendingOSWrite: String?
    var pendingOSClear: Bool = false
  }

  private let storage: Mutex<Storage>
  private let wakeShared: SDL3WakeHandle.SharedState

  internal init(initialOSText: String?, wakeShared: SDL3WakeHandle.SharedState) {
    let initialPayload = initialOSText.map { ClipboardPayload.plainText($0) }
    self.storage = Mutex(
      Storage(
        isOpen: true,
        cachedPayload: initialPayload,
        cachedOSText: initialOSText,
        pendingOSWrite: nil,
        pendingOSClear: false
      )
    )
    self.wakeShared = wakeShared
  }

  internal func invalidate() {
    storage.withLock { current in
      current.isOpen = false
      current.cachedPayload = nil
      current.cachedOSText = nil
      current.pendingOSWrite = nil
      current.pendingOSClear = false
    }
  }

  public func read() -> ClipboardPayload? {
    storage.withLock { current in
      guard current.isOpen else { return nil }
      return current.cachedPayload
    }
  }

  public func write(_ payload: ClipboardPayload) {
    let shouldWake = storage.withLock { current -> Bool in
      guard current.isOpen else { return false }
      current.cachedPayload = payload
      if let text = payload.plainText {
        current.pendingOSWrite = text
        current.pendingOSClear = false
      } else {
        // Clear any stale OS text so non-text payloads (e.g. PNG-only) are not shadowed.
        current.pendingOSWrite = nil
        current.pendingOSClear = true
      }
      return true
    }
    if shouldWake {
      wakeShared.wake()
    }
  }

  public func availableTypes() -> [ClipboardMIME] {
    read()?.availableTypes ?? []
  }

  public func clear() {
    let shouldWake = storage.withLock { current -> Bool in
      guard current.isOpen else { return false }
      current.cachedPayload = nil
      current.pendingOSWrite = nil
      current.pendingOSClear = true
      return true
    }
    if shouldWake {
      wakeShared.wake()
    }
  }

  /// Flushes any pending writes/clears to `SDL_SetClipboardText` and refreshes from
  /// `SDL_GetClipboardText`. Must only be called on OS Thread 0 while `driver` is alive.
  internal func syncOnMainThread(driver: SDL3Driver) {
    let pending = storage.withLock { current -> (write: String?, clear: Bool, open: Bool) in
      guard current.isOpen else { return (nil, false, false) }
      let write = current.pendingOSWrite
      let clear = current.pendingOSClear
      current.pendingOSWrite = nil
      current.pendingOSClear = false
      return (write, clear, true)
    }
    guard pending.open else { return }

    if let text = pending.write {
      if driver.setClipboardText(text) {
        storage.withLock { current in
          if current.isOpen {
            current.cachedOSText = text
          }
        }
      }
    } else if pending.clear {
      if driver.setClipboardText("") {
        storage.withLock { current in
          if current.isOpen {
            current.cachedOSText = nil
          }
        }
      }
    }

    let osText = driver.getClipboardText()
    storage.withLock { current in
      guard current.isOpen, current.pendingOSWrite == nil, !current.pendingOSClear else { return }
      guard osText != current.cachedOSText else { return }
      current.cachedOSText = osText
      if let osText {
        if current.cachedPayload?.plainText != osText {
          current.cachedPayload = .plainText(osText)
        }
      } else if current.cachedPayload?.plainText != nil {
        current.cachedPayload = nil
      }
    }
  }
}
