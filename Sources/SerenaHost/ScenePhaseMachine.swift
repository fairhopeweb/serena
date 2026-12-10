public import SerenaCore
private import Synchronization

/// Explicit state machine coalescing OS focus, visibility, occlusion, minimization, and
/// application foreground/background signals into exact edge-triggered `ScenePhase` transitions.
public enum ScenePhaseMachine: StateMachine {
  /// Tracked OS window and application lifecycle flags along with the derived `currentPhase`.
  public struct State: Sendable, Equatable, Hashable {
    public var focused: Bool
    public var visible: Bool
    public var occluded: Bool
    public var minimized: Bool
    public var appBackgrounded: Bool
    public var currentPhase: ScenePhase

    public init(
      focused: Bool = true,
      visible: Bool = true,
      occluded: Bool = false,
      minimized: Bool = false,
      appBackgrounded: Bool = false
    ) {
      self.focused = focused
      self.visible = visible
      self.occluded = occluded
      self.minimized = minimized
      self.appBackgrounded = appBackgrounded
      self.currentPhase = Self.derivePhase(
        focused: focused,
        visible: visible,
        occluded: occluded,
        minimized: minimized,
        appBackgrounded: appBackgrounded
      )
    }

    /// Computes the canonical `ScenePhase` from orthogonal OS window/app flags.
    public static func derivePhase(
      focused: Bool,
      visible: Bool,
      occluded: Bool,
      minimized: Bool,
      appBackgrounded: Bool
    ) -> ScenePhase {
      if appBackgrounded || minimized || !visible || occluded {
        return .background
      }
      return focused ? .active : .inactive
    }
  }

  /// Lifecycle signal consumed by `ScenePhaseMachine.step(state:sequence:event:)`.
  public enum Event: Sendable, Equatable, Hashable {
    case focusChanged(Bool)
    case visibilityChanged(Bool)
    case occludedChanged(Bool)
    case minimizedChanged(Bool)
    case appBackgroundedChanged(Bool)
    case explicitPhase(ScenePhase)
  }

  /// Edge-triggered effect emitted strictly when `State.currentPhase` changes.
  public enum Effect: Sendable, Equatable, Hashable {
    case phaseChanged(from: ScenePhase, to: ScenePhase)
    case flushStorage
  }

  public static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    let previous = state.currentPhase
    switch event {
    case .focusChanged(let value):
      state.focused = value
    case .visibilityChanged(let value):
      state.visible = value
    case .occludedChanged(let value):
      state.occluded = value
    case .minimizedChanged(let value):
      state.minimized = value
    case .appBackgroundedChanged(let value):
      state.appBackgrounded = value
    case .explicitPhase(let target):
      switch target {
      case .active:
        state.focused = true
        state.visible = true
        state.occluded = false
        state.minimized = false
        state.appBackgrounded = false
      case .inactive:
        state.focused = false
        state.visible = true
        state.occluded = false
        state.minimized = false
        state.appBackgrounded = false
      case .background:
        state.focused = false
        state.visible = false
        state.appBackgrounded = true
      }
    }

    let next = State.derivePhase(
      focused: state.focused,
      visible: state.visible,
      occluded: state.occluded,
      minimized: state.minimized,
      appBackgrounded: state.appBackgrounded
    )
    guard next != previous else {
      return .none
    }
    _ = sequence.next()
    state.currentPhase = next
    if next == .background {
      return .two(.phaseChanged(from: previous, to: next), .flushStorage)
    }
    return .one(.phaseChanged(from: previous, to: next))
  }
}

// MARK: - Host Adapter Lifecycle Integration

extension MobileHostAdapter {
  /// Current derived `ScenePhase` tracked via `ScenePhaseMachine`.
  public var scenePhase: ScenePhase { lock.withLock { $0.scenePhaseState.currentPhase } }

  internal static func stepMobileScenePhase(
    for phase: MobileLifecyclePhase,
    in state: inout InternalState
  ) {
    let target: ScenePhase
    switch phase {
    case .foregroundActive: target = .active
    case .foregroundInactive: target = .inactive
    case .background, .terminated: target = .background
    }
    let effects = ScenePhaseMachine.step(
      state: &state.scenePhaseState,
      sequence: &state.scenePhaseSequence,
      event: .explicitPhase(target)
    )
    effects.forEachEffect { effect in
      if case .phaseChanged(_, let to) = effect {
        state.eventQueue.append(.scenePhaseChange(to))
      }
    }
  }
  internal static func applySyntheticEffects(_ event: HostEvent, to ws: inout WindowState) {
    switch event {
    case .resize(let w, let h) where w.isFinite && h.isFinite && w >= 0.0 && h >= 0.0:
      ws.width = w
      ws.height = h
      ws.needsRedraw = true
    case .scaleChange(let s) where s.isFinite && s > 0.0:
      ws.scaleFactor = WindowConfig.sanitizeScale(s)
      ws.needsRedraw = true
    case .focusChange(let f):
      ws.isFocused = f
    case .themeChange(let t):
      ws.theme = t
      ws.needsRedraw = true
    case .safeAreaChange(let i):
      ws.safeAreaInsets = WindowConfig.sanitizeInsets(i)
      ws.needsRedraw = true
    case .closeRequested:
      ws.hasPendingCloseRequest = true
    default:
      break
    }
  }
}

extension WebHostAdapter {
  /// Current derived `ScenePhase` tracked via `ScenePhaseMachine`.
  public var scenePhase: ScenePhase { lock.withLock { $0.scenePhaseState.currentPhase } }

  internal static func handleWebVisibilityChange(
    _ visible: Bool,
    in state: inout InternalState
  ) {
    state.windowState.isVisible = visible
    if !visible && state.windowState.isFocused {
      state.windowState.isFocused = false
      state.eventQueue.append(.focusChange(false))
    } else if visible {
      state.windowState.needsRedraw = true
    }
    Self.stepWebScenePhase(.visibilityChanged(visible), in: &state)
    if !visible {
      Self.stepWebScenePhase(.focusChanged(false), in: &state)
    }
  }

  internal static func stepWebScenePhase(
    _ event: ScenePhaseMachine.Event,
    in state: inout InternalState
  ) {
    let effects = ScenePhaseMachine.step(
      state: &state.scenePhaseState,
      sequence: &state.scenePhaseSequence,
      event: event
    )
    effects.forEachEffect { effect in
      if case .phaseChanged(_, let to) = effect {
        state.eventQueue.append(.scenePhaseChange(to))
      }
    }
  }
}
