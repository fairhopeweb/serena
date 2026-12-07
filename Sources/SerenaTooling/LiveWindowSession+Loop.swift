private import Logging
private import SerenaGPU
internal import SerenaHost
internal import ServiceLifecycle

extension LiveWindowSession {
  internal static let idleWaitSliceMilliseconds: Int32 = 50
  private static let offscreenAnimationPaceMilliseconds: Int32 = 8
  private static let reconfigureRetryBaseMilliseconds: Int32 = 16
  private static let maxReconfigureRetryMilliseconds: Int32 = 64
  private static let maxConsecutiveReconfigureRetries = 8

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
      let immediateDrain = readiness.needsCommit || preExternal || preWindow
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
      var surfaceResized = false
      if !events.isEmpty {
        counters.eventsDispatched += events.count
        let outcome = try await context.driver.dispatchBatch(
          events,
          elapsedSeconds: context.elapsedSeconds
        )
        surfaceResized = outcome.surfaceResized
        if outcome.closeRequested { break }
        if surfaceResized {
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
      if needsPresent || surfaceResized || post.needsCommit || post.hasActiveAnimations
        || postExternal || postWindow || counters.pendingReconfigureRetry
      {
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
        let step = Int32(max(counters.reconfigureRetryCount, 1))
        let delay = min(
          Self.reconfigureRetryBaseMilliseconds * step,
          Self.maxReconfigureRetryMilliseconds
        )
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
    switch outcome.status {
    case .presented, .suboptimalPresented:
      counters.framesPresented += 1
      counters.reconfigureRetryCount = 0
      counters.pendingReconfigureRetry = false
    case .skippedOccluded:
      counters.reconfigureRetryCount = 0
      counters.pendingReconfigureRetry = false
    case .needsReconfigure:
      if context.usedHardwareSurface {
        await resizeSurfaceIfValid(context: context)
        if counters.reconfigureRetryCount < Self.maxConsecutiveReconfigureRetries {
          counters.reconfigureRetryCount += 1
          counters.pendingReconfigureRetry = true
        } else {
          counters.pendingReconfigureRetry = false
        }
      } else {
        counters.pendingReconfigureRetry = false
      }
    }
  }

  @MainActor
  internal static func resizeSurfaceIfValid(context: LoopContext) async {
    let ws = context.window.windowState
    guard !isSurfacePaused(ws) else { return }
    do {
      try await context.driver.resizeWindowSurface(width: ws.pixelWidth, height: ws.pixelHeight)
    } catch {
      context.logger.warning("Swapchain surface resize failed: \(error)")
    }
  }

  @MainActor
  internal static func syncShellControls(
    window: any LiveWindowHost,
    driver: any LiveAppHostDriver,
    state: inout ShellSyncState
  ) async {
    let controls = await driver.queryShellControls()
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

  @MainActor
  internal static func shouldStop(
    context: LoopContext,
    framesPresented: Int
  ) -> Bool {
    if context.controller.isStopRequested || Task.isCancelled || !context.window.windowState.isOpen
    {
      return true
    }
    if let maxFrames = context.config.maxFrames, framesPresented >= maxFrames {
      return true
    }
    return false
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
    var teardownError: (any Error)?
    // Fence callback error recording BEFORE cancelling callback or stopping server/UDS.
    callbackErrorBox.markTeardownStarted()
    callbackTask?.cancel()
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
    // Tear down accessibility callbacks, adapter, and driver strictly BEFORE detaching
    // the GPU swapchain surface and closing the native OS window.
    a11yBridge?.teardown()
    await driver.clearWake()
    controller.detachWakeHandle()
    // Detach WebGPU swapchain surface strictly BEFORE closing OS window / native layer.
    await driver.detachWindowSurface()
    if isTextInputActive {
      window.stopTextInput()
    }
    window.close()
    return teardownError
  }

  private static func isSurfacePaused(_ ws: WindowState) -> Bool {
    ws.pixelWidth < 1 || ws.pixelHeight < 1
  }
}
