internal import SerenaCore
internal import SerenaHostSPI

internal enum TapGestureMachine: PureStateMachine {
  private static let interval = 0.45
  private static let maximumDistanceSquared: Float = 144

  enum State: Sendable, Equatable {
    case idle
    case pressing(start: SIMD2<Float>, completed: Int)
    case waiting(completed: Int, lastRelease: Double)
    case failed
    case ended

    var isTerminal: Bool { self == .failed || self == .ended }
  }

  struct Event: Sendable {
    let input: GestureInput
    let requiredCount: Int
  }

  static func step(state: inout State, event: Event) -> Effects<GestureTransition> {
    guard !state.isTerminal else { return .none }
    if case .tick(let time, _, _) = event.input,
      case .waiting(_, let lastRelease) = state, time - lastRelease > interval
    {
      state = .failed
      return .one(.failed)
    }
    guard case .pointer(let pointer, _, let hitNode) = event.input else { return .none }
    let primary = (pointer.button ?? .primary) == .primary
    switch pointer.phase {
    case .down:
      guard primary else {
        state = .failed
        return .one(.failed)
      }
      var completed = 0
      if case .waiting(let count, let time) = state,
        pointer.timestamp >= time, pointer.timestamp - time <= interval
      {
        completed = count
      }
      state = .pressing(start: pointer.position, completed: completed)
    case .moved, .up:
      guard case .pressing(let start, let completed) = state,
        pointer.phase == .moved || primary
      else { return .none }
      let delta = pointer.position - start
      guard delta.x * delta.x + delta.y * delta.y <= maximumDistanceSquared,
        pointer.phase == .moved || hitNode
      else {
        state = .failed
        return .one(.failed)
      }
      guard pointer.phase == .up else { return .none }
      if completed + 1 >= event.requiredCount {
        state = .ended
        return .one(.ended(()))
      }
      state = .waiting(completed: completed + 1, lastRelease: pointer.timestamp)
    case .cancelled:
      state = .failed
      return .one(.cancelled)
    case .entered, .exited:
      break
    }
    return .none
  }
}

internal enum LongPressGestureMachine: PureStateMachine {
  enum State: Sendable, Equatable {
    case idle
    case pressing(start: SIMD2<Float>, time: Double)
    case failed
    case ended

    var isTerminal: Bool { self == .failed || self == .ended }
  }

  struct Event: Sendable {
    let input: GestureInput
    let minimumDuration: Double
    let maximumDistanceSquared: Float
  }

  static func step(state: inout State, event: Event) -> Effects<GestureTransition> {
    guard !state.isTerminal else { return .none }
    let position: SIMD2<Float>
    let timestamp: Double
    let released: Bool
    switch event.input {
    case .pointer(let pointer, _, _):
      position = pointer.position
      timestamp = pointer.timestamp
      released = pointer.phase == .up
      switch pointer.phase {
      case .down:
        guard (pointer.button ?? .primary) == .primary else {
          state = .failed
          return .one(.failed)
        }
        state = .pressing(start: position, time: timestamp)
      case .moved, .up:
        break
      case .cancelled:
        state = .failed
        return .one(.cancelled)
      case .entered, .exited:
        return .none
      }
    case .tick(let time, let point, _):
      position = point
      timestamp = time
      released = false
    case .magnify, .rotate:
      return .none
    }
    guard case .pressing(let start, let time) = state else { return .none }
    let delta = position - start
    if delta.x * delta.x + delta.y * delta.y <= event.maximumDistanceSquared {
      if timestamp - time >= event.minimumDuration {
        state = .ended
        return .one(.ended(true))
      }
      if !released { return .none }
    }
    state = .failed
    return .one(.failed)
  }
}
