internal import SerenaA11y
internal import SerenaHost
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaUI

// MARK: - Decoupled @AppActor & @RenderActor Per-Window Workers

extension DesktopWindowLoop {
  internal static let offscreenAnimationPaceMilliseconds: Int32 = 8
  private static let reconfigureRetryBaseMilliseconds: Int32 = 16
  private static let maxReconfigureRetryMilliseconds: Int32 = 64

  internal static func reconfigureRetryDelayMilliseconds(retryCount: Int) -> Int32 {
    let step = Int32(max(retryCount, 1))
    return min(reconfigureRetryBaseMilliseconds * step, maxReconfigureRetryMilliseconds)
  }

  internal static func shouldStopWindow(_ context: DesktopWindowContext) -> Bool {
    if context.controller.isStopRequested || context.shellControls.isCloseRequested {
      return true
    }
    if context.controller.isCloseRequested(for: context.windowID) {
      return true
    }
    if let maxFrames = context.options.maxFrames,
      context.statsStore.framesPresented >= maxFrames
    {
      return true
    }
    if let maxDuration = context.options.maxDurationSeconds,
      context.elapsedSeconds() >= maxDuration
    {
      return true
    }
    return !context.host.windowState.isOpen
  }

  internal static func runWindowWorkerGroup(
    context: DesktopWindowContext,
    workerErrorBox: DesktopErrorBox
  ) async {
    do {
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try await Self.runAppActorWorker(context: context) }
        group.addTask { try await Self.runRenderActorWorker(context: context) }
        try await group.waitForAll()
      }
    } catch is CancellationError {
      // Expected on clean window or session shutdown.
    } catch {
      workerErrorBox.storeError(error)
      context.controller.requestStop()
    }
  }

  @AppActor
  private static func runAppActorWorker(context: DesktopWindowContext) async throws {
    let initialReadiness = context.appState.queryReadiness()
    let hasInitialWork =
      context.appChannel.hasPendingWork || initialReadiness.needsCommit
      || initialReadiness.needsPresent || (context.a11yBridge?.hasPendingActions ?? false)
    if hasInitialWork {
      let initial = context.appChannel.drainPending() ?? DesktopAppWorkBatch(dirtyObserved: true)
      if try await Self.processAppBatch(initial, context: context) { return }
    }

    for await _ in context.appChannel.signals {
      if Task.isCancelled || Self.shouldStopWindow(context) { return }
      while let batch = context.appChannel.drainPending() {
        if try await Self.processAppBatch(batch, context: context) { return }
      }
    }
  }

  @AppActor
  private static func processAppBatch(
    _ batch: DesktopAppWorkBatch,
    context: DesktopWindowContext
  ) async throws -> Bool {
    if Task.isCancelled || Self.shouldStopWindow(context) { return true }
    var shouldPresent = false
    var surfaceResized = false
    var scenePhaseChanged = false

    if !batch.events.isEmpty {
      context.statsStore.addEventsDispatched(batch.events.count)
      let outcome = try await context.appState.dispatchBatch(
        batch.events, elapsedSeconds: context.elapsedSeconds
      )
      if outcome.closeRequested {
        context.renderChannel.finish()
        context.shellControls.markCloseRequested()
        return true
      }
      if outcome.bringToFrontRequested {
        context.shellControls.requestBringToFront()
      }
      surfaceResized = outcome.surfaceResized
      shouldPresent = shouldPresent || outcome.needsPresent
      scenePhaseChanged = outcome.scenePhaseChanged
    }

    if let bridge = context.a11yBridge {
      let actions = bridge.drainPendingActions()
      if !actions.isEmpty {
        let dispatched = await context.appState.dispatchAccessibilityActions(actions)
        context.statsStore.addA11yActionsDispatched(dispatched)
      }
    }

    if batch.virtualScrollSyncNeeded {
      let geom = context.shellControls.geometrySnapshot()
      if !geom.hasSurfacePaused {
        await context.appState.syncVirtualScrollIfNeeded()
      }
    }

    if batch.motionCompletionsPending {
      await context.appState.drainMotionCompletions()
    }

    if batch.keyframeStepNeeded {
      let geom = context.shellControls.geometrySnapshot()
      if !geom.hasSurfacePaused {
        if await context.appState.stepActiveKeyframesIfNeeded(at: context.elapsedSeconds()) {
          shouldPresent = true
        }
      }
    }

    return await Self.commitAndPublishAppState(
      shouldPresent: shouldPresent,
      surfaceResized: surfaceResized,
      scenePhaseChanged: scenePhaseChanged,
      context: context
    )
  }

  @AppActor
  private static func commitAndPublishAppState(
    shouldPresent initialPresent: Bool,
    surfaceResized: Bool,
    scenePhaseChanged: Bool,
    context: DesktopWindowContext
  ) async -> Bool {
    let readiness = context.appState.queryReadiness()
    if readiness.isCloseRequested {
      context.renderChannel.finish()
      context.shellControls.markCloseRequested()
      return true
    }

    var shouldPresent = initialPresent
    let geom = context.shellControls.geometrySnapshot()
    let surfaceReady = !geom.hasSurfacePaused && !Self.isSurfacePaused(context.host.windowState)
    var committedTree: SemanticTree?
    if surfaceReady {
      let collectA11y = context.a11yBridge != nil
      if readiness.needsCommit {
        committedTree = await context.appState.commitScene(
          at: context.elapsedSeconds(), collectSemanticTree: collectA11y
        )
        shouldPresent = true
      } else if readiness.hasUnobservedCommit {
        committedTree = context.appState.consumeUnobservedSemanticTree(
          collectSemanticTree: collectA11y
        )
        shouldPresent = true
      }
      if context.appState.consumePendingPresent() || context.appState.hasActiveKeyframesSnapshot() {
        shouldPresent = true
      }
    } else if scenePhaseChanged && readiness.needsCommit {
      _ = await context.appState.commitScene(
        at: context.elapsedSeconds(), collectSemanticTree: false
      )
    }

    let controls = context.appState.queryShellControls(for: context.descriptor)
    context.shellControls.publishAppControls(
      textInputRect: controls.activeTextInputRect,
      cursorStyle: controls.activeCursorStyle,
      dragRegions: controls.windowDragRegions,
      desiredContentSize: controls.desiredContentSize,
      nativeSurfacePlacements: controls.nativeSurfacePlacements,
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
}

extension DesktopWindowLoop {
  @RenderActor
  private static func runRenderActorWorker(context: DesktopWindowContext) async throws {
    let pipeline = context.appState.renderPipeline
    let hasMotion = pipeline.hasActiveAnimations || context.appState.hasActiveKeyframesSnapshot()
    if hasMotion || context.renderChannel.hasPendingWork {
      try await Self.drainRenderPresentationBurst(
        initialTrigger: context.renderChannel.drainPending(),
        pipeline: pipeline,
        context: context
      )
    }

    for await _ in context.renderChannel.signals {
      if Task.isCancelled || Self.shouldStopWindow(context) { return }
      guard let trigger = context.renderChannel.drainPending() else { continue }
      try await Self.drainRenderPresentationBurst(
        initialTrigger: trigger, pipeline: pipeline, context: context
      )
    }
  }

  @RenderActor
  internal static func drainRenderPresentationBurst(
    initialTrigger: DesktopRenderTrigger?,
    pipeline: RenderPipeline,
    context: DesktopWindowContext,
    presentOverride: (@RenderActor () throws -> DesktopPresentRecordOutcome)? = nil
  ) async throws {
    let clock = ContinuousClock()
    var pendingTrigger = initialTrigger
    var retryingReconfigure = false
    while !Task.isCancelled && !Self.shouldStopWindow(context) {
      let frameStart = clock.now
      let shouldPresentThisPass = Self.applyPendingRenderTrigger(
        pendingTrigger: &pendingTrigger, pipeline: pipeline, context: context
      )
      let hasActiveWork =
        pipeline.hasActiveAnimations || context.appState.hasActiveKeyframesSnapshot()
      let nowSec = context.elapsedSeconds()
      context.displayLinkPacer.setDemand(hasActiveWork ? .interactive : .none, now: nowSec)
      if !shouldPresentThisPass && !retryingReconfigure && !hasActiveWork {
        context.displayLinkPacer.pollCoasting(now: nowSec)
        if context.renderChannel.hasPendingWork { continue }
        return
      }
      retryingReconfigure = false

      let ws = context.host.windowState
      if !ws.isOpen || Self.isSurfacePaused(ws) { return }

      let outcome: DesktopPresentRecordOutcome
      if let presentOverride {
        outcome = try presentOverride()
      } else {
        outcome = try Self.presentSingleRenderFrame(pipeline: pipeline, ws: ws, context: context)
      }
      if outcome.hitMaxFrames {
        context.controller.requestStop()
        context.appChannel.finish()
        return
      }
      Self.signalAppFollowUpWorkIfNeeded(pipeline: pipeline, context: context)
      if outcome.shouldRetryReconfigure {
        retryingReconfigure = true
        let delay = Self.reconfigureRetryDelayMilliseconds(retryCount: outcome.retryCount)
        try? await Task.sleep(for: .milliseconds(Int(delay)))
        continue
      }
      if context.renderChannel.hasPendingWork { continue }
      if !pipeline.hasActiveAnimations && !context.appState.hasActiveKeyframesSnapshot() {
        context.displayLinkPacer.setDemand(.none, now: context.elapsedSeconds())
        return
      }
      let pacedSeconds = max(context.displayLinkPacer.effectiveFrameIntervalSeconds, 0.001)
      let targetInterval = Duration.nanoseconds(Int64((pacedSeconds * 1_000_000_000.0).rounded()))
      await Self.paceNextAnimationFrame(
        frameStart: frameStart, targetInterval: targetInterval, clock: clock, context: context
      )
    }
  }

  @RenderActor
  private static func applyPendingRenderTrigger(
    pendingTrigger: inout DesktopRenderTrigger?,
    pipeline: RenderPipeline,
    context: DesktopWindowContext
  ) -> Bool {
    guard let trigger = pendingTrigger ?? context.renderChannel.drainPending() else {
      return false
    }
    pendingTrigger = nil
    if let liveResize = trigger.pendingPresentsWithTransaction {
      pipeline.setPresentsWithTransaction(liveResize)
    }
    if trigger.clearReconfigureRetry {
      context.shellControls.resetReconfigureRetries()
    }
    if let size = trigger.pendingResize, context.usedHardwareSurface,
      size.width >= 1 && size.height >= 1
    {
      Self.resizeSurfaceOnRenderActor(pipeline: pipeline, width: size.width, height: size.height)
    }
    return trigger.presentRequested || trigger.liveValueChanged || trigger.pendingResize != nil
  }

  @RenderActor
  private static func signalAppFollowUpWorkIfNeeded(
    pipeline: RenderPipeline,
    context: DesktopWindowContext
  ) {
    if pipeline.hasPendingVirtualScrollSync(
      thresholds: context.appState.virtualScrollThresholdSnapshot()
    ) {
      context.appChannel.signalVirtualScrollSync()
    }
    if pipeline.hasPendingMotionCompletions {
      context.appChannel.signalMotionCompletions()
    }
    if context.appState.hasActiveKeyframesSnapshot() {
      context.appChannel.signalKeyframeStep()
    }
  }

  @RenderActor
  private static func paceNextAnimationFrame(
    frameStart: ContinuousClock.Instant,
    targetInterval: Duration,
    clock: ContinuousClock,
    context: DesktopWindowContext
  ) async {
    let mode = context.descriptor.presentMode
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

  @RenderActor
  private static func presentSingleRenderFrame(
    pipeline: RenderPipeline,
    ws: WindowState,
    context: DesktopWindowContext
  ) throws -> DesktopPresentRecordOutcome {
    let now = context.elapsedSeconds()
    let scanoutTimestamp = context.displayLinkPacer.nextPresentationTimestamp(now: now)
    let (_, status) = try pipeline.renderAndPresentFrame(at: scanoutTimestamp, recordTrace: false)
    context.host.present(
      framebuffer: HostFramebuffer(
        width: 0, height: 0, bytes: [], scaleFactor: ws.scaleFactor, timestamp: scanoutTimestamp
      )
    )
    return context.shellControls.recordPresentStatus(
      status,
      usedHardwareSurface: context.usedHardwareSurface,
      statsStore: context.statsStore,
      maxFrames: context.options.maxFrames
    )
  }

  @RenderActor
  internal static func resizeSurfaceOnRenderActor(
    pipeline: RenderPipeline,
    width: Int,
    height: Int
  ) {
    guard width >= 1 && height >= 1 else { return }
    try? pipeline.resizeSurface(width: width, height: height)
  }
}
