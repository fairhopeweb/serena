internal import CSDL3
private import SerenaCore
package import SerenaHostSPI
package import SerenaLayout
import Synchronization

#if os(macOS)
  private import SerenaMacWindow
#endif

extension SDL3WindowHost {
  // MARK: - Main-Thread Clipboard Sync

  /// Flushes writes and reads on the owning platform clipboard, including pending image reads.
  /// Must be called on OS Thread 0.
  package func syncClipboardOnMainThread() {
    guard let lease = beginEventPump() else { return }
    defer { endEventPump() }
    sdlClipboard.syncOnMainThread(driver: lease.driver)
  }

  /// Alias for `syncClipboardOnMainThread()` flushing queued clipboard writes on OS Thread 0.
  package func flushClipboardOnMainThread() {
    syncClipboardOnMainThread()
  }

  // MARK: - Cursor, Title, & IME Control

  package func setCursor(_ style: CursorStyle) {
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

  package func setTitle(_ title: String) {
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

  package func startTextInput() {
    guard let lease = beginEventPump() else { return }
    defer { endEventPump() }
    lease.driver.startTextInput(for: lease.window)
    state.withLock { current in
      if !current.closeRequested { current.translator.setTextInputActive(true) }
    }
  }

  package func stopTextInput() {
    // Platform callbacks can re-enter the host. Pin native handles without holding its mutex.
    guard let lease = beginEventPump() else { return }
    defer { endEventPump() }
    #if os(macOS)
      if let window = lease.nsWindow { MacTextInput.discardMarkedText(in: window) }
    #endif
    let cutoff = lease.driver.stopTextInput(for: lease.window)
    state.withLock { current in
      current.translator.setTextInputActive(false, stoppedAtNS: cutoff)
      current.syntheticQueue.removeAll { $0.belongsToTextInputSession }
    }
  }

  package func setTextInputArea(rect: LayoutRect, cursorOffset: Int32) {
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

  package func setMinSize(width: Float, height: Float) {
    state.withLock { current in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return
      }
      let safeW = width.isFinite ? max(width, 0.0) : 0.0
      let safeH = height.isFinite ? max(height, 0.0) : 0.0
      driver.setWindowMinimumSize(
        for: window,
        width: Self.clampToInt32(safeW),
        height: Self.clampToInt32(safeH)
      )
    }
  }

  package func setMaxSize(width: Float, height: Float) {
    state.withLock { current in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return
      }
      let safeW = width.isFinite ? max(width, 0.0) : 0.0
      let safeH = height.isFinite ? max(height, 0.0) : 0.0
      driver.setWindowMaximumSize(
        for: window,
        width: Self.clampToInt32(safeW),
        height: Self.clampToInt32(safeH)
      )
    }
  }

  package func setTitlebarStyle(_ style: TitlebarStyle) {
    let shouldWake = state.withLock { current -> Bool in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return false
      }
      if let nsWindow = current.nsWindow {
        SDL3MacWindowChrome.applyTitlebarStyle(style, to: nsWindow)
      }
      let nextInsets = Self.querySafeAreaInsets(
        driver: driver,
        window: window,
        nsWindow: current.nsWindow,
        logicalWidth: current.windowState.width,
        logicalHeight: current.windowState.height
      )
      guard nextInsets != current.windowState.safeAreaInsets else { return false }
      current.windowState.safeAreaInsets = nextInsets
      current.windowState.needsRedraw = true
      current.syntheticQueue.append(.safeAreaChange(nextInsets))
      return true
    }
    if shouldWake {
      wakeShared.wake()
    }
  }

  package func setDragRegions(_ regions: [LayoutRect]) {
    state.withLock { current in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return
      }
      current.hitTestRegistration.updateRegions(regions, on: window, driver: driver)
    }
  }

  package func raise() {
    state.withLock { current in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return
      }
      driver.raiseWindow(window)
    }
  }

  package func setLiveResizeHandler(
    _ handler: (@Sendable (_ inLiveResize: Bool, _ width: Float?, _ height: Float?) -> Void)?
  ) {
    let watcher = state.withLock { current -> SDL3LiveResizeWatcher? in
      guard current.windowState.isOpen, !current.closeRequested else { return nil }
      return current.liveResizeWatcher
    }
    watcher?.setLiveResizeHandler(handler)
  }
}

// MARK: - Internal Routing & Event Batch Helpers

extension SDL3WindowHost {

  /// Acquires an event-pump lease keeping native window and display resources alive across an
  /// external Thread-0 wait or asynchronous display-source retirement. Returns `false` if closed.
  /// Every `true` return must be balanced by exactly one call to `endExternalEventWait()`.
  package func beginExternalEventWait() -> Bool {
    beginEventPump() != nil
  }

  /// Releases an event-pump lease previously acquired by `beginExternalEventWait()`, performing
  /// deferred native teardown if `close()` was requested while the lease was active.
  package func endExternalEventWait() {
    endEventPump()
  }

  /// Executes `body` while holding an event-pump lease, returning `nil` if the host is already
  /// closed. Any `close()` requested during `body` signals `.stop` and defers teardown until exit.
  package func withEventPumpLease<R>(_ body: () throws -> R) rethrows -> R? {
    guard beginExternalEventWait() else { return nil }
    defer { endExternalEventWait() }
    return try body()
  }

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
        nsWindow: current.nsWindow,
        macScrollBridge: current.macScrollBridge,
        liveResizeWatcher: current.liveResizeWatcher
      )
    }
  }

  internal func endEventPump() {
    var deferredTeardown: TeardownResources?
    state.withLock { current in
      guard current.activeEventPumpCount > 0 else { return }
      current.activeEventPumpCount -= 1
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

  package var nativeSurfaceMonitor: (any MacScrollMonitorHandle)? {
    state.withLock { $0.macScrollBridge }?.surfaceMonitor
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
    let pushed = lease.driver.pushDecodedEvent(event)
    if pushed {
      wakeShared.signalFallbackWake()
    }
    return pushed
  }

  /// Posts an ordinary SDL application-quit event to the process queue.
  @discardableResult
  package func pushQuitEvent() -> Bool {
    pushSDLEvent(.quit())
  }

  internal func finalizeEventBatch(
    decodedEvents: [SDL3DecodedEvent],
    lease: ActiveLease,
    preDrainedScrollEvents: [HostEvent] = [],
    maxBatch: Int = SDL3WindowHost.maxDrainBatchCount,
    rawBatchCount: Int? = nil
  ) -> [HostEvent] {
    sampleOverlayFade(lease)
    let queries = SDL3WindowEventQueries(
      queryDisplayScale: { lease.driver.windowDisplayScale(for: lease.window) },
      querySystemTheme: { lease.driver.systemTheme() },
      queryWindowSize: { lease.driver.windowSize(for: lease.window) },
      queryWindowPixelSize: { lease.driver.windowSizeInPixels(for: lease.window) }
    )
    let nativeScrollEvents = lease.macScrollBridge?.drainEvents() ?? []
    let liveResizeEvents = lease.liveResizeWatcher?.syncAndDrainEvents() ?? []
    let shouldDrainOverflow = (rawBatchCount ?? decodedEvents.count) < maxBatch
    return state.withLock { current in
      guard current.windowState.isOpen && !current.closeRequested else { return [] }
      var output: [HostEvent] = []
      if !current.syntheticQueue.isEmpty {
        swap(&output, &current.syntheticQueue)
        for event in output {
          Self.applyWindowEffects(of: event, to: &current.windowState)
        }
      }
      Self.appendNativeScrollEvents(
        preDrainedScrollEvents,
        translator: &current.translator,
        windowState: &current.windowState,
        output: &output
      )
      for event in liveResizeEvents {
        Self.applyWindowEffects(of: event, to: &current.windowState)
        output.append(event)
      }
      let sawGeometryChange = Self.appendDecodedEvents(
        decodedEvents, lease: lease, queries: queries,
        shouldDrainOverflow: shouldDrainOverflow, current: &current, output: &output)
      if sawGeometryChange {
        let nextInsets = Self.querySafeAreaInsets(
          driver: lease.driver,
          window: lease.window,
          nsWindow: lease.nsWindow,
          logicalWidth: current.windowState.width,
          logicalHeight: current.windowState.height
        )
        if nextInsets != current.windowState.safeAreaInsets {
          let safeEvent = HostEvent.safeAreaChange(nextInsets)
          Self.applyWindowEffects(of: safeEvent, to: &current.windowState)
          output.append(safeEvent)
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

  private static func appendDecodedEvents(
    _ decodedEvents: [SDL3DecodedEvent], lease: ActiveLease, queries: SDL3WindowEventQueries,
    shouldDrainOverflow: Bool, current: inout InternalState, output: inout [HostEvent]
  ) -> Bool {
    var sawGeometryChange = false
    let ordered = lease.macScrollBridge?.orderedInput
    for decoded in decodedEvents {
      if case .quit = decoded { current.quitRequested = true }
      if case .user(let type, _, let code) = decoded, type == lease.driver.wakeEventType,
        code != 0, let sample = ordered?.take(code)
      {
        Self.appendNativeInput(sample, current: &current, output: &output)
        continue
      }
      if current.childFocused {
        switch decoded {
        case .key, .textInput, .textEditing: continue
        default: break
        }
      }
      let translated = current.translator.translate(decoded, queries: queries)
      if translated.needsRedraw {
        current.windowState.needsRedraw = true
      }
      for event in translated.events {
        if case .resize = event { sawGeometryChange = true }
        if case .scaleChange = event { sawGeometryChange = true }
        Self.applyWindowEffects(of: event, to: &current.windowState)
        output.append(event)
      }
    }
    if shouldDrainOverflow, let ordered {
      for sample in ordered.drainOverflow() {
        Self.appendNativeInput(sample, current: &current, output: &output)
      }
    }
    return sawGeometryChange
  }

  private static func appendNativeInput(
    _ input: MacInputSample, current: inout InternalState, output: inout [HostEvent]
  ) {
    switch input {
    case .childFocused: current.childFocused = true
    case .childResigned: current.childFocused = false
    default: break
    }
    guard let event = SDL3MacScrollBridge.translate(input) else { return }
    if case .pointer(let pointer) = event {
      current.translator.lastPointerPosition = pointer.position
    }
    applyWindowEffects(of: event, to: &current.windowState)
    output.append(event)
  }

  internal static func appendNativeScrollEvents(
    _ events: [HostEvent],
    translator: inout SDL3EventTranslator,
    windowState: inout WindowState,
    output: inout [HostEvent]
  ) {
    for event in events {
      switch event {
      case .scroll(let scroll): translator.lastPointerPosition = scroll.position
      case .pointer(let pointer): translator.lastPointerPosition = pointer.position
      case .modifiersChanged(let flags):
        guard windowState.isFocused, translator.scenePhaseState.currentPhase == .active else {
          continue
        }
        translator.pressedModifiers = flags
      default: break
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
      attachments: current.attachments,
      metalView: current.metalView,
      macScrollBridge: current.macScrollBridge,
      macInputRegionHandle: current.macInputRegionHandle,
      hitTestRegistration: current.hitTestRegistration,
      liveResizeWatcher: current.liveResizeWatcher,
      cursors: Array(current.cachedCursors.values)
    )
    current.driver = nil
    current.window = nil
    current.nsWindow = nil
    current.attachments = SDL3WindowAttachments()
    current.metalView = nil
    current.macScrollBridge = nil
    current.macInputRegionHandle = nil
    current.liveResizeWatcher = nil
    current.cachedCursors.removeAll(keepingCapacity: false)
    return resources
  }

  internal static func performTeardown(_ resources: TeardownResources) {
    #if os(Linux)
      NativeEventLoopIntegration.shared.prepareWindowClose()
    #endif
    resources.liveResizeWatcher?.uninstall(from: resources.driver)
    resources.hitTestRegistration.uninstall(from: resources.window, driver: resources.driver)
    resources.macScrollBridge?.uninstall()
    resources.macInputRegionHandle?.invalidate()
    for cursor in resources.cursors {
      resources.driver.destroyCursor(cursor)
    }
    if let metalView = resources.metalView {
      resources.driver.metalDestroyView(metalView)
    }
    if let window = resources.window {
      resources.driver.destroyWindow(window)
    }
    resources.attachments.invalidate()
    resources.driver.release()
  }
}
