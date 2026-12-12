package import SerenaCore

/// Explicit state machine coalescing OS focus, visibility, occlusion, minimization, and
/// application foreground/background signals into exact edge-triggered `ScenePhase` transitions.
package enum ScenePhaseMachine: StateMachine {
  /// Tracked OS window and application lifecycle flags along with the derived `currentPhase`.
  package struct State: Sendable, Equatable, Hashable {
    package var focused: Bool
    package var visible: Bool
    package var occluded: Bool
    package var minimized: Bool
    package var appBackgrounded: Bool
    package var currentPhase: ScenePhase

    package init(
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
    package static func derivePhase(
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
  package enum Event: Sendable, Equatable, Hashable {
    case focusChanged(Bool)
    case visibilityChanged(Bool)
    case occludedChanged(Bool)
    case minimizedChanged(Bool)
    case appBackgroundedChanged(Bool)
    case explicitPhase(ScenePhase)
  }

  /// Edge-triggered effect emitted strictly when `State.currentPhase` changes.
  package enum Effect: Sendable, Equatable, Hashable {
    case phaseChanged(from: ScenePhase, to: ScenePhase)
    case flushStorage
  }

  package static func step(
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
