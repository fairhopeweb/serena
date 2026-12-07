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

  // MARK: - Internal Routing & Event Batch Helpers

  internal var sdlWindowID: UInt32 {
    state.withLock { $0.windowID }
  }

  @discardableResult
  internal func pushSDLEvent(_ event: SDL3DecodedEvent) -> Bool {
    guard let lease = beginEventPump() else { return false }
    defer { endEventPump() }
    return lease.driver.pushDecodedEvent(event)
  }

  internal func finalizeEventBatch(
    decodedEvents: [SDL3DecodedEvent],
    lease: ActiveLease
  ) -> [HostEvent] {
    let queries = SDL3WindowEventQueries(
      queryDisplayScale: { lease.driver.windowDisplayScale(for: lease.window) },
      querySystemTheme: { lease.driver.systemTheme() },
      queryWindowSize: { lease.driver.windowSize(for: lease.window) },
      queryWindowPixelSize: { lease.driver.windowSizeInPixels(for: lease.window) }
    )
    return state.withLock { current in
      guard current.windowState.isOpen && !current.closeRequested else { return [] }
      var output: [HostEvent] = []
      if !current.syntheticQueue.isEmpty {
        let synthetic = current.syntheticQueue
        current.syntheticQueue.removeAll(keepingCapacity: true)
        for event in synthetic {
          Self.applyWindowEffects(of: event, to: &current.windowState)
          output.append(event)
        }
      }
      for decoded in decodedEvents {
        let translated = current.translator.translate(decoded, queries: queries)
        if translated.needsRedraw {
          current.windowState.needsRedraw = true
        }
        for event in translated.events {
          Self.applyWindowEffects(of: event, to: &current.windowState)
          output.append(event)
        }
      }
      return output
    }
  }

  internal static func takeTeardownResources(
    from current: inout InternalState
  ) -> TeardownResources? {
    guard let driver = current.driver else { return nil }
    let resources = TeardownResources(
      driver: driver,
      window: current.window,
      metalView: current.metalView,
      cursors: Array(current.cachedCursors.values)
    )
    current.driver = nil
    current.window = nil
    current.metalView = nil
    current.cachedCursors.removeAll(keepingCapacity: false)
    return resources
  }

  internal static func performTeardown(_ resources: TeardownResources) {
    for cursor in resources.cursors {
      resources.driver.destroyCursor(cursor)
    }
    if let metalView = resources.metalView {
      resources.driver.metalDestroyView(metalView)
    }
    if let window = resources.window {
      resources.driver.destroyWindow(window)
    }
    resources.driver.release()
  }
}
