internal import SerenaA11y
internal import SerenaHost
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaUI

extension DesktopWindowLoop {
  /// Thread 0 retains each handle and cancels and joins it before releasing the window or session.
  internal static func startSessionTask(
    controller: DesktopAppController,
    reportingTo errorBox: DesktopErrorBox,
    operation: @escaping @Sendable () async throws -> Void
  ) -> Task<Void, Never> {
    Task(priority: .userInitiated) {
      do {
        try await operation()
      } catch {
        errorBox.storeError(error)
        controller.requestStop()
      }
    }
  }
}

extension DesktopWindowContext {
  var shouldStop: Bool {
    if controller.isStopRequested || shellControls.isCloseRequested {
      return true
    }
    if controller.isCloseRequested(for: windowID) {
      return true
    }
    if let maxFrames = options.maxFrames,
      statsStore.framesPresented >= maxFrames
    {
      return true
    }
    if let maxDuration = options.maxDurationSeconds,
      elapsedSeconds() >= maxDuration
    {
      return true
    }
    return !host.windowState.isOpen
  }

  @RenderActor
  func resizeSurface(width: Int, height: Int) {
    guard width >= 1 && height >= 1 else { return }
    try? appState.renderPipeline.resizeSurface(width: width, height: height)
  }
}

/// The app and render lanes for one window share its channels, clock and display-link pacer.
/// Thread 0 retains the task handle in the window slot and joins it before detaching the surface.
internal struct DesktopWindowWorkers: Sendable {
  private let context: DesktopWindowContext
  private let presentOverride: (@RenderActor @Sendable () throws -> DesktopPresentRecordOutcome)?

  init(
    context: DesktopWindowContext,
    presentOverride: (@RenderActor @Sendable () throws -> DesktopPresentRecordOutcome)? = nil
  ) {
    self.context = context
    self.presentOverride = presentOverride
  }

  func start(reportingTo workerErrorBox: DesktopErrorBox) -> Task<Void, Never> {
    DesktopWindowLoop.startSessionTask(controller: context.controller, reportingTo: workerErrorBox)
    {
      do {
        // A failed lane cancels its sibling even when that lane is idle on its channel.
        try await withThrowingDiscardingTaskGroup { group in
          group.addTask { try await runAppActorWorker() }
          group.addTask { try await runRenderActorWorker() }
        }
      } catch is CancellationError {
        // Expected on clean window or session shutdown.
      }
    }
  }

  @AppActor
  private func runAppActorWorker() async throws {
    let initialReadiness = context.appState.queryReadiness()
    let hasInitialWork =
      context.appChannel.hasPendingWork || initialReadiness.needsCommit
      || initialReadiness.needsPresent || (context.a11yBridge?.hasPendingActions ?? false)
    if hasInitialWork {
      let initial = context.appChannel.drainPending() ?? DesktopAppWorkBatch(dirtyObserved: true)
      if try await processAppBatch(initial) { return }
    }

    for await _ in context.appChannel.signals {
      if Task.isCancelled || context.shouldStop { return }
      while let batch = context.appChannel.drainPending() {
        if try await processAppBatch(batch) { return }
      }
    }
  }

  @AppActor
  private func processAppBatch(_ batch: DesktopAppWorkBatch) async throws -> Bool {
    if Task.isCancelled || context.shouldStop { return true }
    var shouldPresent = false
    var surfaceResized = false
    var scenePhaseChanged = false
    context.appState.syncRefreshRate(context.displayLinkPacer.maximumRefreshHz)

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

    return await commitAndPublishAppState(
      shouldPresent: shouldPresent,
      surfaceResized: surfaceResized,
      scenePhaseChanged: scenePhaseChanged
    )
  }

  @AppActor
  private func commitAndPublishAppState(
    shouldPresent initialPresent: Bool,
    surfaceResized: Bool,
    scenePhaseChanged: Bool
  ) async -> Bool {
    let readiness = context.appState.queryReadiness()
    if readiness.isCloseRequested {
      context.renderChannel.finish()
      context.shellControls.markCloseRequested()
      return true
    }

    var shouldPresent = initialPresent
    let geom = context.shellControls.geometrySnapshot()
    let surfaceReady = !geom.hasSurfacePaused && !context.host.windowState.isSurfacePaused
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

  private static let reconfigureRetryBaseMilliseconds: Int32 = 16
  private static let maxReconfigureRetryMilliseconds: Int32 = 64

  private static func reconfigureRetryDelayMilliseconds(retryCount: Int) -> Int32 {
    let step = Int32(max(retryCount, 1))
    return min(reconfigureRetryBaseMilliseconds * step, maxReconfigureRetryMilliseconds)
  }

  @RenderActor
  private func runRenderActorWorker() async throws {
    let hasMotion =
      context.appState.renderPipeline.hasActiveAnimations
      || context.appState.hasActiveKeyframesSnapshot()
    if hasMotion || context.renderChannel.hasPendingWork {
      try await drainRenderPresentationBurst(
        initialTrigger: context.renderChannel.drainPending()
      )
    }

    for await _ in context.renderChannel.signals {
      if Task.isCancelled || context.shouldStop { return }
      guard let trigger = context.renderChannel.drainPending() else { continue }
      try await drainRenderPresentationBurst(initialTrigger: trigger)
    }
  }

  @RenderActor
  internal func drainRenderPresentationBurst(
    initialTrigger: DesktopRenderTrigger?
  ) async throws {
    let pipeline = context.appState.renderPipeline
    let clock = ContinuousClock()
    var pendingTrigger = initialTrigger
    var retryingReconfigure = false
    while !Task.isCancelled && !context.shouldStop {
      let frameStart = clock.now
      let shouldPresentThisPass = applyPendingRenderTrigger(
        pendingTrigger: &pendingTrigger, pipeline: pipeline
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
      if !ws.isOpen || ws.isSurfacePaused {
        context.displayLinkPacer.stopImmediately()
        return
      }

      let outcome: DesktopPresentRecordOutcome
      if let presentOverride {
        outcome = try presentOverride()
      } else {
        outcome = try presentSingleRenderFrame(pipeline: pipeline, ws: ws)
      }
      if outcome.hitMaxFrames {
        context.controller.requestStop()
        context.appChannel.finish()
        return
      }
      signalAppFollowUpWorkIfNeeded(pipeline: pipeline)
      if outcome.shouldRetryReconfigure {
        retryingReconfigure = true
        let delay = Self.reconfigureRetryDelayMilliseconds(retryCount: outcome.retryCount)
        try? await Task.sleep(for: .milliseconds(Int(delay)))
        continue
      }
      if !pipeline.hasActiveAnimations && !context.appState.hasActiveKeyframesSnapshot() {
        if context.renderChannel.hasPendingWork { continue }
        context.displayLinkPacer.setDemand(.none, now: context.elapsedSeconds())
        return
      }
      await paceNextAnimationFrame(frameStart: frameStart)
    }
  }

  @RenderActor
  private func applyPendingRenderTrigger(
    pendingTrigger: inout DesktopRenderTrigger?,
    pipeline: RenderPipeline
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
      context.resizeSurface(width: size.width, height: size.height)
    }
    return trigger.presentRequested || trigger.liveValueChanged || trigger.pendingResize != nil
  }

  @RenderActor
  private func signalAppFollowUpWorkIfNeeded(pipeline: RenderPipeline) {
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
  private func paceNextAnimationFrame(frameStart: ContinuousClock.Instant) async {
    #if !os(macOS)
      let mode = context.descriptor.presentMode
      if context.usedHardwareSurface && (mode == .fifo || mode == .fifoRelaxed) {
        await Task.yield()
        return
      }
    #endif
    await context.displayLinkPacer.waitForNextFrame(after: frameStart)
  }

  @RenderActor
  private func presentSingleRenderFrame(
    pipeline: RenderPipeline,
    ws: WindowState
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
}
