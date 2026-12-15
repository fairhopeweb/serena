internal import SerenaCore

/// Magnification and rotation recognize independently. Both accumulate deltas below threshold,
/// retain the first location, and return to idle on end or cancellation for host reuse.
internal enum ContinuousGestureState<Value: Sendable>: Sendable {
  case idle
  case tracking(Value, start: SIMD2<Float>)
  case recognized(Value, start: SIMD2<Float>)

  var hasRecognized: Bool {
    if case .recognized = self { return true }
    return false
  }

  func sample(initial: Value, position: SIMD2<Float>) -> (Value, SIMD2<Float>) {
    switch self {
    case .idle: (initial, position)
    case .tracking(let value, let start), .recognized(let value, let start): (value, start)
    }
  }

  mutating func advance(
    phase: GestureInputPhase, total: Value, start: SIMD2<Float>, meetsThreshold: Bool,
    value: @autoclosure () -> any Sendable
  ) -> Effects<GestureTransition> {
    switch phase {
    case .cancelled:
      self = .idle
      return .one(.cancelled)
    case .ended:
      let recognized = hasRecognized || meetsThreshold
      self = .idle
      return .one(recognized ? .ended(value()) : .failed)
    case .began, .changed:
      self =
        hasRecognized || meetsThreshold
        ? .recognized(total, start: start)
        : .tracking(total, start: start)
      return meetsThreshold ? .one(.changed(value())) : .none
    }
  }
}

internal enum MagnifyGestureMachine: PureStateMachine {
  struct Event: Sendable {
    let input: GestureInput
    let minimumScaleDelta: Float
  }

  static func step(
    state: inout ContinuousGestureState<Float>, event: Event
  ) -> Effects<GestureTransition> {
    guard case .magnify(let delta, let position, let phase, let time) = event.input else {
      return .none
    }
    if phase == .began { state = .idle }
    let (previous, start) = state.sample(initial: 1, position: position)
    let product = previous * (1 + delta)
    let scale = product.isFinite ? max(product, 0.01) : previous
    return state.advance(
      phase: phase, total: scale, start: start,
      meetsThreshold: abs(scale - 1) >= event.minimumScaleDelta,
      value: MagnifyGesture.Value(
        time: time, magnification: scale, velocity: delta, startLocation: start
      )
    )
  }
}

internal enum RotateGestureMachine: PureStateMachine {
  struct Event: Sendable {
    let input: GestureInput
    let minimumAngleRadians: Double
  }

  static func step(
    state: inout ContinuousGestureState<Angle>, event: Event
  ) -> Effects<GestureTransition> {
    guard case .rotate(let delta, let position, let phase, let time) = event.input else {
      return .none
    }
    let (previous, start) = state.sample(initial: .zero, position: position)
    let rotation = previous + delta
    return state.advance(
      phase: phase, total: rotation, start: start,
      meetsThreshold: abs(rotation.radians) >= event.minimumAngleRadians,
      value: RotateGesture.Value(
        time: time, rotation: rotation, velocity: delta, startLocation: start
      )
    )
  }
}
