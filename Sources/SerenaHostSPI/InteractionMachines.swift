package import SerenaCore

/// Pure state machine governing pointer click vs drag disambiguation with threshold hysteresis.
package enum DragMachine: StateMachine {
  package static let defaultThreshold: Float = 4.0

  package enum State: Sendable, Equatable {
    case idle
    case armed(nodeID: NodeID, origin: SIMD2<Float>, button: PointerButton)
    case dragging(
      nodeID: NodeID,
      origin: SIMD2<Float>,
      current: SIMD2<Float>,
      delta: SIMD2<Float>,
      button: PointerButton
    )
  }

  package enum Event: Sendable, Equatable {
    case pointerDown(nodeID: NodeID, position: SIMD2<Float>, button: PointerButton = .primary)
    case pointerMove(position: SIMD2<Float>, threshold: Float = DragMachine.defaultThreshold)
    case pointerUp(position: SIMD2<Float>, button: PointerButton = .primary)
    case cancel
  }

  package enum Effect: Sendable, Equatable {
    case began(nodeID: NodeID, origin: SIMD2<Float>, current: SIMD2<Float>, delta: SIMD2<Float>)
    case moved(nodeID: NodeID, origin: SIMD2<Float>, current: SIMD2<Float>, delta: SIMD2<Float>)
    case ended(
      nodeID: NodeID,
      origin: SIMD2<Float>,
      final: SIMD2<Float>,
      totalDelta: SIMD2<Float>
    )
    case clicked(nodeID: NodeID, position: SIMD2<Float>, button: PointerButton)
    case cancelled(nodeID: NodeID, origin: SIMD2<Float>)
  }

  package static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.idle, .pointerDown(let nodeID, let position, let button)):
      guard position.x.isFinite && position.y.isFinite else { return .none }
      _ = sequence.next()
      state = .armed(nodeID: nodeID, origin: position, button: button)
      return .none

    case (.armed(let nodeID, let origin, let button), .pointerMove(let position, let threshold)):
      return stepArmedMove(
        nodeID: nodeID,
        origin: origin,
        button: button,
        position: position,
        threshold: threshold,
        state: &state
      )

    case (
      .dragging(let nodeID, let origin, let previous, _, let button),
      .pointerMove(let position, _)
    ):
      guard position.x.isFinite && position.y.isFinite else { return .none }
      let stepDelta = SIMD2(
        Float(Double(position.x) - Double(previous.x)),
        Float(Double(position.y) - Double(previous.y))
      )
      guard stepDelta.x.isFinite && stepDelta.y.isFinite else { return .none }
      state = .dragging(
        nodeID: nodeID,
        origin: origin,
        current: position,
        delta: stepDelta,
        button: button
      )
      return .one(.moved(nodeID: nodeID, origin: origin, current: position, delta: stepDelta))

    case (.armed(let nodeID, let origin, let armedButton), .pointerUp(let position, let button)):
      guard button == armedButton else { return .none }
      let finalPosition = (position.x.isFinite && position.y.isFinite) ? position : origin
      _ = sequence.next()
      state = .idle
      return .one(.clicked(nodeID: nodeID, position: finalPosition, button: button))

    case (
      .dragging(let nodeID, let origin, let current, _, let draggingButton),
      .pointerUp(let position, let button)
    ):
      guard button == draggingButton else { return .none }
      return finishDrag(
        nodeID: nodeID,
        origin: origin,
        current: current,
        position: position,
        state: &state,
        sequence: &sequence
      )

    case (.armed(let nodeID, let origin, _), .cancel),
      (.dragging(let nodeID, let origin, _, _, _), .cancel):
      _ = sequence.next()
      state = .idle
      return .one(.cancelled(nodeID: nodeID, origin: origin))

    default:
      return .none
    }
  }

  private static func finishDrag(
    nodeID: NodeID,
    origin: SIMD2<Float>,
    current: SIMD2<Float>,
    position: SIMD2<Float>,
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    let candidate = (position.x.isFinite && position.y.isFinite) ? position : current
    let rawDelta = SIMD2(
      Float(Double(candidate.x) - Double(origin.x)),
      Float(Double(candidate.y) - Double(origin.y))
    )
    let finalPosition = (rawDelta.x.isFinite && rawDelta.y.isFinite) ? candidate : current
    let safeDelta = SIMD2(
      Float(Double(finalPosition.x) - Double(origin.x)),
      Float(Double(finalPosition.y) - Double(origin.y))
    )
    let totalDelta = SIMD2(
      safeDelta.x.isFinite ? safeDelta.x : 0.0,
      safeDelta.y.isFinite ? safeDelta.y : 0.0
    )
    _ = sequence.next()
    state = .idle
    return .one(
      .ended(nodeID: nodeID, origin: origin, final: finalPosition, totalDelta: totalDelta)
    )
  }

  private static func stepArmedMove(
    nodeID: NodeID,
    origin: SIMD2<Float>,
    button: PointerButton,
    position: SIMD2<Float>,
    threshold: Float,
    state: inout State
  ) -> Effects<Effect> {
    guard position.x.isFinite && position.y.isFinite else { return .none }
    let safeThreshold =
      threshold.isFinite ? Double(max(threshold, 0.0)) : Double(Self.defaultThreshold)
    let dx = Double(position.x) - Double(origin.x)
    let dy = Double(position.y) - Double(origin.y)
    let distanceSquared = dx * dx + dy * dy
    let thresholdSquared = safeThreshold * safeThreshold
    guard distanceSquared.isFinite && thresholdSquared.isFinite else { return .none }
    let crossed =
      safeThreshold == 0.0
      ? distanceSquared > 0.0
      : distanceSquared >= thresholdSquared
    guard crossed else { return .none }
    let total = SIMD2(Float(dx), Float(dy))
    guard total.x.isFinite && total.y.isFinite else { return .none }
    state = .dragging(
      nodeID: nodeID,
      origin: origin,
      current: position,
      delta: total,
      button: button
    )
    return .one(.began(nodeID: nodeID, origin: origin, current: position, delta: total))
  }
}
