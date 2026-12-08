import SerenaCore
import Testing

@testable import SerenaHost

@Suite("WaylandLayerShellHost")
struct WaylandLayerShellTests {
  @Test("OverlaySpec maps deterministically onto WaylandLayerSurfaceConfig protocol values")
  func overlaySpecToLayerSurfaceConfigMapping() {
    let hudConfig = WaylandLayerSurfaceConfig(
      spec: .floatingHUD,
      margins: WaylandLayerMargins(top: 12, right: 16, bottom: 0, left: 0),
      interactiveMode: .exclusive,
      namespace: "serena-hud"
    )
    #expect(hudConfig.layer == .overlay)
    #expect(hudConfig.layerProtocolValue == 3)
    #expect(hudConfig.anchors == [.top, .right])
    #expect(hudConfig.anchorBitmask == (1 | 8))
    #expect(hudConfig.exclusiveZone == 0)
    #expect(hudConfig.margins == WaylandLayerMargins(top: 12, right: 16, bottom: 0, left: 0))
    // nonActivating == true forces keyboardInteractivity == .none (0), ignoring interactiveMode.
    #expect(hudConfig.keyboardInteractivity == .none)
    #expect(hudConfig.keyboardInteractivityValue == 0)
    #expect(hudConfig.passThroughPointer == true)
    #expect(hudConfig.namespace == "serena-hud")

    let barSpec = OverlaySpec(
      layer: .top,
      anchors: [.top, .left, .right],
      exclusiveZone: 32,
      nonActivating: true,
      passThroughPointer: false
    )
    let barConfig = WaylandLayerSurfaceConfig(spec: barSpec)
    #expect(barConfig.layerProtocolValue == 2)
    #expect(barConfig.anchorBitmask == (1 | 4 | 8))
    #expect(barConfig.exclusiveZone == 32)
    #expect(barConfig.keyboardInteractivity == .none)
    #expect(barConfig.keyboardInteractivityValue == 0)
    #expect(barConfig.namespace == "serena-overlay")

    let launcherSpec = OverlaySpec(
      layer: .overlay,
      anchors: [.top, .bottom, .left, .right],
      exclusiveZone: -1,
      nonActivating: false,
      passThroughPointer: false
    )
    let onDemand = WaylandLayerSurfaceConfig(spec: launcherSpec, interactiveMode: .onDemand)
    #expect(onDemand.anchorBitmask == (1 | 2 | 4 | 8))
    #expect(onDemand.exclusiveZone == -1)
    #expect(onDemand.keyboardInteractivity == .onDemand)
    #expect(onDemand.keyboardInteractivityValue == 2)

    let exclusive = WaylandLayerSurfaceConfig(
      spec: launcherSpec,
      interactiveMode: .exclusive,
      namespace: ""
    )
    #expect(exclusive.keyboardInteractivity == .exclusive)
    #expect(exclusive.keyboardInteractivityValue == 1)
    #expect(exclusive.namespace == "serena-overlay")

    let bgSpec = OverlaySpec(layer: .background, anchors: OverlayAnchors(rawValue: 0xFF))
    let bgConfig = WaylandLayerSurfaceConfig(spec: bgSpec)
    #expect(bgConfig.layerProtocolValue == 0)
    #expect(bgConfig.anchorBitmask == 0x0F)

    let bottomSpec = OverlaySpec(layer: .bottom, anchors: [.bottom])
    let bottomConfig = WaylandLayerSurfaceConfig(spec: bottomSpec)
    #expect(bottomConfig.layerProtocolValue == 1)
    #expect(bottomConfig.anchorBitmask == 2)
  }

  @Test("Live mode fails gracefully with waylandUnavailable and validates surface sizes safely")
  func liveModeGracefulFailureAndSizeValidation() {
    #expect(throws: WaylandLayerShellError.waylandUnavailable) {
      _ = try WaylandLayerShellHost(
        mode: .live,
        waylandDisplayOverride: "wayland-nonexistent-test",
        searchPaths: ["/nonexistent/serena-p8/wayland"],
        includeDefaultCandidates: false
      )
    }

    let zeroConfig = WindowConfig(width: 0.0, height: 0.0, minSize: .zero)
    #expect(throws: WaylandLayerShellError.invalidSize(width: 0, height: 0)) {
      _ = try WaylandLayerShellHost(
        mode: .simulated,
        config: zeroConfig,
        overlaySpec: OverlaySpec(layer: .overlay, anchors: [])
      )
    }

    // Non-representable huge floats fail cleanly with invalidSize instead of trapping.
    let hugeConfig = WindowConfig(
      width: Float.greatestFiniteMagnitude,
      height: 100.0,
      minSize: .zero
    )
    do {
      _ = try WaylandLayerShellHost(mode: .simulated, config: hugeConfig)
      Issue.record("Expected invalidSize for huge float width")
    } catch let error {
      guard case .invalidSize = error else {
        Issue.record("Unexpected error: \(error)")
        return
      }
    }

    // Zero width is valid in wlr-layer-shell when both left & right anchors are set.
    let stretchedBar = try? WaylandLayerShellHost(
      mode: .simulated,
      config: WindowConfig(width: 0.0, height: 32.0, minSize: .zero),
      overlaySpec: OverlaySpec(layer: .top, anchors: [.top, .left, .right], exclusiveZone: 32)
    )
    #expect(stretchedBar != nil)
    stretchedBar?.close()
  }

  @Test("Simulated WaylandLayerShellHost handles show, Attempt fencing, configure, and present")
  func simulatedShowConfigureAndPresent() throws {
    let host = try WaylandLayerShellHost(
      mode: .simulated,
      config: WindowConfig(
        title: "Command HUD",
        width: 400.0,
        height: 240.0,
        minSize: .zero,
        scaleFactor: 2.0
      ),
      overlaySpec: .floatingHUD,
      margins: WaylandLayerMargins(top: 16, right: 16, bottom: 0, left: 0)
    )

    #expect(host.mode == .simulated)
    #expect(host.probeResult.isAvailable == true)
    #expect(host.probeResult.supportsLayerShell == true)
    #expect(host.presenceState == .hidden)
    #expect(host.isSurfaceMounted == false)
    #expect(host.windowState.isOpen == true)
    #expect(host.windowState.isFocused == false)

    let enteringState = try host.showOverlay(at: 1.0, enterDuration: 0.15)
    guard case .entering(let enterAttempt) = enteringState else {
      Issue.record("Expected .entering state after showOverlay")
      return
    }
    #expect(host.isSurfaceMounted == true)
    #expect(host.mountCount == 1)

    #expect(host.completeEnter(attempt: Attempt(rawValue: 999)) == .entering(attempt: enterAttempt))
    #expect(host.advancePresence(to: 1.10) == .entering(attempt: enterAttempt))
    #expect(host.advancePresence(to: 1.15) == .visible)

    try host.handleConfigure(serial: 42, width: 640, height: 360)
    #expect(host.lastAcknowledgedSerial == 42)
    #expect(host.acknowledgedConfigureCount == 1)
    #expect(host.windowState.width == 640.0)
    #expect(host.windowState.height == 360.0)
    #expect(host.windowState.pixelWidth == 1280)
    #expect(host.windowState.pixelHeight == 720)

    host.enqueueSynthetic(.focusChange(true))
    let polled = host.pollEvents()
    #expect(polled == [.resize(width: 640.0, height: 360.0), .focusChange(true)])
    #expect(host.windowState.isFocused == false)

    #expect(throws: WaylandLayerShellError.invalidSize(width: -1, height: 100)) {
      try host.handleConfigure(serial: 43, width: -1, height: 100)
    }

    host.requestRedraw()
    #expect(host.redrawRequestCount == 1)
    #expect(host.windowState.needsRedraw == true)
    let fb = HostFramebuffer(width: 4, height: 4, fill: SIMD4(10, 20, 30, 255), scaleFactor: 2.0)
    host.present(framebuffer: fb)
    #expect(host.presentedFrameCount == 1)
    #expect(host.lastPresentedFrame == fb)
    #expect(host.windowState.needsRedraw == false)
    host.close()
  }

  @Test("Simulated host handles spec updates, re-entry during exit, settle, and close isolation")
  func simulatedSpecUpdateDismissAndCloseIsolation() throws {
    let host = try WaylandLayerShellHost(mode: .simulated, overlaySpec: .floatingHUD)

    // Immediate enter (enterDuration == 0) reaches .visible directly.
    #expect(try host.showOverlay(at: 1.0, enterDuration: 0.0) == .visible)
    #expect(host.isSurfaceMounted == true)

    let updatedSpec = OverlaySpec(
      layer: .top,
      anchors: [.top, .left, .right],
      exclusiveZone: 40,
      nonActivating: false,
      passThroughPointer: false
    )
    let commitsBefore = host.surfaceCommitCount
    try host.updateOverlaySpec(updatedSpec, margins: .zero, interactiveMode: .onDemand)
    #expect(host.overlaySpec == updatedSpec)
    #expect(host.layerSurfaceConfig.layerProtocolValue == 2)
    #expect(host.layerSurfaceConfig.anchorBitmask == (1 | 4 | 8))
    #expect(host.layerSurfaceConfig.exclusiveZone == 40)
    #expect(host.layerSurfaceConfig.keyboardInteractivity == .onDemand)
    #expect(host.surfaceCommitCount == commitsBefore + 1)
    host.enqueueSynthetic(.focusChange(true))
    _ = host.pollEvents()
    #expect(host.windowState.isFocused == true)

    // Dismiss -> re-show during exit cancels stale exit attempt without double-mounting.
    let firstExit = try host.dismissOverlay(at: 2.0, exitDuration: 0.2)
    guard case .exiting(let staleExitAttempt, _) = firstExit else {
      Issue.record("Expected .exiting state")
      return
    }
    let reenter = try host.showOverlay(at: 2.05, enterDuration: 0.1)
    guard case .entering = reenter else {
      Issue.record("Expected .entering on re-entry during exit")
      return
    }
    #expect(host.mountCount == 1)
    #expect(host.completeExit(attempt: staleExitAttempt, at: 2.5) == reenter)
    #expect(host.advancePresence(to: 2.15) == .visible)

    // Final dismiss -> settle at due -> unmounted cleanly.
    let finalExit = try host.dismissOverlay(at: 3.0, exitDuration: 0.2)
    guard case .exiting(let finalAttempt, let due) = finalExit else {
      Issue.record("Expected final .exiting state")
      return
    }
    #expect(due == 3.2)
    #expect(host.advancePresence(to: 3.1) == finalExit)
    #expect(host.completeExit(attempt: finalAttempt, at: 3.2) == .hidden)
    #expect(host.isSurfaceMounted == false)
    #expect(host.unmountCount == 1)
    #expect(host.windowState.isFocused == false)

    // Idempotent close() and strict post-close isolation.
    host.close()
    host.close()
    #expect(host.windowState.isOpen == false)
    let presentedBefore = host.presentedFrameCount
    let redrawBefore = host.redrawRequestCount
    host.enqueueSynthetic(.closeRequested)
    host.requestRedraw()
    host.present(framebuffer: HostFramebuffer(width: 2, height: 2))
    #expect(host.pollEvents().isEmpty)
    #expect(host.presentedFrameCount == presentedBefore)
    #expect(host.redrawRequestCount == redrawBefore)
    #expect(throws: WaylandLayerShellError.alreadyClosed) { try host.showOverlay(at: 4.0) }
    #expect(throws: WaylandLayerShellError.alreadyClosed) { try host.dismissOverlay(at: 4.0) }
    #expect(throws: WaylandLayerShellError.alreadyClosed) {
      try host.handleConfigure(serial: 44, width: 320, height: 240)
    }
    #expect(throws: WaylandLayerShellError.alreadyClosed) {
      try host.updateOverlaySpec(.floatingHUD)
    }
  }

  @Test("Presence guards reject NaN/Inf/overflow without losing enterDue and gate focus on mount")
  func presenceGuardsOverflowDuplicateAndDismissImmediately() throws {
    let activatingSpec = OverlaySpec(
      layer: .overlay,
      anchors: [.top],
      exclusiveZone: 0,
      nonActivating: false
    )
    let host = try WaylandLayerShellHost(
      mode: .simulated,
      overlaySpec: activatingSpec,
      interactiveMode: .onDemand
    )

    // Even activating overlays start unfocused while .hidden and reject focus until mounted.
    #expect(host.windowState.isFocused == false)
    host.enqueueSynthetic(.focusChange(true))
    _ = host.pollEvents()
    #expect(host.windowState.isFocused == false)

    // Non-finite or overflowing showOverlay does not mount or mutate state.
    #expect(try host.showOverlay(at: .nan, enterDuration: 0.1) == .hidden)
    #expect(try host.showOverlay(at: 1.0, enterDuration: .infinity) == .hidden)
    #expect(
      try host.showOverlay(at: .greatestFiniteMagnitude, enterDuration: 1e308) == .hidden
    )
    #expect(host.isSurfaceMounted == false)
    #expect(try host.dismissOverlay(at: 1.0, exitDuration: 0.1) == .hidden)

    // Enter with valid due time, then test duplicate show + overflowing/NaN dismissOverlay.
    let entering = try host.showOverlay(at: 1.0, enterDuration: 0.25)
    guard case .entering = entering else {
      Issue.record("Expected .entering state")
      return
    }
    #expect(try host.showOverlay(at: 1.1, enterDuration: 1.0) == entering)
    #expect(host.mountCount == 1)
    #expect(try host.dismissOverlay(at: .nan, exitDuration: 0.1) == entering)
    #expect(try host.dismissOverlay(at: 1.1, exitDuration: .infinity) == entering)
    #expect(
      try host.dismissOverlay(at: .greatestFiniteMagnitude, exitDuration: 1e308) == entering
    )

    // Original enterDue (1.25) MUST still be intact after rejected dismissOverlay calls!
    #expect(host.advancePresence(to: 1.24) == entering)
    #expect(host.advancePresence(to: 1.25) == .visible)

    // Mounted activating overlay accepts focusChange(true).
    host.enqueueSynthetic(.focusChange(true))
    _ = host.pollEvents()
    #expect(host.windowState.isFocused == true)

    // Duplicate dismissOverlay while .exiting is a no-op; dismissImmediately unmounts right away.
    let exiting = try host.dismissOverlay(at: 2.0, exitDuration: 0.5)
    guard case .exiting = exiting else {
      Issue.record("Expected .exiting state")
      return
    }
    #expect(try host.dismissOverlay(at: 2.1, exitDuration: 0.1) == exiting)
    #expect(try host.dismissImmediately() == .hidden)
    #expect(host.isSurfaceMounted == false)
    #expect(host.windowState.isFocused == false)
    host.close()
  }

  @Test("Live Wayland presentation reports protocolNotBound honestly when globals are unbound")
  func liveWaylandProtocolBindingHonesty() throws {
    // Disconnected live connection throws .alreadyClosed.
    #expect(throws: WaylandLayerShellError.alreadyClosed) {
      try WaylandLiveConnection.validateProtocolBinding(
        isConnected: false,
        hasBoundCompositor: false,
        hasBoundLayerShell: false
      )
    }

    // Connected wl_display without wl_compositor and zwlr_layer_shell_v1 throws .protocolNotBound.
    let expectedError = WaylandLayerShellError.protocolNotBound(
      WaylandLiveConnection.unboundProtocolReason
    )
    #expect(throws: expectedError) {
      try WaylandLiveConnection.validateProtocolBinding(
        isConnected: true,
        hasBoundCompositor: false,
        hasBoundLayerShell: false
      )
    }
    #expect(throws: expectedError) {
      try WaylandLiveConnection.validateProtocolBinding(
        isConnected: true,
        hasBoundCompositor: true,
        hasBoundLayerShell: false
      )
    }
    #expect(expectedError.description.contains("not bound"))

    // Both protocol globals bound succeeds cleanly.
    try WaylandLiveConnection.validateProtocolBinding(
      isConnected: true,
      hasBoundCompositor: true,
      hasBoundLayerShell: true
    )

    // Simulated host tryPresent commits cleanly while open and throws .alreadyClosed once closed.
    let host = try WaylandLayerShellHost(mode: .simulated)
    #expect(host.isLivePresentationBound == true)
    let frame = HostFramebuffer(width: 2, height: 2)
    try host.tryPresent(framebuffer: frame)
    #expect(host.presentedFrameCount == 1)
    #expect(host.lastPresentationError == nil)

    host.close()
    #expect(host.isLivePresentationBound == false)
    #expect(throws: WaylandLayerShellError.alreadyClosed) {
      try host.tryPresent(framebuffer: frame)
    }
  }
}
