public import Logging
public import SerenaA11y
private import SerenaGPU
public import SerenaHost
public import SerenaInspector
public import SerenaUI
public import ServiceLifecycle

extension LiveWindowSession {
  /// Opens a live desktop window and runs the event loop synchronously on OS Thread 0 without
  /// entering `swift_task_asyncMainDrainQueue()` or `@MainActor`.
  ///
  /// All `LiveWindowHost` / SDL3 calls execute directly on the calling OS thread (Thread 0),
  /// while `@AppActor`, `@RenderActor`, and `ServiceGroup` hops execute on detached background
  /// tasks coordinated through `MainThreadAwaiter`.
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
      config: config,
      knobs: knobs,
      controller: controller,
      logger: logger,
      windowFactory: windowFactory,
      accessKitDriver: accessKitDriver,
      onInspectorReady: onInspectorReady,
      onReady: onReady,
      onServiceGroupReady: nil,
      makeRoot: makeRoot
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
    let initialState = window.windowState
    let safeLogicalW = Self.sanitizeDimension(initialState.width, fallback: config.width)
    let safeLogicalH = Self.sanitizeDimension(initialState.height, fallback: config.height)
    let wakeHandle = window.wakeHandle
    controller.attachWakeHandle(wakeHandle)
    let clipboard = window.clipboard
    let driver = MainThreadAwaiter.wait {
      await withLogger(resolvedLogger) { _ in
        await Self.startAppHostDriver(
          width: safeLogicalW,
          height: safeLogicalH,
          scale: initialState.scaleFactor,
          config: config,
          knobs: knobs,
          clipboard: clipboard,
          wakeHandle: wakeHandle,
          makeRoot: makeRoot
        )
      }
    }
    let usedSurface = Self.attachSurfaceOnMainThread(
      window: window,
      driver: driver,
      presentMode: config.presentMode,
      logger: resolvedLogger
    )
    let callbackErrorBox = LiveErrorBox()
    let context = Self.makeLoopContext(
      window: window,
      driver: driver,
      config: config,
      usedHardwareSurface: usedSurface,
      controller: controller,
      accessKitDriver: accessKitDriver,
      logger: resolvedLogger
    )
    return try Self.driveLifecycleOnMainThread(
      context: context,
      wakeHandle: wakeHandle,
      callbackErrorBox: callbackErrorBox,
      onInspectorReady: onInspectorReady,
      onReady: onReady,
      onServiceGroupReady: onServiceGroupReady
    )
  }
}

extension LiveWindowSession {
  private static func openWindowOnMainThread(
    config: LiveWindowConfig,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?
  ) throws -> any LiveWindowHost {
    let windowConfig = Self.makeWindowConfig(from: config)
    if let windowFactory {
      return try windowFactory(windowConfig)
    }
    return try SDL3WindowHost(
      config: windowConfig,
      visible: config.visible,
      videoDriverOverride: config.videoDriverOverride
    )
  }

  private static func attachSurfaceOnMainThread(
    window: any LiveWindowHost,
    driver: any LiveAppHostDriver,
    presentMode: SurfacePresentMode,
    logger: Logger
  ) -> Bool {
    guard MainThreadAwaiter.wait({ await driver.isUsingHardwareGPU() }) else {
      return false
    }
    guard let descriptor = Self.extractNativeSurfaceOrLog(window: window, logger: logger) else {
      return false
    }
    let ws = window.windowState
    let width = max(ws.pixelWidth, 1)
    let height = max(ws.pixelHeight, 1)
    do {
      try MainThreadAwaiter.waitThrowing {
        try await driver.attachWindowSurface(
          descriptor,
          width: width,
          height: height,
          presentMode: presentMode
        )
      }
      return true
    } catch {
      logger.warning("Swapchain attach failed; running offscreen", error: error)
      return false
    }
  }

  private static func driveLifecycleOnMainThread(
    context: LoopContext,
    wakeHandle: any WindowWakeHandle,
    callbackErrorBox: LiveErrorBox,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?,
    onReady: ReadyCallback?,
    onServiceGroupReady: (@Sendable (ServiceGroup) -> Void)?
  ) throws -> LiveWindowStats {
    var counters = LoopCounters()
    var shellSync = ShellSyncState()
    var background: BackgroundRuntime?
    var callbackTask: Task<Void, Never>?
    var primaryError: (any Error)?

    do {
      let closedDuringBootstrap = try Self.bootstrapInitialFrameOnMainThread(
        context: context, counters: &counters, shellSync: &shellSync
      )
      if !closedDuringBootstrap
        && !Self.shouldStopOnMainThread(context: context, framesPresented: counters.framesPresented)
      {
        let hasExternalCallbacks =
          onReady != nil || onInspectorReady != nil || onServiceGroupReady != nil
        let runtime = try MainThreadAwaiter.waitThrowing {
          try await Self.startBackgroundServices(
            context: context,
            wakeHandle: wakeHandle,
            hasExternalCallbacks: hasExternalCallbacks,
            onServiceGroupReady: onServiceGroupReady
          )
        }
        background = runtime
        if !Self.shouldStopOnMainThread(context: context, framesPresented: counters.framesPresented)
        {
          callbackTask = Self.launchReadyCallbackIfNeeded(
            controller: context.controller,
            inspectorSocketPath: context.config.inspectorSocketPath,
            background: runtime,
            onInspectorReady: onInspectorReady,
            onReady: onReady,
            errorBox: callbackErrorBox
          )
          try Self.runEventLoopOnMainThread(
            context: context, counters: &counters, shellSync: &shellSync
          )
        }
      }
    } catch {
      primaryError = error
    }

    let teardownError = Self.performOrderedTeardownOnMainThread(
      background: background,
      callbackTask: callbackTask,
      callbackErrorBox: callbackErrorBox,
      driver: context.driver,
      controller: context.controller,
      a11yBridge: context.a11yBridge,
      window: context.window,
      isTextInputActive: shellSync.isTextInputActive
    )
    if let error = primaryError ?? callbackErrorBox.take() ?? teardownError {
      throw error
    }
    return Self.makeStats(context: context, counters: counters)
  }
}

extension LiveWindowSession {
  private static func bootstrapInitialFrameOnMainThread(
    context: LoopContext,
    counters: inout LoopCounters,
    shellSync: inout ShellSyncState
  ) throws -> Bool {
    let initialEvents = context.window.pollEvents()
    var closedDuringBootstrap = false
    if !initialEvents.isEmpty {
      counters.eventsDispatched += initialEvents.count
      let driver = context.driver
      let elapsedSeconds = context.elapsedSeconds
      let outcome = try MainThreadAwaiter.waitThrowing {
        try await driver.dispatchBatch(initialEvents, elapsedSeconds: elapsedSeconds)
      }
      if outcome.surfaceResized && context.usedHardwareSurface {
        Self.resizeSurfaceIfValidOnMainThread(context: context)
      }
      closedDuringBootstrap = outcome.closeRequested
    }
    if !closedDuringBootstrap
      && !Self.shouldStopOnMainThread(context: context, framesPresented: counters.framesPresented)
    {
      let ws = context.window.windowState
      if ws.pixelWidth >= 1 && ws.pixelHeight >= 1 {
        try Self.presentOneFrameOnMainThread(
          context: context,
          timestamp: context.elapsedSeconds(),
          counters: &counters
        )
        if !Self.shouldStopOnMainThread(context: context, framesPresented: counters.framesPresented)
        {
          Self.drainAccessibilityActionsOnMainThread(context: context, counters: &counters)
        }
      }
      Self.syncShellControlsOnMainThread(
        window: context.window,
        driver: context.driver,
        state: &shellSync
      )
    }
    return closedDuringBootstrap
  }

  private static func runEventLoopOnMainThread(
    context: LoopContext,
    counters: inout LoopCounters,
    shellSync: inout ShellSyncState
  ) throws {
    let driver = context.driver
    while !Self.shouldStopOnMainThread(context: context, framesPresented: counters.framesPresented)
    {
      Self.drainAccessibilityActionsOnMainThread(context: context, counters: &counters)
      let readiness = MainThreadAwaiter.wait { await driver.queryReadiness() }
      if readiness.isCloseRequested { break }
      let preSurfacePaused = Self.isSurfacePaused(context.window.windowState)
      let preExternal = preSurfacePaused ? false : context.redrawFlag.consume()
      let preWindow = preSurfacePaused ? false : context.window.windowState.needsRedraw
      let preA11y = context.a11yBridge?.hasPendingActions ?? false
      let immediateDrain =
        readiness.needsCommit || readiness.needsPresent || preExternal || preWindow
      let needsPresent =
        !preSurfacePaused
        && (immediateDrain || readiness.hasActiveAnimations || counters.pendingReconfigureRetry)

      let events = Self.pumpEventsOnMainThread(
        context: context,
        needsPresent: needsPresent,
        immediateDrain: immediateDrain,
        hasPendingA11yActions: preA11y,
        counters: &counters
      )
      let batch = try Self.dispatchBatchOnMainThread(events, context: context, counters: &counters)
      if batch.closeRequested { break }

      if Self.shouldStopOnMainThread(context: context, framesPresented: counters.framesPresented) {
        break
      }
      Self.drainAccessibilityActionsOnMainThread(context: context, counters: &counters)
      if Self.isSurfacePaused(context.window.windowState) {
        Self.syncShellControlsOnMainThread(
          window: context.window, driver: driver, state: &shellSync
        )
        continue
      }

      let post = MainThreadAwaiter.wait { await driver.queryReadiness() }
      if post.isCloseRequested { break }
      let postExternal = context.redrawFlag.consume()
      let postWindow = context.window.windowState.needsRedraw
      if Self.shouldPresentFrame(
        preNeedsPresent: needsPresent,
        batch: batch,
        post: post,
        externalRedraw: postExternal,
        windowRedraw: postWindow,
        pendingReconfigureRetry: counters.pendingReconfigureRetry
      ) {
        try Self.presentOneFrameOnMainThread(
          context: context,
          timestamp: context.elapsedSeconds(),
          counters: &counters
        )
        if !Self.shouldStopOnMainThread(context: context, framesPresented: counters.framesPresented)
        {
          Self.drainAccessibilityActionsOnMainThread(context: context, counters: &counters)
        }
      }
      Self.syncShellControlsOnMainThread(window: context.window, driver: driver, state: &shellSync)
    }
  }

  private static func dispatchBatchOnMainThread(
    _ events: [HostEvent],
    context: LoopContext,
    counters: inout LoopCounters
  ) throws -> LiveBatchOutcome {
    guard !events.isEmpty else { return .empty }
    counters.eventsDispatched += events.count
    let driver = context.driver
    let elapsedSeconds = context.elapsedSeconds
    let batch = try MainThreadAwaiter.waitThrowing {
      try await driver.dispatchBatch(events, elapsedSeconds: elapsedSeconds)
    }
    if batch.surfaceResized {
      counters.reconfigureRetryCount = 0
      counters.pendingReconfigureRetry = false
      if context.usedHardwareSurface {
        Self.resizeSurfaceIfValidOnMainThread(context: context)
      }
    }
    return batch
  }

  private static func pumpEventsOnMainThread(
    context: LoopContext,
    needsPresent: Bool,
    immediateDrain: Bool,
    hasPendingA11yActions: Bool,
    counters: inout LoopCounters
  ) -> [HostEvent] {
    if needsPresent || hasPendingA11yActions {
      if immediateDrain || hasPendingA11yActions {
        return context.window.pollEvents()
      }
      if counters.pendingReconfigureRetry {
        let delay = Self.reconfigureRetryDelayMilliseconds(
          retryCount: counters.reconfigureRetryCount
        )
        return context.window.waitEvents(timeoutMilliseconds: delay)
      }
      let mode = context.config.presentMode
      let fifoPaced = context.usedHardwareSurface && (mode == .fifo || mode == .fifoRelaxed)
      if fifoPaced {
        return context.window.pollEvents()
      }
      return context.window.waitEvents(
        timeoutMilliseconds: Self.offscreenAnimationPaceMilliseconds
      )
    }
    if Self.shouldStopOnMainThread(context: context, framesPresented: counters.framesPresented) {
      return []
    }
    counters.idleWaits += 1
    return context.window.waitEvents(timeoutMilliseconds: Self.idleWaitSliceMilliseconds)
  }

  private static func presentOneFrameOnMainThread(
    context: LoopContext,
    timestamp: Double,
    counters: inout LoopCounters
  ) throws {
    let ws = context.window.windowState
    guard !Self.isSurfacePaused(ws) else { return }
    let marker = HostFramebuffer(
      width: 0,
      height: 0,
      bytes: [],
      scaleFactor: ws.scaleFactor,
      timestamp: timestamp
    )
    let driver = context.driver
    let collectA11y = context.a11yBridge != nil
    let outcome = try MainThreadAwaiter.waitThrowing {
      try await driver.presentFrame(at: timestamp, collectSemanticTree: collectA11y)
    }
    context.window.present(framebuffer: marker)
    Self.submitAccessibilityTreeIfNeeded(
      outcome.committedSemanticTree,
      context: context,
      counters: &counters
    )
    let needsResize = Self.recordPresentStatus(
      outcome.status,
      usedHardwareSurface: context.usedHardwareSurface,
      counters: &counters
    )
    if needsResize {
      Self.resizeSurfaceIfValidOnMainThread(context: context)
    }
  }

  private static func resizeSurfaceIfValidOnMainThread(context: LoopContext) {
    let ws = context.window.windowState
    guard !Self.isSurfacePaused(ws) else { return }
    let driver = context.driver
    let width = ws.pixelWidth
    let height = ws.pixelHeight
    do {
      try MainThreadAwaiter.waitThrowing {
        try await driver.resizeWindowSurface(width: width, height: height)
      }
    } catch {
      context.logger.warning(
        "Swapchain surface resize failed",
        error: error,
        metadata: ["pixel_width": "\(width)", "pixel_height": "\(height)"]
      )
    }
  }

  private static func syncShellControlsOnMainThread(
    window: any LiveWindowHost,
    driver: any LiveAppHostDriver,
    state: inout ShellSyncState
  ) {
    let controls = MainThreadAwaiter.wait { await driver.queryShellControls() }
    Self.applyShellControls(controls, to: window, state: &state)
  }

  private static func performOrderedTeardownOnMainThread(
    background: BackgroundRuntime?,
    callbackTask: Task<Void, Never>?,
    callbackErrorBox: LiveErrorBox,
    driver: any LiveAppHostDriver,
    controller: LiveWindowController,
    a11yBridge: LiveAccessibilityBridge?,
    window: any LiveWindowHost,
    isTextInputActive: Bool
  ) -> (any Error)? {
    callbackErrorBox.markTeardownStarted()
    callbackTask?.cancel()
    let teardownError = MainThreadAwaiter.wait {
      await Self.stopBackgroundAndTasks(
        background: background,
        callbackTask: callbackTask
      )
    }
    a11yBridge?.teardown()
    MainThreadAwaiter.wait {
      await Self.detachHostBeforeWindowClose(driver: driver, controller: controller)
    }
    Self.finishWindowClose(window: window, isTextInputActive: isTextInputActive)
    return teardownError
  }
}
