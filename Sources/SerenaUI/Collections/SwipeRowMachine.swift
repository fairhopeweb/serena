internal import SerenaCore
internal import SerenaHostSPI

/// One gesture owns a row at a time. Cancellation restores the settled offset, while a successful
/// snap coordinates sibling rows before any primary action runs.
internal enum SwipeRowMachine: PureStateMachine {
  struct State: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
      case idle
      case armed(start: Float)
      case dragging(start: Float, offset: Float)
      case scrolling(offset: Float)
    }

    var phase: Phase = .idle
    var settledOffset: Float = 0

    var offsetX: Float {
      switch phase {
      case .idle, .armed: settledOffset
      case .dragging(_, let offset), .scrolling(let offset): offset
      }
    }

    var isRevealed: Bool { settledOffset != 0 }

    var isTracking: Bool {
      switch phase {
      case .dragging, .scrolling: true
      case .idle, .armed: false
      }
    }
  }

  struct Configuration: Sendable {
    let edge: HorizontalEdge
    let width: Float
    let canPerformPrimary: Bool

    var direction: Float { edge == .trailing ? -1 : 1 }
    var revealOffset: Float { 96 * direction }

    func clamped(_ offset: Float) -> Float {
      let maxTravel = max(width * 0.85, abs(revealOffset) * 2)
      return min(max(offset * direction, 0), maxTravel) * direction
    }
  }

  enum Event: Sendable {
    case pointer(PointerEvent, Configuration)
    case scroll(ScrollEvent, Configuration)
    case close
  }

  enum Effect: Sendable, Equatable {
    case consume
    case claimOpen
    case closeIfOpen
    case performPrimary
  }

  static func step(state: inout State, event: Event) -> Effects<Effect> {
    switch event {
    case .pointer(let pointer, let config):
      return handlePointer(pointer, config: config, state: &state)
    case .scroll(let scroll, let config):
      return handleScroll(scroll, config: config, state: &state)
    case .close:
      state = State()
      return .none
    }
  }

  private static func handlePointer(
    _ event: PointerEvent, config: Configuration, state: inout State
  ) -> Effects<Effect> {
    let x = event.position.x
    guard x.isFinite else { return .none }
    switch event.phase {
    case .down:
      state.phase = .armed(start: x)
      return .none
    case .moved:
      let start: Float
      switch state.phase {
      case .armed(let origin):
        let dx = x - origin
        guard abs(dx) >= 4, state.isRevealed || dx * config.direction > 0 else { return .none }
        start = origin
      case .dragging(let origin, _): start = origin
      case .idle, .scrolling: return .none
      }
      let offset = state.settledOffset + (x - start)
      guard offset.isFinite else { return .none }
      state.phase = .dragging(start: start, offset: config.clamped(offset))
      return .one(.consume)
    case .up, .cancelled:
      switch state.phase {
      case .armed:
        state.phase = .idle
        return .none
      case .dragging(let start, _):
        state.phase = .idle
        guard event.phase == .up else { return .one(.consume) }
        return snap(state.settledOffset + (x - start), config: config, state: &state)
      case .idle, .scrolling:
        return .none
      }
    case .entered, .exited:
      return .none
    }
  }

  private static func handleScroll(
    _ event: ScrollEvent, config: Configuration, state: inout State
  ) -> Effects<Effect> {
    let delta = event.delta
    guard delta.x.isFinite, delta.y.isFinite, event.position.x.isFinite else { return .none }
    let scrolling: Bool
    if case .scrolling = state.phase { scrolling = true } else { scrolling = false }
    let matches =
      scrolling || state.isRevealed || abs(state.offsetX) > 0.5
      || -delta.x * config.direction > 0
    let horizontal = abs(delta.x) > abs(delta.y)
    let offset = state.offsetX - delta.x
    switch event.phase {
    case .began, .mayBegin:
      guard matches, horizontal || state.isRevealed else { return .none }
    case .changed:
      guard matches, scrolling || horizontal else { return .none }
    case .discrete:
      guard matches, horizontal else { return .none }
      return snap(offset, config: config, state: &state)
    case .ended:
      guard scrolling else { return .none }
      return snap(offset, config: config, state: &state)
    case .cancelled:
      guard scrolling else { return .none }
      state.phase = .idle
      return .one(.consume)
    case .momentum:
      return scrolling ? .one(.consume) : .none
    }
    state.phase = .scrolling(offset: config.clamped(offset))
    return .one(.consume)
  }

  private static func snap(
    _ offset: Float, config: Configuration, state: inout State
  ) -> Effects<Effect> {
    state.phase = .idle
    guard offset.isFinite else { return .one(.consume) }
    let travel = offset * config.direction
    if config.canPerformPrimary && travel >= max(config.width * 0.55, 140) {
      state.settledOffset = 0
      return .two(.closeIfOpen, .performPrimary)
    }
    if travel >= 44 {
      state.settledOffset = config.revealOffset
      return .one(.claimOpen)
    }
    state.settledOffset = 0
    return .one(.closeIfOpen)
  }
}
