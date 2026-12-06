internal import CSDL3
public import SerenaLayout
import Synchronization

extension SDL3WindowHost {
  // MARK: - Main-Thread Clipboard Sync

  /// Flushes pending clipboard writes/clears to SDL3 and refreshes external OS clipboard text.
  /// Must be called on OS Thread 0.
  public func syncClipboardOnMainThread() {
    guard let lease = beginEventPump() else { return }
    defer { endEventPump() }
    sdlClipboard.syncOnMainThread(driver: lease.driver)
  }

  /// Alias for `syncClipboardOnMainThread()` flushing queued clipboard writes on OS Thread 0.
  public func flushClipboardOnMainThread() {
    syncClipboardOnMainThread()
  }

  // MARK: - Cursor, Title, & IME Control

  public func setCursor(_ style: CursorStyle) {
    state.withLock { current in
      guard current.windowState.isOpen, !current.closeRequested, let driver = current.driver else {
        return
      }
      if let cached = current.cachedCursors[style] {
        driver.setCursor(cached)
        return
      }
      if let created = driver.createSystemCursor(style) {
        current.cachedCursors[style] = created
        driver.setCursor(created)
      }
    }
  }

  public func setTitle(_ title: String) {
    state.withLock { current in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return
      }
      driver.setWindowTitle(title, for: window)
      current.windowState.title = title
    }
  }

  public func startTextInput() {
    state.withLock { current in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return
      }
      driver.startTextInput(for: window)
      current.translator.setTextInputActive(true)
    }
  }

  public func stopTextInput() {
    state.withLock { current in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return
      }
      driver.stopTextInput(for: window)
      current.translator.setTextInputActive(false)
    }
  }

  public func setTextInputArea(rect: LayoutRect, cursorOffset: Int32) {
    state.withLock { current in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return
      }
      let sdlRect = SerenaSDLRect(
        x: Self.clampToInt32(rect.x),
        y: Self.clampToInt32(rect.y),
        w: max(Self.clampToInt32(rect.width), 0),
        h: max(Self.clampToInt32(rect.height), 0)
      )
      driver.setTextInputArea(for: window, rect: sdlRect, cursor: max(cursorOffset, 0))
    }
  }
}
