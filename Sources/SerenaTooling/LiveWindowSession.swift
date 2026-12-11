public import Logging
public import SerenaA11y
internal import SerenaCore
public import SerenaHost
public import SerenaInspector
internal import SerenaLayout
internal import SerenaRender
public import SerenaUI
public import ServiceLifecycle

/// Interactive desktop window loop coordinating OS Thread 0 event pumping (`LiveWindowHost`),
/// reactive view/layout commits (`@AppActor`), independent swapchain presentation (`@RenderActor`),
/// and concurrent `ServiceGroup` lifecycle management (`LiveShutdownBridgeService`, optional
/// `InspectorServer`, and optional `HotTokenWatcherService`).
public enum LiveWindowSession {
  public typealias WindowFactory = @MainActor (WindowConfig) throws -> any LiveWindowHost
  public typealias ReadyCallback = @Sendable (LiveWindowController, String?) async throws -> Void

  internal struct ShellSyncState: Sendable {
    var isTextInputActive: Bool = false
    var lastTextInputRect: LayoutRect?
    var lastCursorStyle: CursorStyle = .default
  }

  internal struct BackgroundRuntime: Sendable {
    let serviceGroup: ServiceGroup
    let inspectorServer: InspectorServer?
    let groupTask: Task<Void, any Error>
  }

  internal struct SessionCallbacks: Sendable {
    let onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?
    let onReady: ReadyCallback?
    let onServiceGroupReady: (@Sendable (ServiceGroup) -> Void)?

    var hasExternalCallbacks: Bool {
      onReady != nil || onInspectorReady != nil || onServiceGroupReady != nil
    }
  }

  internal struct LoopContext: Sendable {
    let window: any LiveWindowHost
    let driver: any LiveAppHostDriver
    let config: LiveWindowConfig
    let usedHardwareSurface: Bool
    let controller: LiveWindowController
    let shellControls: ShellControlStore
    let appChannel: AppWorkChannel
    let renderChannel: RenderSignalChannel
    let redrawFlag: LiveRedrawFlag
    let a11yBridge: LiveAccessibilityBridge?
    let nativeSurfaceReconciler: NativeSurfaceReconciler
    let elapsedSeconds: @Sendable () -> Double
    let logger: Logger
  }

  /// Opens a live desktop window, runs the decoupled three-lane event loop without blocking
  /// `@MainActor`, and tears down services, swapchain surface, and window in strict reverse order.
  @UIActor
  public static func run<Root: View>(
    config: LiveWindowConfig = LiveWindowConfig(),
    knobs: InspectorKnobStore = InspectorKnobStore(),
    controller: LiveWindowController = LiveWindowController(),
    logger: Logger? = nil,
    windowFactory: WindowFactory? = nil,
    accessKitDriver: AccessKitLiveDriver? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil,
    onReady: ReadyCallback? = nil,
    makeRoot: @escaping @UIActor () -> Root
  ) async throws -> LiveWindowStats {
    try await Self.runWithHooks(
      config: config, knobs: knobs, controller: controller, logger: logger,
      windowFactory: windowFactory, accessKitDriver: accessKitDriver,
      onInspectorReady: onInspectorReady, onReady: onReady,
      onServiceGroupReady: nil, makeRoot: makeRoot
    )
  }

  /// Opens a live desktop window and runs the decoupled three-lane event loop synchronously on OS
  /// Thread 0 without entering `swift_task_asyncMainDrainQueue()` or `@MainActor`.
  ///
  /// All `LiveWindowHost` / SDL3 calls execute directly on the calling OS thread (Thread 0),
  /// streaming `[HostEvent]` batches asynchronously to `@AppActor` while `@RenderActor` paces
  /// frame presentation independently and Thread 0 reads shell controls in O(1).
  public static func runOnMainThread<Root: View>(
    config: LiveWindowConfig = LiveWindowConfig(),
    knobs: InspectorKnobStore = InspectorKnobStore(),
    controller: LiveWindowController = LiveWindowController(),
    logger: Logger? = nil,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    accessKitDriver: AccessKitLiveDriver? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil,
    onReady: ReadyCallback? = nil,
    makeRoot: @escaping @UIActor () -> Root
  ) throws -> LiveWindowStats {
    try Self.runOnMainThreadWithHooks(
      config: config, knobs: knobs, controller: controller, logger: logger,
      windowFactory: windowFactory, accessKitDriver: accessKitDriver,
      onInspectorReady: onInspectorReady, onReady: onReady,
      onServiceGroupReady: nil, makeRoot: makeRoot
    )
  }

  @UIActor
  internal static func runWithHooks<Root: View>(
    config: LiveWindowConfig = LiveWindowConfig(),
    knobs: InspectorKnobStore = InspectorKnobStore(),
    controller: LiveWindowController = LiveWindowController(),
    logger: Logger? = nil,
    windowFactory: WindowFactory? = nil,
    accessKitDriver: AccessKitLiveDriver? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil,
    onReady: ReadyCallback? = nil,
    onServiceGroupReady: (@Sendable (ServiceGroup) -> Void)? = nil,
    makeSceneController: (@UIActor @Sendable (SerenaAppHost<Root>) -> InspectorSceneController)? =
      nil,
    makeRoot: @escaping @UIActor () -> Root
  ) async throws -> LiveWindowStats {
    let resolvedLogger = Self.resolveWindowLogger(explicit: logger)
    let window = try await openWindowOnMainActor(config: config, windowFactory: windowFactory)
    let initialState = window.windowState
    let appChannel = AppWorkChannel()
    let renderChannel = RenderSignalChannel()
    let shellControls = ShellControlStore(
      initialWindowState: initialState, wakeHandle: window.wakeHandle)
    let nativeSurfaceReconciler = NativeSurfaceReconciler(wakeHandle: window.wakeHandle)
    controller.attachWakeHandle(window.wakeHandle) {
      appChannel.finish()
      renderChannel.finish()
    }
    let driver = await Self.startAppHostDriver(
      width: Self.sanitizeDimension(initialState.width, fallback: config.width),
      height: Self.sanitizeDimension(initialState.height, fallback: config.height),
      scale: initialState.scaleFactor, config: config, knobs: knobs, clipboard: window.clipboard,
      nativeSurfaceReconciler: nativeSurfaceReconciler, parentWindow: window.nativeWindowHandle,
      appChannel: appChannel, renderChannel: renderChannel,
      makeSceneController: makeSceneController, makeRoot: makeRoot)
    let usedSurface = await attachSurfaceOnMainActorIfSupported(
      window: window, driver: driver, presentMode: config.presentMode, logger: resolvedLogger)
    let context = Self.makeLoopContext(
      window: window, driver: driver, config: config, usedHardwareSurface: usedSurface,
      controller: controller, shellControls: shellControls, appChannel: appChannel,
      renderChannel: renderChannel, accessKitDriver: accessKitDriver,
      nativeSurfaceReconciler: nativeSurfaceReconciler, logger: resolvedLogger)
    let callbacks = SessionCallbacks(
      onInspectorReady: onInspectorReady, onReady: onReady, onServiceGroupReady: onServiceGroupReady
    )
    return try await driveAsyncLifecycle(context: context, callbacks: callbacks)
  }

  internal static func resolveWindowLogger(explicit: Logger?) -> Logger {
    var resolved = explicit ?? Logger.current
    resolved[metadataKey: "serena.component"] = "window"
    return resolved
  }

  @UIActor
  internal static func startAppHostDriver<Root: View>(
    width: Int, height: Int, scale: Float, config: LiveWindowConfig, knobs: InspectorKnobStore,
    clipboard: any ClipboardStore, nativeSurfaceReconciler: NativeSurfaceReconciler? = nil,
    parentWindow: NativeSurfaceHandle? = nil,
    appChannel: AppWorkChannel, renderChannel: RenderSignalChannel,
    makeSceneController: (@UIActor @Sendable (SerenaAppHost<Root>) -> InspectorSceneController)? =
      nil,
    makeRoot: @escaping @UIActor () -> Root
  ) async -> any LiveAppHostDriver {
    var resolvedTheme = config.theme
    var resolvedReducedMotion = config.reducedMotion
    if let applyEnvironment = config.applyEnvironment {
      var preview = EnvironmentValues(theme: config.theme, reducedMotion: config.reducedMotion)
      applyEnvironment(&preview)
      resolvedTheme = preview.theme
      resolvedReducedMotion = preview.reducedMotion
    }
    let appHost = await SerenaAppHost.start(
      root: makeRoot(), width: width, height: height, scale: scale,
      theme: resolvedTheme, reducedMotion: resolvedReducedMotion,
      preferNativeWebGPU: config.preferNativeWebGPU,
      traceLaunch: config.traceLaunch, traceHz: config.traceHz
    )
    appHost.attachNativeSurfaceReconciler(nativeSurfaceReconciler, parentWindow: parentWindow)
    if let applyEnvironment = config.applyEnvironment {
      appHost.applySceneEnvironment(applyEnvironment)
    }
    appHost.clipboard = clipboard
    appHost.setOnWakeNeeded { appChannel.signalDirty() }
    await Self.setLiveWakeHandler(on: appHost) { renderChannel.signalLiveValueChanged() }
    let adapter: AppHostInspectorAdapter<Root>? =
      config.hasInspector
      ? AppHostInspectorAdapter(
        host: appHost, knobs: knobs, sceneController: makeSceneController?(appHost))
      : nil
    return LiveAppHostDriverBox(host: appHost, adapter: adapter)
  }
}

extension LiveWindowSession {
  internal static func makeWindowConfig(from config: LiveWindowConfig) -> WindowConfig {
    WindowConfig(
      title: config.title, width: Float(config.width), height: Float(config.height),
      scaleFactor: config.scale, visible: config.visible
    )
  }

  internal static func makeLoopContext(
    window: any LiveWindowHost, driver: any LiveAppHostDriver, config: LiveWindowConfig,
    usedHardwareSurface: Bool, controller: LiveWindowController, shellControls: ShellControlStore,
    appChannel: AppWorkChannel, renderChannel: RenderSignalChannel,
    accessKitDriver: AccessKitLiveDriver?,
    nativeSurfaceReconciler: NativeSurfaceReconciler = NativeSurfaceReconciler(), logger: Logger
  ) -> LoopContext {
    let a11yWake = ChannelWakeHandle { appChannel.signalA11yActions() }
    let a11yBridge: LiveAccessibilityBridge? =
      config.enableAccessibility
      ? LiveAccessibilityBridge(
        driver: accessKitDriver ?? AccessKitLiveDriver(),
        ownsDriver: accessKitDriver == nil, wakeHandle: a11yWake
      )
      : nil
    let clock = ContinuousClock()
    let startInstant = clock.now
    return LoopContext(
      window: window, driver: driver, config: config, usedHardwareSurface: usedHardwareSurface,
      controller: controller, shellControls: shellControls, appChannel: appChannel,
      renderChannel: renderChannel, redrawFlag: LiveRedrawFlag(), a11yBridge: a11yBridge,
      nativeSurfaceReconciler: nativeSurfaceReconciler,
      elapsedSeconds: { Self.elapsedSeconds(since: startInstant, clock: clock) }, logger: logger
    )
  }

  @MainActor
  internal static func openWindowOnMainActor(
    config: LiveWindowConfig,
    windowFactory: WindowFactory?
  ) throws -> any LiveWindowHost {
    let windowConfig = Self.makeWindowConfig(from: config)
    if let windowFactory { return try windowFactory(windowConfig) }
    return try SDL3WindowHost(
      config: windowConfig, visible: config.visible, videoDriverOverride: config.videoDriverOverride
    )
  }

  private static func driveAsyncLifecycle(
    context: LoopContext,
    callbacks: SessionCallbacks
  ) async throws -> LiveWindowStats {
    var shellSync = ShellSyncState()
    var background: BackgroundRuntime?
    var callbackTask: Task<Void, Never>?
    let callbackErrorBox = LiveErrorBox()
    let workerErrorBox = LiveErrorBox()
    var primaryError: (any Error)?

    do {
      let initialEvents = await MainActor.run { context.window.pollEvents() }
      let closedDuringBootstrap = try await Self.bootstrapInitialFrame(
        initialEvents: initialEvents, context: context
      )
      shellSync = await Self.flushShellUpdatesOnMainActor(context: context, shellSync: shellSync)
      if !closedDuringBootstrap && !Self.shouldStopSession(context: context) {
        let runtime = try await Self.startBackgroundServices(
          context: context,
          mutationWakeHandle: ChannelWakeHandle { context.appChannel.signalExternalMutation() },
          hasExternalCallbacks: callbacks.hasExternalCallbacks,
          onServiceGroupReady: callbacks.onServiceGroupReady
        )
        background = runtime
        if !Self.shouldStopSession(context: context) {
          callbackTask = Self.launchReadyCallbackIfNeeded(
            controller: context.controller,
            inspectorSocketPath: context.config.inspectorSocketPath,
            background: runtime,
            onInspectorReady: callbacks.onInspectorReady,
            onReady: callbacks.onReady,
            errorBox: callbackErrorBox
          )
          shellSync = await withTaskCancellationHandler {
            await Self.runAsyncLanes(
              context: context, workerErrorBox: workerErrorBox, initialShellSync: shellSync
            )
          } onCancel: {
            context.controller.requestStop()
          }
        }
      }
    } catch {
      primaryError = error
    }

    let teardownError = await Self.teardownAsyncSession(
      context: context, background: background, callbackTask: callbackTask,
      callbackErrorBox: callbackErrorBox, workerErrorBox: workerErrorBox, shellSync: shellSync
    )
    if let error = primaryError ?? workerErrorBox.take() ?? callbackErrorBox.take() ?? teardownError
    {
      throw error
    }
    return context.shellControls.makeStats(
      usedHardwareSurface: context.usedHardwareSurface,
      videoDriver: context.window.videoDriverName
    )
  }

  private static func teardownAsyncSession(
    context: LoopContext,
    background: BackgroundRuntime?,
    callbackTask: Task<Void, Never>?,
    callbackErrorBox: LiveErrorBox,
    workerErrorBox: LiveErrorBox,
    shellSync: ShellSyncState
  ) async -> (any Error)? {
    context.appChannel.finish()
    context.renderChannel.finish()
    callbackErrorBox.markTeardownStarted()
    workerErrorBox.markTeardownStarted()
    callbackTask?.cancel()
    let teardownError = await Self.stopBackgroundAndTasks(
      background: background, callbackTask: callbackTask
    )
    var finalSync = shellSync
    if context.shellControls.framesPresented > 0 {
      finalSync = await Self.flushShellUpdatesOnMainActor(context: context, shellSync: finalSync)
    }
    context.a11yBridge?.teardown()
    await Self.detachHostBeforeWindowClose(driver: context.driver, controller: context.controller)
    let isTextInputActive = finalSync.isTextInputActive
    await MainActor.run {
      context.nativeSurfaceReconciler.destroyAll()
      Self.finishWindowClose(window: context.window, isTextInputActive: isTextInputActive)
    }
    return teardownError
  }

  /// Whether `LiveWindowSession.run(...)` may offload blocking `waitEvents` pumping to a
  /// dedicated non-`@MainActor` thread. Only headless/test drivers (`"mock"`, `"dummy"`,
  /// `"offscreen"`) are offloaded; all real desktop drivers remain on `@MainActor`.
  internal static func usesDedicatedShellPumpThread(
    forVideoDriver videoDriverName: String
  ) -> Bool {
    switch videoDriverName {
    case "mock", "dummy", "offscreen":
      return true
    default:
      return false
    }
  }

  @MainActor
  private static func flushShellUpdatesOnMainActor(
    context: LoopContext,
    shellSync: ShellSyncState
  ) -> ShellSyncState {
    var sync = shellSync
    var rev: UInt64 = .max
    _ = Self.applyPendingShellUpdates(
      context: context, shellSync: &sync, lastAppliedRevision: &rev
    )
    return sync
  }

  private static func runAsyncLanes(
    context: LoopContext,
    workerErrorBox: LiveErrorBox,
    initialShellSync: ShellSyncState
  ) async -> ShellSyncState {
    let workersTask = Task {
      await Self.runWorkerGroup(context: context, workerErrorBox: workerErrorBox)
    }
    let finalSync: ShellSyncState
    if Self.usesDedicatedShellPumpThread(forVideoDriver: context.window.videoDriverName) {
      let pumpThread = ShellPumpThread()
      defer { pumpThread.stop() }
      finalSync = await pumpThread.runPump(context: context, initialShellSync: initialShellSync)
    } else {
      finalSync = await Self.runMainActorAsyncPump(
        context: context, initialShellSync: initialShellSync
      )
    }
    context.appChannel.finish()
    context.renderChannel.finish()
    workersTask.cancel()
    await workersTask.value
    return finalSync
  }

  @MainActor
  private static func runMainActorAsyncPump(
    context: LoopContext,
    initialShellSync: ShellSyncState
  ) async -> ShellSyncState {
    var shellSync = initialShellSync
    var lastAppliedRevision: UInt64 = 0
    var lastForwardedWindowRedraw = false

    while !Task.isCancelled && !Self.shouldStopSession(context: context) {
      let snapshot = Self.applyPendingShellUpdates(
        context: context, shellSync: &shellSync, lastAppliedRevision: &lastAppliedRevision
      )
      if snapshot.isCloseRequested { break }
      Self.forwardPendingReconfigureIfNeeded(snapshot: snapshot, context: context)
      let events = context.window.pollEvents()
      Self.forwardPumpedEventsAndState(
        events: events, context: context, lastForwardedWindowRedraw: &lastForwardedWindowRedraw
      )
      if events.isEmpty {
        context.shellControls.incrementIdleWaits()
        try? await Task.sleep(for: .milliseconds(8))
      } else {
        await Task.yield()
      }
    }
    _ = Self.applyPendingShellUpdates(
      context: context, shellSync: &shellSync, lastAppliedRevision: &lastAppliedRevision
    )
    return shellSync
  }

  @MainActor
  private static func attachSurfaceOnMainActorIfSupported(
    window: any LiveWindowHost,
    driver: any LiveAppHostDriver,
    presentMode: SurfacePresentMode,
    logger: Logger
  ) async -> Bool {
    guard await driver.isUsingHardwareGPU(),
      let descriptor = Self.extractNativeSurfaceOrLog(window: window, logger: logger)
    else { return false }
    let resolvedParent =
      window.nativeWindowHandle
      ?? NativeSurfaceReconciler.resolveParentWindowHandle(from: descriptor)
    if let resolvedParent { await driver.setNativeSurfaceParentWindow(resolvedParent) }
    let ws = window.windowState
    do {
      try await driver.attachWindowSurface(
        descriptor, width: max(ws.pixelWidth, 1), height: max(ws.pixelHeight, 1),
        presentMode: presentMode
      )
      return true
    } catch {
      logger.warning("Swapchain attach failed; running offscreen", error: error)
      return false
    }
  }
}

// MARK: - Shared Bootstrap & Utilities

extension LiveWindowSession {
  internal static func bootstrapInitialFrame(
    initialEvents: [HostEvent],
    context: LoopContext
  ) async throws -> Bool {
    var closedDuringBootstrap = false
    if !initialEvents.isEmpty {
      context.shellControls.addEventsDispatched(initialEvents.count)
      let outcome = try await context.driver.dispatchBatch(
        initialEvents, elapsedSeconds: context.elapsedSeconds
      )
      if outcome.surfaceResized && context.usedHardwareSurface {
        let geom = context.shellControls.geometrySnapshot()
        if !geom.hasSurfacePaused {
          await Self.resizeSurfaceOnRenderActor(
            pipeline: context.driver.renderPipeline,
            width: geom.pixelWidth, height: geom.pixelHeight, logger: context.logger
          )
        }
      }
      closedDuringBootstrap = outcome.closeRequested
      if closedDuringBootstrap { context.shellControls.markCloseRequested() }
    }
    if !closedDuringBootstrap && !Self.shouldStopSession(context: context) {
      try await Self.presentBootstrapFrame(context: context)
    }
    return closedDuringBootstrap
  }

  private static func presentBootstrapFrame(context: LoopContext) async throws {
    let ws = context.window.windowState
    _ = context.shellControls.updateWindowGeometry(ws)
    var committedTree: SemanticTree?
    if !Self.isSurfacePaused(ws) {
      let timestamp = context.elapsedSeconds()
      committedTree = await context.driver.commitScene(
        at: timestamp, collectSemanticTree: context.a11yBridge != nil
      )
      _ = await context.driver.consumePendingPresent()
      let status = try await Self.renderAndPresentInitialFrame(
        driver: context.driver,
        at: timestamp
      )
      context.window.present(
        framebuffer: HostFramebuffer(
          width: 0, height: 0, bytes: [], scaleFactor: ws.scaleFactor, timestamp: timestamp
        )
      )
      let record = context.shellControls.recordPresentStatus(
        status, usedHardwareSurface: context.usedHardwareSurface,
        maxFrames: context.config.maxFrames
      )
      if record.shouldRetryReconfigure && context.usedHardwareSurface {
        let currentWS = context.window.windowState
        if !Self.isSurfacePaused(currentWS) {
          await Self.resizeSurfaceOnRenderActor(
            pipeline: context.driver.renderPipeline,
            width: currentWS.pixelWidth, height: currentWS.pixelHeight, logger: context.logger
          )
        }
      }
      if !Self.shouldStopSession(context: context), let bridge = context.a11yBridge {
        let actions = bridge.drainPendingActions()
        if !actions.isEmpty {
          let dispatched = await context.driver.dispatchAccessibilityActions(actions)
          context.shellControls.addA11yActionsDispatched(dispatched)
        }
      }
    }
    let controls = await context.driver.queryShellControls()
    context.shellControls.publishAppControls(
      textInputRect: controls.activeTextInputRect,
      cursorStyle: controls.activeCursorStyle,
      nativeSurfacePlacements: controls.nativeSurfacePlacements,
      closeRequested: false,
      semanticTree: committedTree
    )
  }

  internal static func extractNativeSurfaceOrLog(
    window: any LiveWindowHost,
    logger: Logger
  ) -> NativeSurfaceDescriptor? {
    do {
      return try window.extractNativeSurface()
    } catch let hostError as SDL3HostError {
      if case .unsupportedVideoDriver(let driverName) = hostError {
        logger.debug(
          "Video driver has no native WebGPU surface; running offscreen",
          metadata: ["video_driver": "\(driverName)"]
        )
        return nil
      }
      logger.warning("Native surface extraction failed; running offscreen", error: hostError)
      return nil
    } catch {
      logger.warning("Native surface extraction failed; running offscreen", error: error)
      return nil
    }
  }
}
