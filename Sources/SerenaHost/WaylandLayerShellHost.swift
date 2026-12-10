public import SerenaCore
import Synchronization

/// Edge margins in logical pixels applied to a Wayland `zwlr_layer_surface_v1`.
@frozen
public struct WaylandLayerMargins: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var top: Int32
  public var right: Int32
  public var bottom: Int32
  public var left: Int32

  public static let zero = Self(top: 0, right: 0, bottom: 0, left: 0)

  @inlinable
  public init(top: Int32 = 0, right: Int32 = 0, bottom: Int32 = 0, left: Int32 = 0) {
    self.top = top
    self.right = right
    self.bottom = bottom
    self.left = left
  }
}

/// Keyboard focus policy matching `zwlr_layer_surface_v1_keyboard_interactivity`.
@frozen
public enum WaylandKeyboardInteractivity:
  UInt32, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case none = 0
  case exclusive = 1
  case onDemand = 2
}

/// Deterministic `zwlr_layer_surface_v1` configuration derived from Serena's `OverlaySpec`.
public struct WaylandLayerSurfaceConfig: Sendable, Equatable, Hashable {
  public var layer: OverlayLayer
  public var anchors: OverlayAnchors
  public var exclusiveZone: Int32
  public var margins: WaylandLayerMargins
  public var keyboardInteractivity: WaylandKeyboardInteractivity
  public var passThroughPointer: Bool
  public var namespace: String

  /// `zwlr_layer_shell_v1_layer` enum integer (`0=background, 1=bottom, 2=top, 3=overlay`).
  package var layerProtocolValue: UInt32 {
    UInt32(layer.rawValue)
  }

  /// `zwlr_layer_surface_v1_anchor` bitmask (`top=1, bottom=2, left=4, right=8`).
  package var anchorBitmask: UInt32 {
    UInt32(anchors.rawValue & 0x0F)
  }

  /// `zwlr_layer_surface_v1_keyboard_interactivity` value (`0=none, 1=exclusive, 2=onDemand`).
  package var keyboardInteractivityValue: UInt32 {
    keyboardInteractivity.rawValue
  }

  public init(
    spec: OverlaySpec,
    margins: WaylandLayerMargins = .zero,
    interactiveMode: WaylandKeyboardInteractivity = .onDemand,
    namespace: String = "serena-overlay"
  ) {
    self.layer = spec.layer
    self.anchors = OverlayAnchors(rawValue: spec.anchors.rawValue & 0x0F)
    self.exclusiveZone = spec.exclusiveZone
    self.margins = margins
    self.keyboardInteractivity = spec.nonActivating ? .none : interactiveMode
    self.passThroughPointer = spec.passThroughPointer
    self.namespace = namespace.isEmpty ? "serena-overlay" : namespace
  }
}

/// Structured diagnostics returned by `WaylandLayerShellHost`.
public enum WaylandLayerShellError: Error, Sendable, Equatable, CustomStringConvertible {
  case waylandUnavailable
  case layerShellUnsupported
  case protocolNotBound(String)
  case connectionFailed(String)
  case alreadyClosed
  case invalidSize(width: Int, height: Int)

  public var description: String {
    switch self {
    case .waylandUnavailable:
      return "Wayland compositor environment or libwayland-client is unavailable on this host"
    case .layerShellUnsupported:
      return "Wayland client does not support wlr-layer-shell marshalling"
    case .protocolNotBound(let detail):
      return "Wayland layer-shell protocol objects are not bound: \(detail)"
    case .connectionFailed(let detail):
      return "Failed to connect to Wayland display: \(detail)"
    case .alreadyClosed:
      return "WaylandLayerShellHost has already been closed"
    case .invalidSize(let width, let height):
      return "Invalid Wayland layer surface size: \(width)x\(height)"
    }
  }
}

/// Operating mode for `WaylandLayerShellHost` (live OS Wayland vs deterministic simulation).
@frozen
public enum WaylandLayerShellMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case live = 0
  case simulated = 1
}

/// Linux native Wayland `wlr-layer-shell` overlay host wrapping `WaylandDynamicProbe`,
/// `OverlayPresenceMachine` (`Attempt`-fenced enter/exit transitions), and `OverlaySpec`.
public final class WaylandLayerShellHost: PlatformHost, Sendable {
  internal static let maxSurfaceDimension = 16_384

  internal struct InternalState: Sendable {
    var windowState: WindowState
    var overlaySpec: OverlaySpec
    var layerSurfaceConfig: WaylandLayerSurfaceConfig
    var interactiveMode: WaylandKeyboardInteractivity
    var presenceState: OverlayPresenceMachine.State = .hidden
    var attemptSequence = AttemptSequence()
    var enterDue: Double?
    var isSurfaceMounted = false
    var mountCount: UInt64 = 0
    var unmountCount: UInt64 = 0
    var lastAcknowledgedSerial: UInt32?
    var acknowledgedConfigureCount: UInt64 = 0
    var surfaceCommitCount: UInt64 = 0
    var eventQueue: [HostEvent] = []
    var lastPresentedFrame: HostFramebuffer?
    var lastPresentationError: WaylandLayerShellError?
    var presentedFrameCount: UInt64 = 0
    var redrawRequestCount: UInt64 = 0
    var liveConnection: WaylandLiveConnection?
  }

  public let mode: WaylandLayerShellMode
  package let probeResult: WaylandProbeResult
  public let memoryClipboard: MemoryClipboard

  internal let state: Mutex<InternalState>

  public var clipboard: any ClipboardStore {
    memoryClipboard
  }

  public var windowState: WindowState {
    state.withLock { $0.windowState }
  }

  public var overlaySpec: OverlaySpec {
    state.withLock { $0.overlaySpec }
  }

  public var layerSurfaceConfig: WaylandLayerSurfaceConfig {
    state.withLock { $0.layerSurfaceConfig }
  }

  public var presenceState: OverlayPresenceMachine.State {
    state.withLock { $0.presenceState }
  }

  public var isSurfaceMounted: Bool {
    state.withLock { $0.isSurfaceMounted }
  }

  public var mountCount: UInt64 {
    state.withLock { $0.mountCount }
  }

  public var unmountCount: UInt64 {
    state.withLock { $0.unmountCount }
  }

  public var lastAcknowledgedSerial: UInt32? {
    state.withLock { $0.lastAcknowledgedSerial }
  }

  public var acknowledgedConfigureCount: UInt64 {
    state.withLock { $0.acknowledgedConfigureCount }
  }

  public var surfaceCommitCount: UInt64 {
    state.withLock { $0.surfaceCommitCount }
  }

  public var lastPresentedFrame: HostFramebuffer? {
    state.withLock { $0.lastPresentedFrame }
  }

  /// Most recent presentation error observed when live presentation could not commit.
  public var lastPresentationError: WaylandLayerShellError? {
    state.withLock { $0.lastPresentationError }
  }

  /// Whether surface presentation is bound and capable of committing frames.
  public var isLivePresentationBound: Bool {
    state.withLock { current in
      guard current.windowState.isOpen else { return false }
      switch mode {
      case .simulated:
        return true
      case .live:
        return current.liveConnection?.isProtocolBound ?? false
      }
    }
  }

  public var presentedFrameCount: UInt64 {
    state.withLock { $0.presentedFrameCount }
  }

  public var redrawRequestCount: UInt64 {
    state.withLock { $0.redrawRequestCount }
  }

  /// Creates a Wayland `wlr-layer-shell` overlay host in `.live` or `.simulated` mode.
  public init(
    mode: WaylandLayerShellMode = .live,
    config: WindowConfig = WindowConfig(
      title: "Serena Overlay",
      width: 480.0,
      height: 320.0,
      minSize: .zero,
      transparent: true,
      decorations: false
    ),
    overlaySpec: OverlaySpec = .floatingHUD,
    margins: WaylandLayerMargins = .zero,
    interactiveMode: WaylandKeyboardInteractivity = .onDemand,
    namespace: String = "serena-overlay",
    theme: HostTheme = .dark,
    waylandDisplayOverride: String? = nil,
    searchPaths: [String] = [],
    includeDefaultCandidates: Bool = true,
    clipboard: MemoryClipboard = MemoryClipboard()
  ) throws(WaylandLayerShellError) {
    let surfaceConfig = WaylandLayerSurfaceConfig(
      spec: overlaySpec,
      margins: margins,
      interactiveMode: interactiveMode,
      namespace: namespace
    )
    try Self.validateInitialSize(config: config, anchors: surfaceConfig.anchors)

    let resolvedProbe: WaylandProbeResult
    let liveConnection: WaylandLiveConnection?
    switch mode {
    case .live:
      let probed = WaylandDynamicProbe.probe(
        waylandDisplayOverride: waylandDisplayOverride,
        searchPaths: searchPaths,
        includeDefaultCandidates: includeDefaultCandidates
      )
      guard probed.readiness == .ready else {
        throw .waylandUnavailable
      }
      guard probed.supportsLayerShell else {
        throw .layerShellUnsupported
      }
      liveConnection = try WaylandLiveConnection.connect(
        probeResult: probed,
        surfaceConfig: surfaceConfig,
        width: UInt32(max(Int(config.width.rounded()), 0)),
        height: UInt32(max(Int(config.height.rounded()), 0))
      )
      resolvedProbe = probed

    case .simulated:
      liveConnection = nil
      resolvedProbe = Self.simulatedProbeResult(displayName: waylandDisplayOverride)
    }

    let initialWindow = WindowState(
      config: config,
      overlaySpec: overlaySpec,
      theme: theme,
      isFocused: false
    )
    self.mode = mode
    self.probeResult = resolvedProbe
    self.memoryClipboard = clipboard
    self.state = Mutex(
      InternalState(
        windowState: initialWindow,
        overlaySpec: overlaySpec,
        layerSurfaceConfig: surfaceConfig,
        interactiveMode: interactiveMode,
        liveConnection: liveConnection
      )
    )
  }

  deinit {
    close()
  }

  // MARK: - Overlay Presence & Layer-Shell Protocol Controls

  /// Drives `OverlayPresenceMachine` with `.show`, mounting the overlay surface and entering.
  @discardableResult
  public func showOverlay(
    at now: Double = 0.0,
    enterDuration: Double = 0.0
  ) throws(WaylandLayerShellError) -> OverlayPresenceMachine.State {
    try state.withLock { current throws(WaylandLayerShellError) in
      guard current.windowState.isOpen else { throw .alreadyClosed }
      guard now.isFinite, enterDuration.isFinite else {
        return current.presenceState
      }
      let safeDuration = max(enterDuration, 0.0)
      guard (now + safeDuration).isFinite else {
        return current.presenceState
      }
      let effects = OverlayPresenceMachine.step(
        state: &current.presenceState,
        sequence: &current.attemptSequence,
        event: .show
      )
      Self.applyPresenceEffects(
        effects,
        now: now,
        enterDuration: safeDuration,
        state: &current
      )
      return current.presenceState
    }
  }

  /// Drives `OverlayPresenceMachine` with `.hide`, starting the exit animation or unmounting.
  @discardableResult
  public func dismissOverlay(
    at now: Double = 0.0,
    exitDuration: Double = 0.0
  ) throws(WaylandLayerShellError) -> OverlayPresenceMachine.State {
    try state.withLock { current throws(WaylandLayerShellError) in
      guard current.windowState.isOpen else { throw .alreadyClosed }
      guard now.isFinite, exitDuration.isFinite else {
        return current.presenceState
      }
      let safeDuration = max(exitDuration, 0.0)
      guard (now + safeDuration).isFinite else {
        return current.presenceState
      }
      let effects = OverlayPresenceMachine.step(
        state: &current.presenceState,
        sequence: &current.attemptSequence,
        event: .hide(now: now, exitDuration: safeDuration)
      )
      Self.applyPresenceEffects(effects, now: now, enterDuration: 0.0, state: &current)
      return current.presenceState
    }
  }

  /// Immediately cancels active enter/exit transitions and unmounts the overlay surface.
  @discardableResult
  public func dismissImmediately() throws(WaylandLayerShellError) -> OverlayPresenceMachine.State {
    try state.withLock { current throws(WaylandLayerShellError) in
      guard current.windowState.isOpen else { throw .alreadyClosed }
      let effects = OverlayPresenceMachine.step(
        state: &current.presenceState,
        sequence: &current.attemptSequence,
        event: .dismissImmediately
      )
      Self.applyPresenceEffects(effects, now: 0.0, enterDuration: 0.0, state: &current)
      return current.presenceState
    }
  }

  /// Advances timed enter/exit presence transitions to `now`, respecting `Attempt` fencing.
  @discardableResult
  public func advancePresence(to now: Double) -> OverlayPresenceMachine.State {
    guard now.isFinite else { return presenceState }
    return state.withLock { current in
      guard current.windowState.isOpen else { return current.presenceState }
      switch current.presenceState {
      case .entering(let attempt):
        if let due = current.enterDue, now >= due {
          current.enterDue = nil
          let effects = OverlayPresenceMachine.step(
            state: &current.presenceState,
            sequence: &current.attemptSequence,
            event: .enterCompleted(attempt: attempt)
          )
          Self.applyPresenceEffects(effects, now: now, enterDuration: 0.0, state: &current)
        }

      case .exiting(let attempt, let due):
        if now >= due {
          let effects = OverlayPresenceMachine.step(
            state: &current.presenceState,
            sequence: &current.attemptSequence,
            event: .exitCompleted(attempt: attempt, now: now)
          )
          Self.applyPresenceEffects(effects, now: now, enterDuration: 0.0, state: &current)
        }

      case .hidden, .visible:
        break
      }
      return current.presenceState
    }
  }

  /// Explicitly delivers an `Attempt`-fenced enter completion event to `OverlayPresenceMachine`.
  @discardableResult
  public func completeEnter(attempt: Attempt) -> OverlayPresenceMachine.State {
    state.withLock { current in
      guard current.windowState.isOpen else { return current.presenceState }
      let effects = OverlayPresenceMachine.step(
        state: &current.presenceState,
        sequence: &current.attemptSequence,
        event: .enterCompleted(attempt: attempt)
      )
      if current.presenceState == .visible {
        current.enterDue = nil
      }
      Self.applyPresenceEffects(effects, now: 0.0, enterDuration: 0.0, state: &current)
      return current.presenceState
    }
  }

  /// Explicitly delivers an `Attempt`-fenced exit completion event to `OverlayPresenceMachine`.
  @discardableResult
  public func completeExit(attempt: Attempt, at now: Double) -> OverlayPresenceMachine.State {
    state.withLock { current in
      guard current.windowState.isOpen else { return current.presenceState }
      let effects = OverlayPresenceMachine.step(
        state: &current.presenceState,
        sequence: &current.attemptSequence,
        event: .exitCompleted(attempt: attempt, now: now)
      )
      Self.applyPresenceEffects(effects, now: now, enterDuration: 0.0, state: &current)
      return current.presenceState
    }
  }
}
