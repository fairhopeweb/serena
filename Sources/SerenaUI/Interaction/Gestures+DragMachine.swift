internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaMotion

internal enum DragGestureMachine: PureStateMachine {
  struct State: Sendable {
    enum Phase: Sendable {
      case idle
      case armed(start: SIMD2<Float>)
      case dragging(start: SIMD2<Float>)
      case finished(recognized: Bool)
    }

    var phase: Phase = .idle
    var tracker = VelocityTracker()

    var isTerminal: Bool {
      if case .finished = phase { return true }
      return false
    }

    var hasRecognized: Bool {
      switch phase {
      case .dragging, .finished(true): true
      default: false
      }
    }
  }

  struct Event: Sendable {
    let pointer: PointerEvent
    let minimumDistanceSquared: Float
    let origin: SIMD2<Float>
  }

  static func step(state: inout State, event: Event) -> Effects<GestureTransition> {
    guard !state.isTerminal else { return .none }
    let pointer = event.pointer
    switch pointer.phase {
    case .down:
      guard (pointer.button ?? .primary) == .primary else {
        state.phase = .finished(recognized: false)
        return .one(.failed)
      }
      state.tracker.reset()
      state.phase = .armed(start: pointer.position)
    case .moved, .up:
      break
    case .cancelled:
      state.phase = .finished(recognized: state.hasRecognized)
      state.tracker.reset()
      return .one(.cancelled)
    case .entered, .exited:
      return .none
    }

    let start: SIMD2<Float>
    switch state.phase {
    case .armed(let position), .dragging(let position): start = position
    case .idle, .finished: return .none
    }
    state.tracker.addSample(position: SIMD2<Double>(pointer.position), at: pointer.timestamp)
    let delta = pointer.position - start
    guard
      state.hasRecognized || delta.x * delta.x + delta.y * delta.y >= event.minimumDistanceSquared
    else {
      guard pointer.phase == .up else { return .none }
      state.phase = .finished(recognized: false)
      return .one(.failed)
    }
    let velocity = SIMD2<Float>(state.tracker.velocity(at: pointer.timestamp))
    let location = pointer.position - event.origin
    let predicted = SIMD2<Float>(
      Float(DecayCurve.fast.project(from: Double(location.x), velocity: Double(velocity.x))),
      Float(DecayCurve.fast.project(from: Double(location.y), velocity: Double(velocity.y)))
    )
    let value = DragGesture.Value(
      time: pointer.timestamp, location: location, startLocation: start - event.origin,
      velocity: velocity, predictedEndLocation: predicted
    )
    if pointer.phase == .up {
      state.phase = .finished(recognized: true)
      return .one(.ended(value))
    }
    state.phase = .dragging(start: start)
    return .one(.changed(value))
  }
}
