package import SerenaCore
package import SerenaHostSPI
import Synchronization

#if os(macOS)
  internal import SerenaMacWindow
#endif

/// Live cross-platform desktop window host backed by dynamically loaded `libSDL3`.
package final class SDL3WindowHost: BufferedMultiWindowHost, Sendable {
  package static let maxDrainBatchCount = 4_096

  internal struct ActiveLease: Sendable {
    let driver: SDL3Driver
    let window: SDLWindowHandle
    let windowID: UInt32
    let nsWindow: NativeSurfaceHandle?
    let macScrollBridge: SDL3MacScrollBridge?
    let liveResizeWatcher: SDL3LiveResizeWatcher?
  }

  internal struct TeardownResources: Sendable {
    let driver: SDL3Driver
    let window: SDLWindowHandle?
    let attachments: SDL3WindowAttachments
    let metalView: SDLMetalViewHandle?
    let macScrollBridge: SDL3MacScrollBridge?
    let macInputRegionHandle: (any MacInputRegionHandle)?
    let hitTestRegistration: SDL3HitTestRegistration
    let liveResizeWatcher: SDL3LiveResizeWatcher?
    let cursors: [SDLCursorHandle]
  }

  internal struct InternalState: Sendable {
    var driver: SDL3Driver?
    var window: SDLWindowHandle?
    var windowID: UInt32
    var nsWindow: NativeSurfaceHandle?
    var attachments: SDL3WindowAttachments
    var metalView: SDLMetalViewHandle?
    var macScrollBridge: SDL3MacScrollBridge?
    var macInputRegionHandle: (any MacInputRegionHandle)?
    var inputRegions = InputRegionRects()
    var fade = StateMachineRunner<SDL3OverlayFade>(initialState: .idle)
    var hitTestRegistration = SDL3HitTestRegistration()
    var liveResizeWatcher: SDL3LiveResizeWatcher?
    var cachedCursors: [CursorStyle: SDLCursorHandle] = [:]
    var windowState: WindowState
    var translator: SDL3EventTranslator
    var childFocused = false
    var nativeDropBridge: (any NativeDropBridge)?
    var syntheticQueue: [HostEvent] = []
    var activeEventPumpCount: Int = 0
    var closeRequested: Bool = false
    var quitRequested = false
  }

  package let videoDriverName: String
  package let sdlVersion: SDL3Version

  internal let state: Mutex<InternalState>
  internal let wakeShared: SDL3WakeHandle.SharedState
  internal let sdlClipboard: SDL3Clipboard

  package var clipboard: any ClipboardStore {
    sdlClipboard
  }

  package var wakeHandle: any WindowWakeHandle {
    SDL3WakeHandle(shared: wakeShared)
  }

  /// Attaches or detaches an external `MainLoopWakeSink` signaled strictly after committed enqueue
  /// and outside locks whenever this host wakes or closes with an active pump lease.
  package func attachExternalWakeSink(_ sink: (any MainLoopWakeSink)?) {
    wakeShared.setExternalWakeSink(sink)
  }

  /// Diagnostic count of SDL wake pushes rejected while this host was open.
  package var droppedWakePushCount: UInt64 {
    wakeShared.droppedPushCount
  }

  package var isQuitRequested: Bool { state.withLock { $0.quitRequested } }

  package var windowState: WindowState {
    state.withLock { $0.windowState }
  }

  /// Opens a live SDL3 window using `config` and optional `videoDriverOverride` (e.g. `"dummy"`).
  package init(
    config: WindowConfig = WindowConfig(),
    visible: Bool? = nil,
    overlaySpec: OverlaySpec? = nil,
    searchPaths: [String] = [],
    videoDriverOverride: String? = nil
  ) throws(SDL3HostError) {
    let (widthInt, heightInt) = try Self.validateWindowSize(config: config)
    let driver = try SDL3Driver.acquire(
      searchPaths: searchPaths,
      videoDriverOverride: videoDriverOverride
    )
    let effectiveVisible = visible ?? config.visible
    let flags = Self.buildWindowFlags(
      config: config,
      visible: effectiveVisible,
      overlaySpec: overlaySpec,
      videoDriverName: driver.videoDriverName
    )
    var attachments = SDL3WindowAttachments()
    let (window, windowID) = try Self.createAndVerifyWindow(
      attachments: &attachments, overlaySpec: overlaySpec,
      driver: driver,
      config: config,
      width: widthInt,
      height: heightInt,
      flags: flags
    )
    Self.applyInitialWindowConstraints(driver: driver, window: window, config: config)
    let nsWindow = Self.resolveCocoaWindowHandle(driver: driver, window: window)
    attachments.configure(
      nsWindow, config: config, overlaySpec: overlaySpec, visible: effectiveVisible,
      driver: driver, window: window)
    var effectiveConfig = config
    effectiveConfig.visible = effectiveVisible
    let initialState = Self.buildInitialWindowState(
      driver: driver, window: window, nsWindow: nsWindow,
      config: effectiveConfig, overlaySpec: overlaySpec
    )
    let wakeState = SDL3WakeHandle.SharedState(driver: driver, windowID: windowID)
    let macScrollBridge = Self.installMacScrollBridgeIfSupported(
      driver: driver, window: window, drawsWhileInactive: config.drawsWhileInactive,
      wakeShared: wakeState
    )
    let liveResizeWatcher = Self.installLiveResizeWatcherIfSupported(
      driver: driver, windowID: windowID, nsWindow: nsWindow, wakeShared: wakeState
    )
    let translator = SDL3EventTranslator(
      activeWindowID: windowID,
      logicalWidth: initialState.width,
      logicalHeight: initialState.height,
      scaleFactor: initialState.scaleFactor,
      wakeEventType: driver.wakeEventType,
      hasNativeMacScrollMonitor: macScrollBridge != nil,
      initialFocused: initialState.isFocused,
      initialVisible: initialState.isVisible
    )

    self.videoDriverName = driver.videoDriverName
    self.sdlVersion = driver.sdlVersion
    self.wakeShared = wakeState
    self.sdlClipboard = SDL3Clipboard { wakeState.wake() }
    sdlClipboard.refreshFromOSOnMainThread(driver: driver)
    self.state = Mutex(
      InternalState(
        driver: driver, window: window, windowID: windowID, nsWindow: nsWindow,
        attachments: attachments, macScrollBridge: macScrollBridge,
        liveResizeWatcher: liveResizeWatcher,
        windowState: initialState, translator: translator
      )
    )
    let wakeEventType = driver.wakeEventType
    let onEvict: (@Sendable (SDL3DecodedEvent) -> Void)?
    if let orderedInput = macScrollBridge?.orderedInput {
      onEvict = { event in
        if case .user(let type, _, let code) = event, type == wakeEventType, code != 0 {
          orderedInput.discard(code)
        }
      }
    } else {
      onEvict = nil
    }
    SDL3EventRouter.shared.register(windowID: windowID, onEvict: onEvict)
  }

  deinit {
    close()
  }

  private static func createAndVerifyWindow(
    attachments: inout SDL3WindowAttachments, overlaySpec: OverlaySpec?,
    driver: SDL3Driver,
    config: WindowConfig,
    width: Int32,
    height: Int32,
    flags: UInt64
  ) throws(SDL3HostError) -> (SDLWindowHandle, UInt32) {
    let window: SDLWindowHandle
    do {
      window = try attachments.createWindow(
        driver: driver, config: config, spec: overlaySpec, width: width, height: height,
        flags: flags
      )
    } catch {
      attachments.invalidate()
      driver.release()
      throw error
    }
    let windowID = driver.windowID(for: window)
    guard windowID != 0 else {
      let detail = driver.lastError()
      driver.destroyWindow(window)
      attachments.invalidate()
      driver.release()
      throw .windowCreationFailed("SDL_GetWindowID returned 0: \(detail)")
    }
    return (window, windowID)
  }
}

// MARK: - Event Pumping, Blocking Wait, & Main-Thread Clipboard Sync

extension SDL3WindowHost {
  package var nativeWindowHandle: NativeSurfaceHandle? {
    state.withLock { current in
      guard let handle = current.nsWindow, !handle.isNull else { return nil }
      return handle
    }
  }

  package func pollEvents() -> [HostEvent] {
    #if os(Linux)
      NativeEventLoopIntegration.shared.pump(timeoutMilliseconds: 0)
    #endif
    guard let lease = beginEventPump() else { return [] }
    defer { endEventPump() }
    return drainNonBlockingCore(maxBatch: Self.maxDrainBatchCount, lease: lease).events
  }

  /// Drains one bounded nonblocking batch of inbox and SDL events without calling
  /// `SDL_WaitEventTimeout` or pumping external `NativeEventLoopIntegration` providers.
  package func drainNonBlockingBatch(
    maxBatch: Int = SDL3WindowHost.maxDrainBatchCount
  ) -> NativeEventBatchResult {
    let effectiveMax = max(min(maxBatch, Self.maxDrainBatchCount), 1)
    guard let lease = beginEventPump() else {
      return NativeEventBatchResult(events: [], rawDrainedCount: 0, hasMorePending: false)
    }
    defer { endEventPump() }
    let batch = drainNonBlockingCore(maxBatch: effectiveMax, lease: lease)
    let hasMore =
      !isCloseRequested()
      && (batch.rawCount >= effectiveMax || hasNonEmptyDisplayBacklog(lease: lease))
    return NativeEventBatchResult(
      events: batch.events,
      rawDrainedCount: batch.rawCount,
      hasMorePending: hasMore
    )
  }

  private func drainNonBlockingCore(
    maxBatch: Int,
    lease: ActiveLease
  ) -> (events: [HostEvent], rawCount: Int) {
    sdlClipboard.flushPendingWritesOnMainThread(driver: lease.driver)
    lease.macScrollBridge?.refreshChildFocus()
    var decodedEvents = SDL3EventRouter.shared.drainInbox(
      forWindowID: lease.windowID,
      maxCount: maxBatch
    )
    let inboxDrained = decodedEvents.count
    let remaining = maxBatch - inboxDrained
    var rawSDLDrained = 0
    if remaining > 0 && !isCloseRequested() {
      let routed = SDL3EventRouter.shared.drainAndRouteCounted(
        driver: lease.driver,
        forWindowID: lease.windowID,
        firstEvent: nil,
        maxBatch: remaining,
        shouldContinue: { [weak self] in !(self?.isCloseRequested() ?? true) }
      )
      decodedEvents.append(contentsOf: routed.events)
      rawSDLDrained = routed.rawDrained
    }
    let rawCount = inboxDrained + rawSDLDrained
    if !isCloseRequested() {
      sdlClipboard.flushPendingWritesOnMainThread(driver: lease.driver)
      if Self.shouldRefreshClipboard(for: decodedEvents) {
        sdlClipboard.refreshFromOSOnMainThread(
          driver: lease.driver, offerChanged: decodedEvents.contains(.clipboardUpdate)
        )
      }
    }
    let finalized = finalizeEventBatch(
      decodedEvents: decodedEvents,
      lease: lease,
      maxBatch: maxBatch,
      rawBatchCount: rawCount
    )
    return (events: finalized, rawCount: rawCount)
  }

  /// Returns whether any registered peer window currently has buffered events awaiting drain.
  package func hasAnyPeerBufferedEvents() -> Bool {
    guard
      let ownID = state.withLock({ current -> UInt32? in
        guard current.windowState.isOpen && !current.closeRequested else { return nil }
        return current.windowID
      })
    else {
      return false
    }
    return SDL3EventRouter.shared.hasAnyBufferedEvents(excluding: ownID)
  }

  package var hasBufferedEvents: Bool {
    guard
      let windowID = state.withLock({ current -> UInt32? in
        guard current.windowState.isOpen && !current.closeRequested else { return nil }
        if !current.syntheticQueue.isEmpty { return 0 }
        return current.windowID
      })
    else {
      return false
    }
    if windowID == 0 {
      return true
    }
    return SDL3EventRouter.shared.inboxCount(forWindowID: windowID) > 0
  }

  package func drainBufferedEvents() -> [HostEvent] {
    guard let lease = beginEventPump() else { return [] }
    defer { endEventPump() }
    sdlClipboard.flushPendingWritesOnMainThread(driver: lease.driver)
    let decodedEvents = SDL3EventRouter.shared.drainInbox(
      forWindowID: lease.windowID,
      maxCount: Self.maxDrainBatchCount
    )
    if !isCloseRequested() {
      sdlClipboard.flushPendingWritesOnMainThread(driver: lease.driver)
      if Self.shouldRefreshClipboard(for: decodedEvents) {
        sdlClipboard.refreshFromOSOnMainThread(
          driver: lease.driver, offerChanged: decodedEvents.contains(.clipboardUpdate)
        )
      }
    }
    return finalizeEventBatch(decodedEvents: decodedEvents, lease: lease)
  }

  package func waitEvents(timeoutMilliseconds wait: Int32) -> [HostEvent] {
    let limited = hasActiveOverlayFade && (wait < 0 || wait > 8) ? Int32(8) : wait
    #if os(Linux)
      let timeoutMilliseconds = NativeEventLoopIntegration.shared.pump(timeoutMilliseconds: limited)
    #else
      let timeoutMilliseconds = limited
    #endif
    guard let lease = beginEventPump() else { return [] }
    defer { endEventPump() }
    sdlClipboard.flushPendingWritesOnMainThread(driver: lease.driver)
    if isCloseRequested() {
      return []
    }
    lease.macScrollBridge?.refreshChildFocus()
    let drained = waitAndDrainDecodedEvents(
      timeoutMilliseconds: timeoutMilliseconds,
      lease: lease
    )
    if !isCloseRequested() {
      sdlClipboard.flushPendingWritesOnMainThread(driver: lease.driver)
      if Self.shouldRefreshClipboard(for: drained.decoded) {
        sdlClipboard.refreshFromOSOnMainThread(
          driver: lease.driver, offerChanged: drained.decoded.contains(.clipboardUpdate)
        )
      }
    }
    return finalizeEventBatch(
      decodedEvents: drained.decoded,
      lease: lease,
      preDrainedScrollEvents: drained.preDrainedScroll,
      maxBatch: Self.maxDrainBatchCount,
      rawBatchCount: drained.rawCount
    )
  }

  private func waitAndDrainDecodedEvents(
    timeoutMilliseconds: Int32,
    lease: ActiveLease
  ) -> (decoded: [SDL3DecodedEvent], rawCount: Int, preDrainedScroll: [HostEvent]) {
    var decoded = SDL3EventRouter.shared.drainInbox(
      forWindowID: lease.windowID,
      maxCount: Self.maxDrainBatchCount
    )
    let inboxDrained = decoded.count
    var rawSDLDrained = 0
    var preDrainedScroll: [HostEvent] = []
    func drainSDL(firstEvent: SDL3DecodedEvent?, limit: Int) {
      let routed = SDL3EventRouter.shared.drainAndRouteCounted(
        driver: lease.driver,
        forWindowID: lease.windowID,
        firstEvent: firstEvent,
        maxBatch: limit,
        shouldContinue: { [weak self] in !(self?.isCloseRequested() ?? true) }
      )
      decoded.append(contentsOf: routed.events)
      rawSDLDrained = routed.rawDrained
    }
    if inboxDrained > 0 {
      let remaining = Self.maxDrainBatchCount - inboxDrained
      if remaining > 0 && !isCloseRequested() {
        drainSDL(firstEvent: nil, limit: remaining)
      }
    } else if timeoutMilliseconds == 0 || hasPendingSyntheticEvents() {
      drainSDL(firstEvent: nil, limit: Self.maxDrainBatchCount)
    } else {
      preDrainedScroll = lease.macScrollBridge?.drainEvents() ?? []
      if !preDrainedScroll.isEmpty {
        drainSDL(firstEvent: nil, limit: Self.maxDrainBatchCount)
      } else if let first = lease.driver.waitEventTimeout(timeoutMilliseconds) {
        if !isCloseRequested() {
          drainSDL(firstEvent: first, limit: Self.maxDrainBatchCount)
        } else {
          SDL3EventRouter.shared.routeDecoded(first)
        }
      }
    }
    return (decoded, inboxDrained + rawSDLDrained, preDrainedScroll)
  }

  package func enqueueSynthetic(_ event: HostEvent) {
    let shouldWake = state.withLock { current -> Bool in
      guard current.windowState.isOpen && !current.closeRequested else { return false }
      current.syntheticQueue.append(event)
      return true
    }
    if shouldWake {
      wakeShared.wake()
    }
  }

  package func present(framebuffer _: HostFramebuffer) {
    state.withLock { current in
      guard current.windowState.isOpen && !current.closeRequested else { return }
      current.windowState.needsRedraw = false
    }
  }

  package func requestRedraw() {
    let shouldWake = state.withLock { current -> Bool in
      guard current.windowState.isOpen && !current.closeRequested else { return false }
      current.windowState.needsRedraw = true
      return true
    }
    if shouldWake {
      wakeShared.wake()
    }
  }

  // MARK: - Shutdown & Event Pump Lifetime Fencing

  package func close() {
    var nativeDropBridge: (any NativeDropBridge)?
    var orderedInputToClear: SDL3NativeInputQueue?
    var shouldWakeBlockedPump = false
    var immediateTeardown: TeardownResources?
    var windowIDToUnregister: UInt32 = 0
    let shouldProceed = state.withLock { current -> Bool in
      guard current.windowState.isOpen || !current.closeRequested || current.driver != nil else {
        return false
      }
      if current.closeRequested && current.activeEventPumpCount > 0 {
        return false
      }
      let wasCloseRequested = current.closeRequested
      windowIDToUnregister = current.windowID
      current.windowID = 0
      current.closeRequested = true
      current.fade.send(.cancel)
      current.windowState.isOpen = false
      current.windowState.isFocused = false
      current.windowState.needsRedraw = false
      current.windowState.hasPendingCloseRequest = false
      current.syntheticQueue.removeAll(keepingCapacity: false)
      current.translator.setTextInputActive(false)
      current.translator.resetDropBatch()
      orderedInputToClear = current.macScrollBridge?.orderedInput
      nativeDropBridge = current.nativeDropBridge
      current.nativeDropBridge = nil
      if current.activeEventPumpCount > 0 {
        shouldWakeBlockedPump = !wasCloseRequested
      } else {
        immediateTeardown = Self.takeTeardownResources(from: &current)
      }
      return true
    }
    guard shouldProceed else { return }
    nativeDropBridge?.close()
    orderedInputToClear?.clearOnClose()
    if windowIDToUnregister != 0 {
      SDL3EventRouter.shared.unregister(windowID: windowIDToUnregister)
    }
    if shouldWakeBlockedPump {
      // Push wake, signal .stop, and invalidate atomically so Thread 0 exits wait and tears down.
      wakeShared.wakeForStopAndInvalidate()
      sdlClipboard.invalidate()
      return
    }
    if let immediateTeardown {
      // Uninstall macOS scroll monitor before invalidating wake state and before SDL_DestroyWindow.
      immediateTeardown.macScrollBridge?.uninstall()
    }
    wakeShared.invalidate()
    sdlClipboard.invalidate()
    if let immediateTeardown {
      Self.performTeardown(immediateTeardown)
    }
  }
}
