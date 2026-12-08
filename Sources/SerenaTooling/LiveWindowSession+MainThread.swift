public import Logging
public import SerenaA11y
private import SerenaGPU
public import SerenaHost
public import SerenaInspector
internal import SerenaRuntime
public import SerenaUI
public import ServiceLifecycle

extension LiveWindowSession {
  private struct MainThreadStartupResult: Sendable {
    let context: LoopContext
    let background: BackgroundRuntime?
    let callbackTask: Task<Void, Never>?
    let workersTask: Task<Void, Never>?
    let shouldRunLoop: Bool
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

  internal static func runOnMainThreadWithHooks<Root: View>(
    config: LiveWindowConfig = LiveWindowConfig(),
    knobs: InspectorKnobStore = InspectorKnobStore(),
    controller: LiveWindowController = LiveWindowController(),
    logger: Logger? = nil,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    accessKitDriver: AccessKitLiveDriver? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil,
    onReady: ReadyCallback? = nil,
    onServiceGroupReady: (@Sendable (ServiceGroup) -> Void)? = nil,
    makeRoot: @escaping @UIActor () -> Root
  ) throws -> LiveWindowStats {
    let resolvedLogger = Self.resolveWindowLogger(explicit: logger)
    let window = try Self.openWindowOnMainThread(config: config, windowFactory: windowFactory)
    let appChannel = AppWorkChannel()
    let renderChannel = RenderSignalChannel()
    let shellControls = ShellControlStore(
      initialWindowState: window.windowState, wakeHandle: window.wakeHandle
    )
    controller.attachWakeHandle(window.wakeHandle) {
      appChannel.finish()
      renderChannel.finish()
    }
    let (driver, isHardwareGPU) = Self.startDriverOnMainThread(
      window: window, config: config, knobs: knobs,
      appChannel: appChannel, renderChannel: renderChannel,
      logger: resolvedLogger, makeRoot: makeRoot
    )
    let surfaceDescriptor: NativeSurfaceDescriptor? =
      isHardwareGPU ? Self.extractNativeSurfaceOrLog(window: window, logger: resolvedLogger) : nil
    let callbacks = SessionCallbacks(
      onInspectorReady: onInspectorReady,
      onReady: onReady,
      onServiceGroupReady: onServiceGroupReady
    )
    let callbackErrorBox = LiveErrorBox()
    let workerErrorBox = LiveErrorBox()
    var shellSync = ShellSyncState()
    var lastAppliedRevision: UInt64 = 0
    var primaryError: (any Error)?
    var startup: MainThreadStartupResult?

    do {
      let launched = try Self.launchMainThreadSession(
        window: window, driver: driver, surfaceDescriptor: surfaceDescriptor,
        config: config, controller: controller, shellControls: shellControls,
        appChannel: appChannel, renderChannel: renderChannel,
        accessKitDriver: accessKitDriver, logger: resolvedLogger,
        callbacks: callbacks, callbackErrorBox: callbackErrorBox, workerErrorBox: workerErrorBox
      )
      startup = launched
      _ = Self.applyPendingShellUpdates(
        context: launched.context, shellSync: &shellSync, lastAppliedRevision: &lastAppliedRevision
      )
      if launched.shouldRunLoop {
        Self.runShellPumpLoop(context: launched.context, shellSync: &shellSync)
      }
    } catch {
      primaryError = error
    }

    let teardownError = Self.teardownOnMainThread(
      startup: startup, driver: driver, window: window, controller: controller,
      shellControls: shellControls, appChannel: appChannel, renderChannel: renderChannel,
      callbackErrorBox: callbackErrorBox, workerErrorBox: workerErrorBox,
      shellSync: &shellSync, lastAppliedRevision: &lastAppliedRevision
    )
    if let error = primaryError ?? workerErrorBox.take() ?? callbackErrorBox.take() ?? teardownError
    {
      throw error
    }
    return shellControls.makeStats(
      usedHardwareSurface: startup?.context.usedHardwareSurface ?? false,
      videoDriver: window.videoDriverName
    )
  }

  private static func openWindowOnMainThread(
    config: LiveWindowConfig,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?
  ) throws -> any LiveWindowHost {
    let windowConfig = Self.makeWindowConfig(from: config)
    if let windowFactory { return try windowFactory(windowConfig) }
    return try SDL3WindowHost(
      config: windowConfig, visible: config.visible, videoDriverOverride: config.videoDriverOverride
    )
  }

  private static func startDriverOnMainThread<Root: View>(
    window: any LiveWindowHost,
    config: LiveWindowConfig,
    knobs: InspectorKnobStore,
    appChannel: AppWorkChannel,
    renderChannel: RenderSignalChannel,
    logger: Logger,
    makeRoot: @escaping @UIActor () -> Root
  ) -> (any LiveAppHostDriver, Bool) {
    let ws = window.windowState
    let width = Self.sanitizeDimension(ws.width, fallback: config.width)
    let height = Self.sanitizeDimension(ws.height, fallback: config.height)
    let clipboard = window.clipboard
    return MainThreadAwaiter.wait {
      await withLogger(logger) { _ in
        let started = await Self.startAppHostDriver(
          width: width, height: height, scale: ws.scaleFactor, config: config, knobs: knobs,
          clipboard: clipboard, appChannel: appChannel, renderChannel: renderChannel,
          makeRoot: makeRoot
        )
        return (started, await started.isUsingHardwareGPU())
      }
    }
  }

  private static func launchMainThreadSession(
    window: any LiveWindowHost,
    driver: any LiveAppHostDriver,
    surfaceDescriptor: NativeSurfaceDescriptor?,
    config: LiveWindowConfig,
    controller: LiveWindowController,
    shellControls: ShellControlStore,
    appChannel: AppWorkChannel,
    renderChannel: RenderSignalChannel,
    accessKitDriver: AccessKitLiveDriver?,
    logger: Logger,
    callbacks: SessionCallbacks,
    callbackErrorBox: LiveErrorBox,
    workerErrorBox: LiveErrorBox
  ) throws -> MainThreadStartupResult {
    let ws = window.windowState
    let surfaceWidth = max(ws.pixelWidth, 1)
    let surfaceHeight = max(ws.pixelHeight, 1)
    let initialEvents = window.pollEvents()
    return try MainThreadAwaiter.waitThrowing {
      var usedSurface = false
      if let descriptor = surfaceDescriptor {
        do {
          try await driver.attachWindowSurface(
            descriptor, width: surfaceWidth, height: surfaceHeight, presentMode: config.presentMode
          )
          usedSurface = true
        } catch {
          logger.warning("Swapchain attach failed; running offscreen", error: error)
        }
      }
      let context = Self.makeLoopContext(
        window: window, driver: driver, config: config, usedHardwareSurface: usedSurface,
        controller: controller, shellControls: shellControls, appChannel: appChannel,
        renderChannel: renderChannel, accessKitDriver: accessKitDriver, logger: logger
      )
      do {
        return try await Self.startupMainThreadWorkers(
          initialEvents: initialEvents, context: context, callbacks: callbacks,
          callbackErrorBox: callbackErrorBox, workerErrorBox: workerErrorBox
        )
      } catch {
        context.a11yBridge?.teardown()
        throw error
      }
    }
  }

  private static func startupMainThreadWorkers(
    initialEvents: [HostEvent],
    context: LoopContext,
    callbacks: SessionCallbacks,
    callbackErrorBox: LiveErrorBox,
    workerErrorBox: LiveErrorBox
  ) async throws -> MainThreadStartupResult {
    let closedDuringBootstrap = try await Self.bootstrapInitialFrame(
      initialEvents: initialEvents, context: context
    )
    guard !closedDuringBootstrap && !Self.shouldStopSession(context: context) else {
      return MainThreadStartupResult(
        context: context, background: nil, callbackTask: nil, workersTask: nil, shouldRunLoop: false
      )
    }
    let runtime = try await Self.startBackgroundServices(
      context: context,
      mutationWakeHandle: ChannelWakeHandle { context.appChannel.signalExternalMutation() },
      hasExternalCallbacks: callbacks.hasExternalCallbacks,
      onServiceGroupReady: callbacks.onServiceGroupReady
    )
    guard !Self.shouldStopSession(context: context) else {
      return MainThreadStartupResult(
        context: context, background: runtime, callbackTask: nil,
        workersTask: nil, shouldRunLoop: false
      )
    }
    let callbackTask = Self.launchReadyCallbackIfNeeded(
      controller: context.controller,
      inspectorSocketPath: context.config.inspectorSocketPath,
      background: runtime,
      onInspectorReady: callbacks.onInspectorReady,
      onReady: callbacks.onReady,
      errorBox: callbackErrorBox
    )
    let workersTask = Task.detached(priority: .userInitiated) {
      await Self.runWorkerGroup(context: context, workerErrorBox: workerErrorBox)
    }
    return MainThreadStartupResult(
      context: context, background: runtime, callbackTask: callbackTask,
      workersTask: workersTask, shouldRunLoop: true
    )
  }

  private static func teardownOnMainThread(
    startup: MainThreadStartupResult?,
    driver: any LiveAppHostDriver,
    window: any LiveWindowHost,
    controller: LiveWindowController,
    shellControls: ShellControlStore,
    appChannel: AppWorkChannel,
    renderChannel: RenderSignalChannel,
    callbackErrorBox: LiveErrorBox,
    workerErrorBox: LiveErrorBox,
    shellSync: inout ShellSyncState,
    lastAppliedRevision: inout UInt64
  ) -> (any Error)? {
    appChannel.finish()
    renderChannel.finish()
    callbackErrorBox.markTeardownStarted()
    workerErrorBox.markTeardownStarted()
    startup?.callbackTask?.cancel()
    startup?.workersTask?.cancel()

    let teardownError: (any Error)? = MainThreadAwaiter.wait {
      if let workersTask = startup?.workersTask { await workersTask.value }
      return await Self.stopBackgroundAndTasks(
        background: startup?.background, callbackTask: startup?.callbackTask
      )
    }
    if let context = startup?.context, shellControls.framesPresented > 0 {
      _ = Self.applyPendingShellUpdates(
        context: context, shellSync: &shellSync, lastAppliedRevision: &lastAppliedRevision
      )
    }
    startup?.context.a11yBridge?.teardown()
    MainThreadAwaiter.wait {
      await Self.detachHostBeforeWindowClose(driver: driver, controller: controller)
    }
    Self.finishWindowClose(window: window, isTextInputActive: shellSync.isTextInputActive)
    return teardownError
  }
}

// MARK: - Decoupled @AppActor & @RenderActor Worker Tasks

extension LiveWindowSession {
  internal static func runWorkerGroup(
    context: LoopContext,
    workerErrorBox: LiveErrorBox
  ) async {
    do {
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try await Self.runAppActorWorker(context: context) }
        group.addTask { try await Self.runRenderActorWorker(context: context) }
        try await group.waitForAll()
      }
    } catch is CancellationError {
      // Expected on clean session shutdown.
    } catch {
      workerErrorBox.storeCallbackError(error)
      context.controller.requestStop()
    }
  }

  @AppActor
  internal static func runAppActorWorker(context: LoopContext) async throws {
    let initialReadiness = await context.driver.queryAppReadiness()
    let hasInitialWork =
      context.appChannel.hasPendingWork || initialReadiness.needsCommit
      || initialReadiness.needsPresent || (context.a11yBridge?.hasPendingActions ?? false)
    if hasInitialWork {
      let initial = context.appChannel.drainPending() ?? AppWorkBatch(dirtyObserved: true)
      if try await Self.processAppBatch(initial, context: context) { return }
    }

    for await _ in context.appChannel.signals {
      if Task.isCancelled || Self.shouldStopSession(context: context) { return }
      while let batch = context.appChannel.drainPending() {
        if try await Self.processAppBatch(batch, context: context) { return }
      }
    }
  }

  @AppActor
  private static func processAppBatch(
    _ batch: AppWorkBatch,
    context: LoopContext
  ) async throws -> Bool {
    if Task.isCancelled || Self.shouldStopSession(context: context) { return true }
    var shouldPresent = false
    var surfaceResized = false

    if !batch.events.isEmpty {
      context.shellControls.addEventsDispatched(batch.events.count)
      let outcome = try await context.driver.dispatchBatch(
        batch.events, elapsedSeconds: context.elapsedSeconds
      )
      if outcome.closeRequested {
        context.shellControls.markCloseRequested()
        context.controller.requestStop()
        return true
      }
      surfaceResized = outcome.surfaceResized
      shouldPresent = shouldPresent || outcome.needsPresent
    }

    if let bridge = context.a11yBridge {
      let actions = bridge.drainPendingActions()
      if !actions.isEmpty {
        let dispatched = await context.driver.dispatchAccessibilityActions(actions)
        context.shellControls.addA11yActionsDispatched(dispatched)
      }
    }

    if batch.virtualScrollSyncNeeded && context.usedHardwareSurface {
      let geom = context.shellControls.geometrySnapshot()
      if !geom.hasSurfacePaused {
        await context.driver.syncVirtualScrollIfNeeded()
      }
    }

    return await Self.commitAndPublishAppState(
      shouldPresent: shouldPresent, surfaceResized: surfaceResized, context: context
    )
  }

  @AppActor
  private static func commitAndPublishAppState(
    shouldPresent initialPresent: Bool,
    surfaceResized: Bool,
    context: LoopContext
  ) async -> Bool {
    let readiness = await context.driver.queryAppReadiness()
    if readiness.isCloseRequested {
      context.shellControls.markCloseRequested()
      context.controller.requestStop()
      return true
    }

    var shouldPresent = initialPresent
    let geom = context.shellControls.geometrySnapshot()
    let surfaceReady = !geom.hasSurfacePaused && !Self.isSurfacePaused(context.window.windowState)
    var committedTree: SemanticTree?
    if surfaceReady {
      let collectA11y = context.a11yBridge != nil
      if readiness.needsCommit {
        committedTree = await context.driver.commitScene(
          at: context.elapsedSeconds(), collectSemanticTree: collectA11y
        )
        shouldPresent = true
      } else if readiness.hasUnobservedCommit {
        committedTree = await context.driver.consumeUnobservedSemanticTree(
          collectSemanticTree: collectA11y
        )
        shouldPresent = true
      }
      if await context.driver.consumePendingPresent() { shouldPresent = true }
      if context.redrawFlag.consume() { shouldPresent = true }
    }

    let controls = await context.driver.queryShellControls()
    context.shellControls.publishAppControls(
      textInputRect: controls.activeTextInputRect,
      cursorStyle: controls.activeCursorStyle,
      closeRequested: readiness.isCloseRequested,
      semanticTree: committedTree
    )

    if surfaceReady {
      if surfaceResized {
        context.shellControls.resetReconfigureRetries()
        context.renderChannel.requestResizeAndPresent(
          width: geom.pixelWidth, height: geom.pixelHeight, clearReconfigureRetry: true
        )
      } else if shouldPresent {
        context.renderChannel.requestPresent()
      }
    }
    return false
  }

  @RenderActor
  internal static func runRenderActorWorker(context: LoopContext) async throws {
    let pipeline = context.driver.renderPipeline
    if pipeline.hasActiveAnimations || context.renderChannel.hasPendingWork {
      try await Self.drainRenderPresentationBurst(
        initialTrigger: context.renderChannel.drainPending(),
        pipeline: pipeline, context: context
      )
    }

    for await _ in context.renderChannel.signals {
      if Task.isCancelled || Self.shouldStopSession(context: context) { return }
      guard let trigger = context.renderChannel.drainPending() else { continue }
      try await Self.drainRenderPresentationBurst(
        initialTrigger: trigger, pipeline: pipeline, context: context
      )
    }
  }

  @RenderActor
  private static func drainRenderPresentationBurst(
    initialTrigger: RenderTrigger?,
    pipeline: RenderPipeline,
    context: LoopContext
  ) async throws {
    let clock = ContinuousClock()
    let targetInterval = Duration.milliseconds(Int(Self.offscreenAnimationPaceMilliseconds))
    var pendingTrigger = initialTrigger
    while !Task.isCancelled && !Self.shouldStopSession(context: context) {
      let frameStart = clock.now
      if let trigger = pendingTrigger ?? context.renderChannel.drainPending() {
        pendingTrigger = nil
        if trigger.clearReconfigureRetry { context.shellControls.resetReconfigureRetries() }
        if let size = trigger.pendingResize, context.usedHardwareSurface,
          size.width >= 1 && size.height >= 1
        {
          Self.resizeSurfaceOnRenderActor(
            pipeline: pipeline, width: size.width, height: size.height, logger: context.logger
          )
        }
      }

      let ws = context.window.windowState
      if !ws.isOpen || Self.isSurfacePaused(ws) { return }

      let outcome = try Self.presentSingleRenderFrame(
        pipeline: pipeline, ws: ws, context: context
      )
      if outcome.hitMaxFrames {
        context.controller.requestStop()
        return
      }
      if context.usedHardwareSurface
        && pipeline.hasPendingVirtualScrollSync(
          thresholds: context.driver.virtualScrollThresholdSnapshot()
        )
      {
        context.appChannel.signalVirtualScrollSync()
      }
      if outcome.shouldRetryReconfigure {
        let delay = Self.reconfigureRetryDelayMilliseconds(retryCount: outcome.retryCount)
        try? await Task.sleep(for: .milliseconds(Int(delay)))
        continue
      }
      if context.renderChannel.hasPendingWork { continue }
      if !pipeline.hasActiveAnimations { return }
      let mode = context.config.presentMode
      if context.usedHardwareSurface && (mode == .fifo || mode == .fifoRelaxed) {
        await Task.yield()
      } else {
        let elapsed = frameStart.duration(to: clock.now)
        if elapsed < targetInterval {
          try? await Task.sleep(for: targetInterval - elapsed)
        } else {
          await Task.yield()
        }
      }
    }
  }

  @RenderActor
  private static func presentSingleRenderFrame(
    pipeline: RenderPipeline,
    ws: WindowState,
    context: LoopContext
  ) throws -> PresentRecordOutcome {
    let timestamp = context.elapsedSeconds()
    let (stats, status) = try pipeline.renderAndPresentFrame(at: timestamp, recordTrace: false)
    context.driver.recordFrameStats(stats)
    context.window.present(
      framebuffer: HostFramebuffer(
        width: 0, height: 0, bytes: [], scaleFactor: ws.scaleFactor, timestamp: timestamp
      )
    )
    return context.shellControls.recordPresentStatus(
      status, usedHardwareSurface: context.usedHardwareSurface, maxFrames: context.config.maxFrames
    )
  }

  @RenderActor
  internal static func resizeSurfaceOnRenderActor(
    pipeline: RenderPipeline,
    width: Int,
    height: Int,
    logger: Logger
  ) {
    guard width >= 1 && height >= 1 else { return }
    do {
      try pipeline.resizeSurface(width: width, height: height)
    } catch {
      logger.warning(
        "Swapchain surface resize failed",
        error: error,
        metadata: ["pixel_width": "\(width)", "pixel_height": "\(height)"]
      )
    }
  }
}
