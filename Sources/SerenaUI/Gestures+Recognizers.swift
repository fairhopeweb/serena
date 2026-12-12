internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout

// MARK: - Recognizer Input & Output

internal enum GestureInput: Sendable {
  case pointer(PointerEvent, nodeRect: LayoutRect, hitNode: Bool)
  case tick(timestamp: Double, position: SIMD2<Float>, nodeRect: LayoutRect)
  case magnify(delta: Float, position: SIMD2<Float>, phase: GestureInputPhase, timestamp: Double)
  case rotate(delta: Angle, position: SIMD2<Float>, phase: GestureInputPhase, timestamp: Double)
}

internal enum GestureTransition: Sendable {
  case none
  case changed(any Sendable)
  case ended(any Sendable)
  case failed
  case cancelled
}

@AppActor
internal protocol AnyGestureRecognizer: AnyObject {
  var isTerminal: Bool { get }
  var hasRecognized: Bool { get }
  func handle(_ input: GestureInput, spaceOrigin: (CoordinateSpace) -> SIMD2<Float>)
    -> GestureTransition
  func reset()
  func adoptInFlightState(from previous: any AnyGestureRecognizer)
}

extension AnyGestureRecognizer {
  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {}
}

extension Effects where Effect == GestureTransition {
  fileprivate var transition: GestureTransition {
    switch self {
    case .none: .none
    case .one(let transition): transition
    default: preconditionFailure("A recognizer emits at most one transition per input")
    }
  }
}

// MARK: - Recognizer Adapters

@AppActor
internal final class TapGestureRecognizer: AnyGestureRecognizer {
  private let requiredCount: Int
  private var machine = StateMachineRunner<TapGestureMachine>(initialState: .idle)
  var isTerminal: Bool { machine.state.isTerminal }
  var hasRecognized: Bool { machine.state == .ended }

  init(count: Int) {
    requiredCount = max(count, 1)
  }

  func handle(
    _ input: GestureInput, spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    machine.send(.init(input: input, requiredCount: requiredCount)).transition
  }

  func reset() { machine = .init(initialState: .idle) }

  func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? TapGestureRecognizer,
      prev.requiredCount == requiredCount, !prev.isTerminal
    else { return }
    machine = prev.machine
  }
}

@AppActor
internal final class LongPressGestureRecognizer: AnyGestureRecognizer {
  private let minimumDuration: Double
  private let maximumDistanceSquared: Float
  private var machine = StateMachineRunner<LongPressGestureMachine>(initialState: .idle)
  var isTerminal: Bool { machine.state.isTerminal }
  var hasRecognized: Bool { machine.state == .ended }

  init(minimumDuration: Double, maximumDistance: Float) {
    self.minimumDuration = minimumDuration
    maximumDistanceSquared = maximumDistance * maximumDistance
  }

  func handle(
    _ input: GestureInput, spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    machine.send(
      .init(
        input: input, minimumDuration: minimumDuration,
        maximumDistanceSquared: maximumDistanceSquared
      )
    ).transition
  }

  func reset() { machine = .init(initialState: .idle) }

  func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? LongPressGestureRecognizer,
      case .pressing = prev.machine.state
    else { return }
    machine = prev.machine
  }
}

@AppActor
internal final class DragGestureRecognizer: AnyGestureRecognizer {
  private let minimumDistanceSquared: Float
  private let coordinateSpace: CoordinateSpace
  private var machine = StateMachineRunner<DragGestureMachine>(initialState: .init())
  var isTerminal: Bool { machine.state.isTerminal }
  var hasRecognized: Bool { machine.state.hasRecognized }

  init(minimumDistance: Float, coordinateSpace: CoordinateSpace) {
    minimumDistanceSquared = minimumDistance * minimumDistance
    self.coordinateSpace = coordinateSpace
  }

  func handle(
    _ input: GestureInput, spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    guard !isTerminal, case .pointer(let pointer, let rect, _) = input else { return .none }
    let origin: SIMD2<Float> =
      switch coordinateSpace.backing {
      case .global: .zero
      case .local: SIMD2(rect.x, rect.y)
      case .named: spaceOrigin(coordinateSpace)
      }
    return machine.send(
      .init(pointer: pointer, minimumDistanceSquared: minimumDistanceSquared, origin: origin)
    ).transition
  }

  func reset() { machine = .init(initialState: .init()) }

  func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? DragGestureRecognizer, !prev.isTerminal else { return }
    machine = prev.machine
  }
}

@AppActor
internal final class MagnifyGestureRecognizer: AnyGestureRecognizer {
  private let minimumScaleDelta: Float
  private var machine = StateMachineRunner<MagnifyGestureMachine>(initialState: .idle)
  var isTerminal: Bool { false }
  var hasRecognized: Bool { machine.state.hasRecognized }

  init(minimumScaleDelta: Float) {
    self.minimumScaleDelta = minimumScaleDelta
  }

  func handle(
    _ input: GestureInput, spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    machine.send(.init(input: input, minimumScaleDelta: minimumScaleDelta)).transition
  }

  func reset() { machine = .init(initialState: .idle) }

  func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? MagnifyGestureRecognizer else { return }
    machine = prev.machine
  }
}

@AppActor
internal final class RotateGestureRecognizer: AnyGestureRecognizer {
  private let minimumAngleRadians: Double
  private var machine = StateMachineRunner<RotateGestureMachine>(initialState: .idle)
  var isTerminal: Bool { false }
  var hasRecognized: Bool { machine.state.hasRecognized }

  init(minimumAngleDelta: Angle) {
    minimumAngleRadians = abs(minimumAngleDelta.radians)
  }

  func handle(
    _ input: GestureInput, spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    machine.send(.init(input: input, minimumAngleRadians: minimumAngleRadians)).transition
  }

  func reset() { machine = .init(initialState: .idle) }

  func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? RotateGestureRecognizer else { return }
    machine = prev.machine
  }
}
