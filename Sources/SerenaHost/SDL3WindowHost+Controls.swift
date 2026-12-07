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

  internal func beginEventPump() -> ActiveLease? {
    state.withLock { current in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return nil
      }
      current.activeEventPumpCount += 1
      return ActiveLease(
        driver: driver,
        window: window,
        windowID: current.windowID,
        macScrollBridge: current.macScrollBridge
      )
    }
  }

  internal func endEventPump() {
    var deferredTeardown: TeardownResources?
    state.withLock { current in
      current.activeEventPumpCount = max(current.activeEventPumpCount - 1, 0)
      if current.activeEventPumpCount == 0 && current.closeRequested {
        deferredTeardown = Self.takeTeardownResources(from: &current)
      }
    }
    if let deferredTeardown {
      deferredTeardown.macScrollBridge?.uninstall()
      wakeShared.invalidate()
      sdlClipboard.invalidate()
      Self.performTeardown(deferredTeardown)
    }
  }

  internal func isCloseRequested() -> Bool {
    state.withLock { $0.closeRequested }
  }

  internal func hasPendingSyntheticEvents() -> Bool {
    state.withLock { !$0.syntheticQueue.isEmpty }
  }

  internal var sdlWindowID: UInt32 {
    state.withLock { $0.windowID }
  }

  internal var hasNativeMacScrollMonitor: Bool {
    state.withLock { $0.macScrollBridge != nil }
  }

  internal static func shouldRefreshClipboard(for decodedEvents: [SDL3DecodedEvent]) -> Bool {
    decodedEvents.contains { event in
      switch event {
      case .clipboardUpdate, .windowFocusGained:
        return true
      default:
        return false
      }
    }
  }

  @discardableResult
  internal func pushSDLEvent(_ event: SDL3DecodedEvent) -> Bool {
    guard let lease = beginEventPump() else { return false }
    defer { endEventPump() }
    return lease.driver.pushDecodedEvent(event)
  }

  internal func finalizeEventBatch(
    decodedEvents: [SDL3DecodedEvent],
    lease: ActiveLease,
    preDrainedScrollEvents: [HostEvent] = []
  ) -> [HostEvent] {
    let queries = SDL3WindowEventQueries(
      queryDisplayScale: { lease.driver.windowDisplayScale(for: lease.window) },
      querySystemTheme: { lease.driver.systemTheme() },
      queryWindowSize: { lease.driver.windowSize(for: lease.window) },
      queryWindowPixelSize: { lease.driver.windowSizeInPixels(for: lease.window) }
    )
    let nativeScrollEvents = lease.macScrollBridge?.drainEvents() ?? []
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
      Self.appendNativeScrollEvents(
        preDrainedScrollEvents,
        translator: &current.translator,
        windowState: &current.windowState,
        output: &output
      )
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
      Self.appendNativeScrollEvents(
        nativeScrollEvents,
        translator: &current.translator,
        windowState: &current.windowState,
        output: &output
      )
      return output
    }
  }

  internal static func appendNativeScrollEvents(
    _ events: [HostEvent],
    translator: inout SDL3EventTranslator,
    windowState: inout WindowState,
    output: inout [HostEvent]
  ) {
    for event in events {
      if case .scroll(let scroll) = event {
        translator.lastPointerPosition = scroll.position
      }
      applyWindowEffects(of: event, to: &windowState)
      output.append(event)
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
      macScrollBridge: current.macScrollBridge,
      cursors: Array(current.cachedCursors.values)
    )
    current.driver = nil
    current.window = nil
    current.metalView = nil
    current.macScrollBridge = nil
    current.cachedCursors.removeAll(keepingCapacity: false)
    return resources
  }

  internal static func performTeardown(_ resources: TeardownResources) {
    resources.macScrollBridge?.uninstall()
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
