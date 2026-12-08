private import Logging
internal import SerenaGPU
internal import SerenaHost
internal import SerenaInspector
internal import ServiceLifecycle

extension LiveWindowSession {
  internal static let idleWaitSliceMilliseconds: Int32 = 50
  internal static let offscreenAnimationPaceMilliseconds: Int32 = 8
  private static let reconfigureRetryBaseMilliseconds: Int32 = 16
  private static let maxReconfigureRetryMilliseconds: Int32 = 64
  internal static let maxConsecutiveReconfigureRetries = 8

  @MainActor
  internal static func runEventLoop(
    context: LoopContext,
    counters: inout LoopCounters,
    shellSync: inout ShellSyncState
  ) async throws {
    while !shouldStop(context: context, framesPresented: counters.framesPresented) {
      await Self.drainAccessibilityActions(context: context, counters: &counters)
      let readiness = await context.driver.queryReadiness()
      if readiness.isCloseRequested { break }
      let preSurfacePaused = isSurfacePaused(context.window.windowState)
      let preExternal = preSurfacePaused ? false : context.redrawFlag.consume()
      let preWindow = preSurfacePaused ? false : context.window.windowState.needsRedraw
      let preA11y = context.a11yBridge?.hasPendingActions ?? false
      let immediateDrain =
        readiness.needsCommit || readiness.needsPresent || preExternal || preWindow
      let needsPresent =
        !preSurfacePaused
        && (immediateDrain || readiness.hasActiveAnimations || counters.pendingReconfigureRetry)

      let events = await pumpEvents(
        context: context,
        needsPresent: needsPresent,
        immediateDrain: immediateDrain,
        hasPendingA11yActions: preA11y,
        counters: &counters
      )
      var batch = LiveBatchOutcome.empty
      if !events.isEmpty {
        counters.eventsDispatched += events.count
        batch = try await context.driver.dispatchBatch(
          events,
          elapsedSeconds: context.elapsedSeconds
        )
        if batch.closeRequested { break }
        if batch.surfaceResized {
          counters.reconfigureRetryCount = 0
          counters.pendingReconfigureRetry = false
          if context.usedHardwareSurface {
            await resizeSurfaceIfValid(context: context)
          }
        }
      }

      if shouldStop(context: context, framesPresented: counters.framesPresented) { break }
      await Self.drainAccessibilityActions(context: context, counters: &counters)
      if isSurfacePaused(context.window.windowState) {
        await syncShellControls(window: context.window, driver: context.driver, state: &shellSync)
        continue
      }

      let post = await context.driver.queryReadiness()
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
        try await presentOneFrame(
          context: context,
          timestamp: context.elapsedSeconds(),
          counters: &counters
        )
        if !shouldStop(context: context, framesPresented: counters.framesPresented) {
          await Self.drainAccessibilityActions(context: context, counters: &counters)
        }
      }
      await syncShellControls(window: context.window, driver: context.driver, state: &shellSync)
    }
  }

  @MainActor
  internal static func pumpEvents(
    context: LoopContext,
    needsPresent: Bool,
    immediateDrain: Bool,
    hasPendingA11yActions: Bool,
    counters: inout LoopCounters
  ) async -> [HostEvent] {
    if needsPresent || hasPendingA11yActions {
      if immediateDrain || hasPendingA11yActions {
        return context.window.pollEvents()
      }
      if counters.pendingReconfigureRetry {
        let delay = Self.reconfigureRetryDelayMilliseconds(
          retryCount: counters.reconfigureRetryCount)
        let events = context.window.waitEvents(timeoutMilliseconds: delay)
        if events.isEmpty { await Task.yield() }
        return events
      }
      let mode = context.config.presentMode
      let fifoPaced = context.usedHardwareSurface && (mode == .fifo || mode == .fifoRelaxed)
      if fifoPaced {
        return context.window.pollEvents()
      }
      let events = context.window.waitEvents(
        timeoutMilliseconds: Self.offscreenAnimationPaceMilliseconds
      )
      if events.isEmpty { await Task.yield() }
      return events
    }
    if shouldStop(context: context, framesPresented: counters.framesPresented) {
      return []
    }
    counters.idleWaits += 1
    let events = context.window.waitEvents(timeoutMilliseconds: Self.idleWaitSliceMilliseconds)
    if events.isEmpty {
      await Task.yield()
    }
    return events
  }

  @MainActor
  internal static func presentOneFrame(
    context: LoopContext,
    timestamp: Double,
    counters: inout LoopCounters
  ) async throws {
    let ws = context.window.windowState
    guard !isSurfacePaused(ws) else { return }
    let marker = HostFramebuffer(
      width: 0,
      height: 0,
      bytes: [],
      scaleFactor: ws.scaleFactor,
      timestamp: timestamp
    )
    let outcome = try await context.driver.presentFrame(
      at: timestamp,
      collectSemanticTree: context.a11yBridge != nil
    )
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
      await resizeSurfaceIfValid(context: context)
    }
  }

  @MainActor
  internal static func resizeSurfaceIfValid(context: LoopContext) async {
    let ws = context.window.windowState
    guard !isSurfacePaused(ws) else { return }
    do {
      try await context.driver.resizeWindowSurface(width: ws.pixelWidth, height: ws.pixelHeight)
    } catch {
      context.logger.warning(
        "Swapchain surface resize failed",
        error: error,
        metadata: ["pixel_width": "\(ws.pixelWidth)", "pixel_height": "\(ws.pixelHeight)"]
      )
    }
  }

  @MainActor
  internal static func syncShellControls(
    window: any LiveWindowHost,
    driver: any LiveAppHostDriver,
    state: inout ShellSyncState
  ) async {
    let controls = await driver.queryShellControls()
    Self.applyShellControls(controls, to: window, state: &state)
  }

  @MainActor
  internal static func shouldStop(
    context: LoopContext,
    framesPresented: Int
  ) -> Bool {
    if Task.isCancelled {
      return true
    }
    return Self.shouldStopOnMainThread(context: context, framesPresented: framesPresented)
  }

  @MainActor
  internal static func performOrderedTeardown(
    background: BackgroundRuntime?,
    callbackTask: Task<Void, Never>?,
    callbackErrorBox: LiveErrorBox,
    driver: any LiveAppHostDriver,
    controller: LiveWindowController,
    a11yBridge: LiveAccessibilityBridge?,
    window: any LiveWindowHost,
    isTextInputActive: Bool
  ) async -> (any Error)? {
    // Fence callback error recording BEFORE cancelling callback or stopping server/UDS.
    callbackErrorBox.markTeardownStarted()
    callbackTask?.cancel()
    let teardownError = await Self.stopBackgroundAndTasks(
      background: background,
      callbackTask: callbackTask
    )
    // Tear down accessibility callbacks, adapter, and driver strictly BEFORE detaching
    // the GPU swapchain surface and closing the native OS window.
    a11yBridge?.teardown()
    await Self.detachHostBeforeWindowClose(driver: driver, controller: controller)
    Self.finishWindowClose(window: window, isTextInputActive: isTextInputActive)
    return teardownError
  }
}

extension LiveWindowSession {
  internal static func reconfigureRetryDelayMilliseconds(retryCount: Int) -> Int32 {
    let step = Int32(max(retryCount, 1))
    return min(Self.reconfigureRetryBaseMilliseconds * step, Self.maxReconfigureRetryMilliseconds)
  }

  /// Updates loop counters for a presented frame status; returns `true` when the caller should
  /// resize the hardware swapchain surface.
  internal static func recordPresentStatus(
    _ status: SurfaceFrameStatus,
    usedHardwareSurface: Bool,
    counters: inout LoopCounters
  ) -> Bool {
    switch status {
    case .presented, .suboptimalPresented:
      counters.framesPresented += 1
      counters.reconfigureRetryCount = 0
      counters.pendingReconfigureRetry = false
      return false
    case .skippedOccluded:
      counters.reconfigureRetryCount = 0
      counters.pendingReconfigureRetry = false
      return false
    case .needsReconfigure:
      if usedHardwareSurface {
        if counters.reconfigureRetryCount < Self.maxConsecutiveReconfigureRetries {
          counters.reconfigureRetryCount += 1
          counters.pendingReconfigureRetry = true
        } else {
          counters.pendingReconfigureRetry = false
        }
        return true
      }
      counters.pendingReconfigureRetry = false
      return false
    }
  }

  internal static func applyShellControls(
    _ controls: LiveShellControls,
    to window: any LiveWindowHost,
    state: inout ShellSyncState
  ) {
    if let rect = controls.activeTextInputRect {
      if state.lastTextInputRect != rect {
        window.setTextInputArea(rect: rect, cursorOffset: 0)
        state.lastTextInputRect = rect
      }
      if !state.isTextInputActive {
        window.startTextInput()
        state.isTextInputActive = true
      }
    } else if state.isTextInputActive {
      window.stopTextInput()
      state.isTextInputActive = false
      state.lastTextInputRect = nil
    }
    if controls.activeCursorStyle != state.lastCursorStyle {
      window.setCursor(controls.activeCursorStyle)
      state.lastCursorStyle = controls.activeCursorStyle
    }
  }

  internal static func shouldStopOnMainThread(
    context: LoopContext,
    framesPresented: Int
  ) -> Bool {
    if context.controller.isStopRequested || !context.window.windowState.isOpen {
      return true
    }
    if let maxFrames = context.config.maxFrames, framesPresented >= maxFrames {
      return true
    }
    return false
  }

  internal static func stopBackgroundAndTasks(
    background: BackgroundRuntime?,
    callbackTask: Task<Void, Never>?
  ) async -> (any Error)? {
    var teardownError: (any Error)?
    if let background {
      await background.serviceGroup.triggerGracefulShutdown()
      do {
        try await background.groupTask.value
      } catch is CancellationError {
        // Expected on cancellation.
      } catch {
        teardownError = error
      }
    }
    if let callbackTask {
      await callbackTask.value
    }
    return teardownError
  }

  internal static func detachHostBeforeWindowClose(
    driver: any LiveAppHostDriver,
    controller: LiveWindowController
  ) async {
    await driver.clearWake()
    controller.detachWakeHandle()
    await driver.detachWindowSurface()
  }

  internal static func finishWindowClose(
    window: any LiveWindowHost,
    isTextInputActive: Bool
  ) {
    if isTextInputActive {
      window.stopTextInput()
    }
    window.close()
  }

  internal static func makeStats(
    context: LoopContext,
    counters: LoopCounters
  ) -> LiveWindowStats {
    LiveWindowStats(
      framesPresented: counters.framesPresented,
      idleWaits: counters.idleWaits,
      eventsDispatched: counters.eventsDispatched,
      usedHardwareSurface: context.usedHardwareSurface,
      videoDriver: context.window.videoDriverName,
      a11yUpdatesSubmitted: counters.a11yUpdatesSubmitted,
      a11yActionsDispatched: counters.a11yActionsDispatched
    )
  }

  internal static func isSurfacePaused(_ ws: WindowState) -> Bool {
    ws.pixelWidth < 1 || ws.pixelHeight < 1
  }

  internal static func shouldPresentFrame(
    preNeedsPresent: Bool,
    batch: LiveBatchOutcome,
    post: LiveLoopReadiness,
    externalRedraw: Bool,
    windowRedraw: Bool,
    pendingReconfigureRetry: Bool
  ) -> Bool {
    preNeedsPresent || batch.surfaceResized || batch.needsPresent || post.needsCommit
      || post.needsPresent || post.hasActiveAnimations || externalRedraw || windowRedraw
      || pendingReconfigureRetry
  }

  internal static func startBackgroundServices(
    context: LoopContext,
    wakeHandle: any WindowWakeHandle,
    hasExternalCallbacks: Bool,
    onServiceGroupReady: (@Sendable (ServiceGroup) -> Void)? = nil
  ) async throws -> BackgroundRuntime {
    var services: [any Service] = []
    var inspectorServer: InspectorServer?

    if let socketPath = context.config.inspectorSocketPath,
      let baseTarget = context.driver.inspectorTarget
    {
      let driver = context.driver
      let elapsedSeconds = context.elapsedSeconds
      let wrappedTarget = WakeForwardingInspectorTarget(
        wrapped: baseTarget,
        wakeHandle: wakeHandle,
        redrawFlag: context.redrawFlag,
        prepareCapturePNG: {
          try await driver.renderOffscreenSnapshotIfSurfaceAttached(at: elapsedSeconds())
        },
        hasUnobservedCommit: {
          await driver.hasUnobservedCommit()
        }
      )
      let server = InspectorServer(
        transport: .unixDomainSocket(path: socketPath),
        target: wrappedTarget,
        logger: context.logger
      )
      inspectorServer = server
      services.append(server)
    }

    if let hotTokensPath = context.config.hotTokensPath {
      let loader = TokenPatchLoader(path: hotTokensPath)
      let baseTheme = context.config.baseTheme ?? context.config.theme
      let driver = context.driver
      let redrawFlag = context.redrawFlag
      let watcher = HotTokenWatcherService(tokenPath: hotTokensPath, logger: context.logger) {
        if try await driver.applyHotTokens(loader: loader, baseTheme: baseTheme) {
          redrawFlag.markNeeded()
          wakeHandle.wake()
        }
      }
      services.append(watcher)
    }

    services.append(LiveShutdownBridgeService(controller: context.controller))

    let shutdownSignals = hasExternalCallbacks ? [] : LifecycleSignals.gracefulShutdown
    let serviceGroup = withLogger(context.logger) { _ in
      ServiceGroup(
        services: services,
        gracefulShutdownSignals: shutdownSignals
      )
    }
    let groupTask = spawnServiceGroupTask(serviceGroup, logger: context.logger)
    if let inspectorServer {
      do {
        _ = try await inspectorServer.waitUntilListening()
      } catch {
        await serviceGroup.triggerGracefulShutdown()
        _ = try? await groupTask.value
        throw error
      }
    }
    onServiceGroupReady?(serviceGroup)
    return BackgroundRuntime(
      serviceGroup: serviceGroup, inspectorServer: inspectorServer, groupTask: groupTask
    )
  }

  private nonisolated static func spawnServiceGroupTask(
    _ serviceGroup: ServiceGroup,
    logger: Logger
  ) -> Task<Void, any Error> {
    Task.detached(priority: .userInitiated) {
      try await withLogger(logger) { _ in
        try await serviceGroup.run()
      }
    }
  }

  internal nonisolated static func launchReadyCallbackIfNeeded(
    controller: LiveWindowController,
    inspectorSocketPath: String?,
    background: BackgroundRuntime?,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?,
    onReady: ReadyCallback?,
    errorBox: LiveErrorBox
  ) -> Task<Void, Never>? {
    if let onInspectorReady, let server = background?.inspectorServer,
      let group = background?.serviceGroup
    {
      return Task.detached(priority: .userInitiated) {
        do {
          try await onInspectorReady(server, group)
        } catch {
          errorBox.storeCallbackError(error)
        }
        controller.requestStop()
      }
    }
    if let onReady {
      return Task.detached(priority: .userInitiated) {
        do {
          try await onReady(controller, inspectorSocketPath)
        } catch {
          errorBox.storeCallbackError(error)
          controller.requestStop()
        }
      }
    }
    return nil
  }
}
