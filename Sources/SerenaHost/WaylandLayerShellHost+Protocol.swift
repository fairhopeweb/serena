internal import SerenaCore
public import SerenaLayout
import Synchronization

// MARK: - Compositor Configure, Spec Updates, & PlatformHost Conformance

extension WaylandLayerShellHost {
  /// Processes a compositor `zwlr_layer_surface_v1.configure(serial, width, height)` event,
  /// acknowledging `serial`, committing updated geometry, and emitting `.resize`.
  public func handleConfigure(
    serial: UInt32,
    width: Int,
    height: Int
  ) throws(WaylandLayerShellError) {
    try state.withLock { current throws(WaylandLayerShellError) in
      guard current.windowState.isOpen else { throw .alreadyClosed }
      guard width >= 0, height >= 0,
        width <= Self.maxSurfaceDimension,
        height <= Self.maxSurfaceDimension
      else {
        throw .invalidSize(width: width, height: height)
      }
      let resolvedWidth = width > 0 ? Float(width) : current.windowState.width
      let resolvedHeight = height > 0 ? Float(height) : current.windowState.height
      guard resolvedWidth > 0.0, resolvedHeight > 0.0 else {
        throw .invalidSize(width: width, height: height)
      }
      current.lastAcknowledgedSerial = serial
      current.acknowledgedConfigureCount &+= 1
      current.surfaceCommitCount &+= 1
      current.windowState.width = resolvedWidth
      current.windowState.height = resolvedHeight
      current.windowState.needsRedraw = true
      current.eventQueue.append(.resize(width: resolvedWidth, height: resolvedHeight))
    }
  }

  /// Recomputes `WaylandLayerSurfaceConfig` from a new `OverlaySpec` and marks a surface commit.
  public func updateOverlaySpec(
    _ spec: OverlaySpec,
    margins: WaylandLayerMargins? = nil,
    interactiveMode: WaylandKeyboardInteractivity? = nil
  ) throws(WaylandLayerShellError) {
    try state.withLock { current throws(WaylandLayerShellError) in
      guard current.windowState.isOpen else { throw .alreadyClosed }
      let nextInteractive = interactiveMode ?? current.interactiveMode
      let nextMargins = margins ?? current.layerSurfaceConfig.margins
      let nextConfig = WaylandLayerSurfaceConfig(
        spec: spec,
        margins: nextMargins,
        interactiveMode: nextInteractive,
        namespace: current.layerSurfaceConfig.namespace
      )
      current.overlaySpec = spec
      current.interactiveMode = nextInteractive
      current.layerSurfaceConfig = nextConfig
      current.windowState.overlaySpec = spec
      current.windowState.needsRedraw = true
      if nextConfig.keyboardInteractivity == .none {
        current.windowState.isFocused = false
      }
      current.surfaceCommitCount &+= 1
    }
  }

  /// Returns X11 override-redirect fallback metadata corresponding to the current `OverlaySpec`
  /// when running on a session lacking `zwlr_layer_shell_v1`.
  public func x11OverrideRedirectFallback(
    inputRegions: InputRegionRects = InputRegionRects()
  ) -> X11OverrideRedirectFallbackSpec {
    let spec = state.withLock { $0.overlaySpec }
    return X11OverrideRedirectFallbackSpec(from: spec, inputRegions: inputRegions)
  }

  /// Updates the Wayland `wl_region` input mask for regional click-through on live surfaces.
  public func setInputRegions(_ regions: [LayoutRect]) {
    let sanitized = InputRegionRects(regions)
    let (conn, passThrough) = state.withLock { current in
      (current.liveConnection, current.overlaySpec.passThroughPointer)
    }
    conn?.updateInputRegions(sanitized, passThroughPointer: passThrough)
  }

  public func pollEvents() -> [HostEvent] {
    let connection = state.withLock { current -> WaylandLiveConnection? in
      guard current.windowState.isOpen else { return nil }
      return current.liveConnection
    }
    connection?.dispatchPending()
    return state.withLock { current in
      guard current.windowState.isOpen else { return [] }
      guard !current.eventQueue.isEmpty else { return [] }
      let drained = current.eventQueue
      current.eventQueue.removeAll(keepingCapacity: true)
      for event in drained {
        Self.applyWindowEffects(of: event, state: &current)
      }
      return drained
    }
  }

  public func enqueueSynthetic(_ event: HostEvent) {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.eventQueue.append(event)
    }
  }

  /// Presents `framebuffer`, throwing `WaylandLayerShellError.protocolNotBound` in `.live` mode
  /// when `wl_compositor` and `zwlr_layer_shell_v1` protocol objects are not bound.
  public func tryPresent(framebuffer: HostFramebuffer) throws(WaylandLayerShellError) {
    let liveConnection: WaylandLiveConnection? = try state.withLock {
      current throws(WaylandLayerShellError) in
      guard current.windowState.isOpen else { throw .alreadyClosed }
      switch mode {
      case .simulated:
        current.lastPresentedFrame = framebuffer
        current.lastPresentationError = nil
        current.presentedFrameCount &+= 1
        current.surfaceCommitCount &+= 1
        current.windowState.needsRedraw = false
        return nil
      case .live:
        guard let connection = current.liveConnection else {
          let err = WaylandLayerShellError.waylandUnavailable
          current.lastPresentationError = err
          throw err
        }
        return connection
      }
    }
    if let liveConnection {
      do throws(WaylandLayerShellError) {
        try liveConnection.present()
      } catch {
        state.withLock { current in
          current.lastPresentationError = error
        }
        throw error
      }
      state.withLock { current in
        guard current.windowState.isOpen else { return }
        current.lastPresentedFrame = framebuffer
        current.lastPresentationError = nil
        current.presentedFrameCount &+= 1
        current.surfaceCommitCount &+= 1
        current.windowState.needsRedraw = false
      }
    }
  }

  public func present(framebuffer: HostFramebuffer) {
    do {
      try tryPresent(framebuffer: framebuffer)
    } catch {
      // Honest non-throwing PlatformHost handoff: error recorded in `lastPresentationError`
      // without fabricating a successful frame presentation.
    }
  }

  public func requestRedraw() {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.windowState.needsRedraw = true
      current.redrawRequestCount &+= 1
    }
  }

  public func close() {
    let liveConn = state.withLock { current -> WaylandLiveConnection? in
      guard current.windowState.isOpen || current.liveConnection != nil else { return nil }
      current.windowState.isOpen = false
      current.windowState.isFocused = false
      current.windowState.needsRedraw = false
      current.windowState.hasPendingCloseRequest = false
      current.eventQueue.removeAll(keepingCapacity: false)
      current.enterDue = nil
      if current.presenceState != .hidden {
        let effects = OverlayPresenceMachine.step(
          state: &current.presenceState,
          sequence: &current.attemptSequence,
          event: .dismissImmediately
        )
        Self.applyPresenceEffects(effects, now: 0.0, enterDuration: 0.0, state: &current)
      }
      let taken = current.liveConnection
      current.liveConnection = nil
      return taken
    }
    liveConn?.disconnect()
  }

  internal static func validateInitialSize(
    config: WindowConfig,
    anchors: OverlayAnchors
  ) throws(WaylandLayerShellError) {
    let maxDim = Float(Self.maxSurfaceDimension)
    guard config.width.isFinite, config.height.isFinite,
      config.width >= 0.0, config.height >= 0.0,
      config.width <= maxDim, config.height <= maxDim
    else {
      let reportedW =
        config.width.isFinite
        ? Int(min(max(config.width.rounded(), -1.0), Float(Int32.max)))
        : -1
      let reportedH =
        config.height.isFinite
        ? Int(min(max(config.height.rounded(), -1.0), Float(Int32.max)))
        : -1
      throw .invalidSize(width: reportedW, height: reportedH)
    }
    let w = Int(config.width.rounded())
    let h = Int(config.height.rounded())
    let allowsZeroWidth = anchors.contains([.left, .right])
    let allowsZeroHeight = anchors.contains([.top, .bottom])
    if (w == 0 && !allowsZeroWidth) || (h == 0 && !allowsZeroHeight) {
      throw .invalidSize(width: w, height: h)
    }
  }

  internal static func applyPresenceEffects(
    _ effects: Effects<OverlayPresenceMachine.Effect>,
    now: Double,
    enterDuration: Double,
    state: inout InternalState
  ) {
    effects.forEachEffect { effect in
      switch effect {
      case .mountOverlay:
        state.isSurfaceMounted = true
        state.mountCount &+= 1
        state.surfaceCommitCount &+= 1
        state.windowState.needsRedraw = true

      case .startEnterAnimation(let attempt):
        if enterDuration == 0.0 {
          state.enterDue = nil
          _ = OverlayPresenceMachine.step(
            state: &state.presenceState,
            sequence: &state.attemptSequence,
            event: .enterCompleted(attempt: attempt)
          )
        } else {
          let due = now + enterDuration
          state.enterDue = due.isFinite ? due : now
        }

      case .startExitAnimation:
        break

      case .cancelAnimation:
        state.enterDue = nil

      case .unmountOverlay:
        state.enterDue = nil
        state.isSurfaceMounted = false
        state.unmountCount &+= 1
        state.surfaceCommitCount &+= 1
        state.windowState.isFocused = false
      }
    }
  }

  internal static func applyWindowEffects(of event: HostEvent, state: inout InternalState) {
    switch event {
    case .resize(let width, let height):
      guard width.isFinite && width >= 0.0 && height.isFinite && height >= 0.0 else { return }
      state.windowState.width = width
      state.windowState.height = height
      state.windowState.needsRedraw = true
    case .scaleChange(let scale):
      guard scale.isFinite && scale > 0.0 else { return }
      state.windowState.scaleFactor = min(max(scale, 0.25), 16.0)
      state.windowState.needsRedraw = true
    case .focusChange(let focused):
      let allowsFocus =
        state.isSurfaceMounted && state.layerSurfaceConfig.keyboardInteractivity != .none
      state.windowState.isFocused = allowsFocus ? focused : false
    case .themeChange(let theme):
      state.windowState.theme = theme
      state.windowState.needsRedraw = true
    case .closeRequested:
      state.windowState.hasPendingCloseRequest = true
    case .safeAreaChange(let insets):
      state.windowState.safeAreaInsets = WindowConfig.sanitizeInsets(insets)
      state.windowState.needsRedraw = true
    case .liveResizeChange(let active):
      state.windowState.isInLiveResize = active
    case .pointer, .key, .scroll, .ime, .fileDrop, .magnify, .scenePhaseChange, .openURL:
      break
    }
  }

  internal static func simulatedProbeResult(displayName: String?) -> WaylandProbeResult {
    let display =
      if let displayName, !displayName.isEmpty {
        displayName
      } else {
        "wayland-simulated-0"
      }
    let wl = WaylandClientSymbols(
      hasDisplayConnect: true,
      hasDisplayDisconnect: true,
      hasDisplayDispatch: true,
      hasDisplayRoundtrip: true,
      hasProxyMarshalFlags: true
    )
    let xkb = XKBCommonSymbols(
      hasContextNew: true,
      hasContextUnref: true,
      hasKeymapNewFromString: true,
      hasStateNew: true,
      hasStateKeyGetUTF8: true
    )
    return WaylandProbeResult(
      readiness: .ready,
      waylandDisplay: display,
      waylandClientPath: "simulated://libwayland-client.so.0",
      xkbCommonPath: "simulated://libxkbcommon.so.0",
      waylandSymbols: wl,
      xkbSymbols: xkb,
      supportsLayerShell: true,
      probedCandidates: WaylandDynamicProbe.defaultWaylandCandidates
    )
  }
}
