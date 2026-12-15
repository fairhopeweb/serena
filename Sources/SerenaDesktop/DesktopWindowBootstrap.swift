internal import SerenaA11y
internal import SerenaCore
internal import SerenaHost
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaText
internal import SerenaUI

extension DesktopWindowLoop {
  internal static func bootstrapWindow(
    context: DesktopWindowContext,
    surfaceDescriptor: NativeSurfaceDescriptor?,
    initialEvents: [HostEvent]
  ) async throws {
    guard !Task.isCancelled, !context.shouldStop else { return }
    let ws = context.host.windowState
    _ = context.shellControls.updateWindowGeometry(ws)
    let resolvedParent =
      context.host.nativeWindowHandle
      ?? NativeSurfaceReconciler.resolveParentWindowHandle(from: surfaceDescriptor)
    if let resolvedParent {
      await context.appState.setNativeSurfaceParentWindow(resolvedParent)
    }
    if let surfaceDescriptor {
      do {
        try await context.appState.attachWindowSurface(
          surfaceDescriptor,
          width: max(ws.pixelWidth, 1),
          height: max(ws.pixelHeight, 1),
          presentMode: context.descriptor.presentMode,
          transparent: context.appState.backdrop.initialTransparency
        )
        context.markHardwareSurfaceAttached()
      } catch {
        // Fall back to offscreen rendering when swapchain attachment is unavailable.
      }
    }
    var closedDuringBootstrap = false
    if !context.descriptor.initiallyVisible {
      context.updateRenderVisibility(.visibilityChanged(false))
    }
    if !initialEvents.isEmpty {
      var latestLiveResize: Bool?
      for event in initialEvents {
        if case .scenePhaseChange(let phase) = event {
          context.updateRenderVisibility(.appBackgroundedChanged(phase == .background))
        }
        if case .liveResizeChange(let active) = event {
          latestLiveResize = active
        }
      }
      if let latestLiveResize {
        await context.appState.renderPipeline.setPresentsWithTransaction(latestLiveResize)
      }
      guard !Task.isCancelled, !context.shouldStop else { return }
      context.statsStore.addEventsDispatched(initialEvents.count)
      let outcome = try await context.appState.dispatchBatch(
        initialEvents, elapsedSeconds: context.elapsedSeconds
      )
      if outcome.surfaceResized && context.usedHardwareSurface {
        let geom = context.shellControls.geometrySnapshot()
        if !geom.hasSurfacePaused {
          await context.resizeSurface(
            width: geom.pixelWidth,
            height: geom.pixelHeight
          )
        }
      }
      if outcome.bringToFrontRequested {
        context.shellControls.requestBringToFront(suppressWake: true)
      }
      closedDuringBootstrap = outcome.closeRequested
      if closedDuringBootstrap {
        context.shellControls.markCloseRequested(suppressWake: true)
      }
    }
    if !closedDuringBootstrap && !context.shouldStop {
      try await Self.presentBootstrapFrame(context: context)
    }
  }

  private static func presentBootstrapFrame(context: DesktopWindowContext) async throws {
    let ws = context.host.windowState
    _ = context.shellControls.updateWindowGeometry(ws)
    let timestamp = context.elapsedSeconds()
    var committedTree: SemanticTree?
    // A prewarmed panel must install its lifecycle handlers and initial accessibility tree
    // before the shortcut that reveals it can run. Only presentation depends on visibility.
    if !ws.isSurfacePaused || context.descriptor.contentSizing != .none {
      committedTree = await context.appState.commitScene(
        at: timestamp, collectSemanticTree: context.a11yBridge != nil
      )
    }
    var frameStatus: SurfaceFrameStatus?
    if !context.shellControls.geometrySnapshot().hasSurfacePaused {
      let scanoutTimestamp = context.displayLinkPacer.nextPresentationTimestamp(now: timestamp)
      await context.appState.caretBlink.sync(in: context)
      _ = await context.appState.consumePendingPresent()
      let (_, status) = try await context.appState.renderPipeline.renderAndPresentFrame(
        at: scanoutTimestamp, recordTrace: false
      )
      frameStatus = status
      context.host.present(
        framebuffer: HostFramebuffer(
          width: 0, height: 0, bytes: [], scaleFactor: ws.scaleFactor, timestamp: scanoutTimestamp
        )
      )
      let record = context.shellControls.recordPresentStatus(
        status,
        usedHardwareSurface: context.usedHardwareSurface,
        statsStore: context.statsStore,
        maxFrames: context.options.maxFrames,
        suppressWake: true
      )
      if record.hitMaxFrames {
        context.controller.requestStop()
      } else if record.shouldRetryReconfigure && context.usedHardwareSurface {
        let currentWS = context.host.windowState
        if !currentWS.isSurfacePaused {
          await context.resizeSurface(
            width: currentWS.pixelWidth,
            height: currentWS.pixelHeight
          )
        }
      }
      if !context.shouldStop, let bridge = context.a11yBridge {
        let actions = bridge.drainPendingActions()
        if !actions.isEmpty {
          let dispatched = await context.appState.dispatchAccessibilityActions(actions)
          context.statsStore.addA11yActionsDispatched(dispatched)
        }
      }
    }
    let controls = await context.appState.queryShellControls(for: context.descriptor)
    context.shellControls.publishAppControls(
      textInput: controls.textInput,
      textInputResetID: controls.textInputResetID,
      cursorStyle: controls.activeCursorStyle,
      dragRegions: controls.windowDragRegions,
      desiredContentSize: controls.desiredContentSize,
      nativeSurfacePlacements: controls.nativeSurfacePlacements,
      closeRequested: false,
      semanticTree: committedTree, semanticCommitID: controls.semanticCommitID,
      suppressWake: true
    )
    if let frameStatus {
      await context.shellControls.publishPresentedTextInput(
        in: context.appState.renderPipeline, status: frameStatus, suppressWake: true
      )
    }
  }
}
