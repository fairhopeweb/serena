import Synchronization

/// Live cross-platform desktop window host backed by dynamically loaded `libSDL3`.
public final class SDL3WindowHost: LiveWindowHost, Sendable {
  internal static let maxDrainBatchCount = 4_096

  internal struct ActiveLease: Sendable {
    let driver: SDL3Driver
    let window: SDLWindowHandle
    let windowID: UInt32
  }

  internal struct TeardownResources: Sendable {
    let driver: SDL3Driver
    let window: SDLWindowHandle?
    let metalView: SDLMetalViewHandle?
    let cursors: [SDLCursorHandle]
  }

  internal struct InternalState: Sendable {
    var driver: SDL3Driver?
    var window: SDLWindowHandle?
    var windowID: UInt32
    var metalView: SDLMetalViewHandle?
    var cachedCursors: [CursorStyle: SDLCursorHandle] = [:]
    var windowState: WindowState
    var translator: SDL3EventTranslator
    var syntheticQueue: [HostEvent] = []
    var activeEventPumpCount: Int = 0
    var closeRequested: Bool = false
  }

  public let videoDriverName: String
  public let sdlVersion: SDL3Version

  internal let state: Mutex<InternalState>
  internal let wakeShared: SDL3WakeHandle.SharedState
  internal let sdlClipboard: SDL3Clipboard

  public var clipboard: any ClipboardStore {
    sdlClipboard
  }

  public var wakeHandle: any WindowWakeHandle {
    SDL3WakeHandle(shared: wakeShared)
  }

  public var windowState: WindowState {
    state.withLock { $0.windowState }
  }

  /// Opens a live SDL3 window using `config` and optional `videoDriverOverride` (e.g. `"dummy"`).
  public init(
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
    let window: SDLWindowHandle
    do {
      window = try Self.createWindowWithFallback(
        driver: driver,
        title: config.title,
        width: widthInt,
        height: heightInt,
        flags: flags
      )
    } catch {
      driver.release()
      throw error
    }

    let windowID = driver.windowID(for: window)
    guard windowID != 0 else {
      let detail = driver.lastError()
      driver.destroyWindow(window)
      driver.release()
      throw .windowCreationFailed("SDL_GetWindowID returned 0: \(detail)")
    }
    let initialState = Self.buildInitialWindowState(
      driver: driver,
      window: window,
      config: config,
      overlaySpec: overlaySpec
    )
    let translator = SDL3EventTranslator(
      activeWindowID: windowID,
      logicalWidth: initialState.width,
      logicalHeight: initialState.height,
      scaleFactor: initialState.scaleFactor,
      wakeEventType: driver.wakeEventType
    )
    let wakeState = SDL3WakeHandle.SharedState(driver: driver, windowID: windowID)
    let initialOSText = driver.getClipboardText()

    self.videoDriverName = driver.videoDriverName
    self.sdlVersion = driver.sdlVersion
    self.wakeShared = wakeState
    self.sdlClipboard = SDL3Clipboard(initialOSText: initialOSText, wakeShared: wakeState)
    self.state = Mutex(
      InternalState(
        driver: driver,
        window: window,
        windowID: windowID,
        windowState: initialState,
        translator: translator
      )
    )
    SDL3EventRouter.shared.register(windowID: windowID)
  }

  deinit {
    close()
  }

  // MARK: - Event Pumping, Blocking Wait, & Main-Thread Clipboard Sync

  public func pollEvents() -> [HostEvent] {
    guard let lease = beginEventPump() else { return [] }
    defer { endEventPump() }
    sdlClipboard.syncOnMainThread(driver: lease.driver)
    var decodedEvents = SDL3EventRouter.shared.drainInbox(
      forWindowID: lease.windowID,
      maxCount: Self.maxDrainBatchCount
    )
    let remaining = Self.maxDrainBatchCount - decodedEvents.count
    if remaining > 0 && !isCloseRequested() {
      let routed = SDL3EventRouter.shared.drainAndRoute(
        driver: lease.driver,
        forWindowID: lease.windowID,
        firstEvent: nil,
        maxBatch: remaining,
        shouldContinue: { [weak self] in !(self?.isCloseRequested() ?? true) }
      )
      decodedEvents.append(contentsOf: routed)
    }
    return finalizeEventBatch(decodedEvents: decodedEvents, lease: lease)
  }

  public func waitEvents(timeoutMilliseconds: Int32) -> [HostEvent] {
    guard let lease = beginEventPump() else { return [] }
    defer { endEventPump() }
    sdlClipboard.syncOnMainThread(driver: lease.driver)
    if isCloseRequested() {
      return []
    }
    var decodedEvents = SDL3EventRouter.shared.drainInbox(
      forWindowID: lease.windowID,
      maxCount: Self.maxDrainBatchCount
    )
    if !decodedEvents.isEmpty {
      let remaining = Self.maxDrainBatchCount - decodedEvents.count
      if remaining > 0 && !isCloseRequested() {
        decodedEvents.append(
          contentsOf: SDL3EventRouter.shared.drainAndRoute(
            driver: lease.driver,
            forWindowID: lease.windowID,
            firstEvent: nil,
            maxBatch: remaining,
            shouldContinue: { [weak self] in !(self?.isCloseRequested() ?? true) }
          )
        )
      }
    } else if timeoutMilliseconds == 0 || hasPendingSyntheticEvents() {
      decodedEvents = SDL3EventRouter.shared.drainAndRoute(
        driver: lease.driver,
        forWindowID: lease.windowID,
        firstEvent: nil,
        maxBatch: Self.maxDrainBatchCount,
        shouldContinue: { [weak self] in !(self?.isCloseRequested() ?? true) }
      )
    } else if let first = lease.driver.waitEventTimeout(timeoutMilliseconds) {
      if !isCloseRequested() {
        decodedEvents = SDL3EventRouter.shared.drainAndRoute(
          driver: lease.driver,
          forWindowID: lease.windowID,
          firstEvent: first,
          maxBatch: Self.maxDrainBatchCount,
          shouldContinue: { [weak self] in !(self?.isCloseRequested() ?? true) }
        )
      } else {
        SDL3EventRouter.shared.routeDecoded(first)
      }
    }
    if !isCloseRequested() {
      sdlClipboard.syncOnMainThread(driver: lease.driver)
    }
    return finalizeEventBatch(decodedEvents: decodedEvents, lease: lease)
  }

  public func enqueueSynthetic(_ event: HostEvent) {
    let shouldWake = state.withLock { current -> Bool in
      guard current.windowState.isOpen && !current.closeRequested else { return false }
      current.syntheticQueue.append(event)
      return true
    }
    if shouldWake {
      wakeShared.wake()
    }
  }

  public func present(framebuffer _: HostFramebuffer) {
    state.withLock { current in
      guard current.windowState.isOpen && !current.closeRequested else { return }
      current.windowState.needsRedraw = false
    }
  }

  public func requestRedraw() {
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

  public func close() {
    var shouldWakeBlockedPump = false
    var immediateTeardown: TeardownResources?
    var windowIDToUnregister: UInt32 = 0
    state.withLock { current in
      guard current.windowState.isOpen || !current.closeRequested || current.driver != nil else {
        return
      }
      windowIDToUnregister = current.windowID
      current.windowID = 0
      current.closeRequested = true
      current.windowState.isOpen = false
      current.windowState.isFocused = false
      current.windowState.needsRedraw = false
      current.windowState.hasPendingCloseRequest = false
      current.syntheticQueue.removeAll(keepingCapacity: false)
      current.translator.setTextInputActive(false)
      current.translator.resetDropBatch()
      if current.activeEventPumpCount > 0 {
        shouldWakeBlockedPump = true
      } else {
        immediateTeardown = Self.takeTeardownResources(from: &current)
      }
    }
    if windowIDToUnregister != 0 {
      SDL3EventRouter.shared.unregister(windowID: windowIDToUnregister)
    }
    if shouldWakeBlockedPump {
      // Push wake BEFORE invalidating so Thread 0 exits `SDL_WaitEventTimeout` and performs teardown.
      wakeShared.wake()
    }
    wakeShared.invalidate()
    sdlClipboard.invalidate()
    if let immediateTeardown {
      Self.performTeardown(immediateTeardown)
    }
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
      return ActiveLease(driver: driver, window: window, windowID: current.windowID)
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
}
