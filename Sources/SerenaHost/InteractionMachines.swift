public import SerenaCore
public import SerenaRuntime

/// Pure, `Attempt`-fenced state machine governing hover tooltip and menu intent delays.
public enum HoverDelayMachine: StateMachine {
  public enum State: Sendable, Equatable {
    case idle
    case pending(nodeID: NodeID, attempt: Attempt, due: Double)
    case active(nodeID: NodeID)
  }

  public enum Event: Sendable, Equatable {
    case enter(nodeID: NodeID, now: Double, delay: Double)
    case leave(nodeID: NodeID? = nil)
    case due(attempt: Attempt, now: Double)
    case cancel
  }

  public enum Effect: Sendable, Equatable {
    case scheduleTimer(attempt: Attempt, due: Double)
    case cancelTimer(attempt: Attempt)
    case activate(nodeID: NodeID)
    case deactivate(nodeID: NodeID)
  }

  public static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.idle, .enter(let nodeID, let now, let delay)):
      return beginHover(
        nodeID: nodeID,
        now: now,
        delay: delay,
        teardown: nil,
        state: &state,
        sequence: &sequence
      )

    case (.pending(let current, let oldAttempt, _), .enter(let next, let now, let delay)):
      guard current != next else { return .none }
      return beginHover(
        nodeID: next,
        now: now,
        delay: delay,
        teardown: .cancelTimer(attempt: oldAttempt),
        state: &state,
        sequence: &sequence
      )

    case (.active(let current), .enter(let next, let now, let delay)):
      guard current != next else { return .none }
      return beginHover(
        nodeID: next,
        now: now,
        delay: delay,
        teardown: .deactivate(nodeID: current),
        state: &state,
        sequence: &sequence
      )

    case (.pending(let nodeID, let expected, let due), .due(let got, let now)):
      guard got == expected && now.isFinite && now >= due else { return .none }
      state = .active(nodeID: nodeID)
      return .one(.activate(nodeID: nodeID))

    case (.pending(let current, let attempt, _), .leave(let leaving)):
      guard leaving == nil || leaving == current else { return .none }
      _ = sequence.next()
      state = .idle
      return .one(.cancelTimer(attempt: attempt))

    case (.active(let current), .leave(let leaving)):
      guard leaving == nil || leaving == current else { return .none }
      state = .idle
      return .one(.deactivate(nodeID: current))

    case (.pending(_, let attempt, _), .cancel):
      _ = sequence.next()
      state = .idle
      return .one(.cancelTimer(attempt: attempt))

    case (.active(let current), .cancel):
      state = .idle
      return .one(.deactivate(nodeID: current))

    default:
      return .none
    }
  }

  private static func beginHover(
    nodeID: NodeID,
    now: Double,
    delay: Double,
    teardown: Effect?,
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    guard now.isFinite && delay.isFinite else { return .none }
    let safeDelay = max(delay, 0.0)
    let due = now + safeDelay
    guard due.isFinite else { return .none }
    var effects: Effects<Effect> = .none
    if let teardown {
      effects.append(teardown)
    }
    if safeDelay == 0.0 {
      _ = sequence.next()
      state = .active(nodeID: nodeID)
      effects.append(.activate(nodeID: nodeID))
      return effects
    }
    let attempt = sequence.next()
    state = .pending(nodeID: nodeID, attempt: attempt, due: due)
    effects.append(.scheduleTimer(attempt: attempt, due: due))
    return effects
  }
}

/// Target of a key or stepper-button auto-repeat sequence.
@frozen
public enum PressRepeatTarget: BitwiseCopyable, Sendable, Equatable, Hashable {
  case node(NodeID)
  case key(KeyCode)
}

/// Pure, `Attempt`-fenced state machine governing key and stepper-button auto-repeat.
public enum PressRepeatMachine: StateMachine {
  public static let defaultInitialDelay: Double = 0.4
  public static let defaultRepeatInterval: Double = 0.05

  public enum State: Sendable, Equatable {
    case idle
    case initialDelay(target: PressRepeatTarget, attempt: Attempt, due: Double)
    case repeating(target: PressRepeatTarget, attempt: Attempt, nextDue: Double)
  }

  public enum Event: Sendable, Equatable {
    case press(
      target: PressRepeatTarget,
      now: Double,
      initialDelay: Double = PressRepeatMachine.defaultInitialDelay
    )
    case tick(
      attempt: Attempt,
      now: Double,
      repeatInterval: Double = PressRepeatMachine.defaultRepeatInterval
    )
    case release(target: PressRepeatTarget? = nil)
    case cancel
  }

  public enum Effect: Sendable, Equatable {
    case trigger(target: PressRepeatTarget, isRepeat: Bool)
    case scheduleTimer(attempt: Attempt, due: Double)
    case cancelTimer(attempt: Attempt)
  }

  public static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.idle, .press(let target, let now, let initialDelay)):
      return startPress(
        target: target,
        now: now,
        initialDelay: initialDelay,
        cancelling: nil,
        state: &state,
        sequence: &sequence
      )

    case (
      .initialDelay(let current, let oldAttempt, _),
      .press(let next, let now, let initialDelay)
    ),
      (
        .repeating(let current, let oldAttempt, _),
        .press(let next, let now, let initialDelay)
      ):
      guard current != next else { return .none }
      return startPress(
        target: next,
        now: now,
        initialDelay: initialDelay,
        cancelling: oldAttempt,
        state: &state,
        sequence: &sequence
      )

    case (.initialDelay(let target, let expected, let due), .tick(let got, let now, let interval)),
      (.repeating(let target, let expected, let due), .tick(let got, let now, let interval)):
      guard got == expected && now.isFinite && interval.isFinite && now >= due else {
        return .none
      }
      let safeInterval = interval > 0.0 ? interval : Self.defaultRepeatInterval
      let nextDue = now + safeInterval
      guard nextDue.isFinite && nextDue > now else { return .none }
      let nextAttempt = sequence.next()
      state = .repeating(target: target, attempt: nextAttempt, nextDue: nextDue)
      return .two(
        .trigger(target: target, isRepeat: true),
        .scheduleTimer(attempt: nextAttempt, due: nextDue)
      )

    case (.initialDelay(let current, let attempt, _), .release(let target)),
      (.repeating(let current, let attempt, _), .release(let target)):
      guard target == nil || target == current else { return .none }
      _ = sequence.next()
      state = .idle
      return .one(.cancelTimer(attempt: attempt))

    case (.initialDelay(_, let attempt, _), .cancel),
      (.repeating(_, let attempt, _), .cancel):
      _ = sequence.next()
      state = .idle
      return .one(.cancelTimer(attempt: attempt))

    default:
      return .none
    }
  }

  private static func startPress(
    target: PressRepeatTarget,
    now: Double,
    initialDelay: Double,
    cancelling oldAttempt: Attempt?,
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    guard now.isFinite && initialDelay.isFinite else { return .none }
    let safeDelay = max(initialDelay, 0.0)
    let due = now + safeDelay
    guard due.isFinite else { return .none }
    let attempt = sequence.next()
    state = .initialDelay(target: target, attempt: attempt, due: due)
    var effects: Effects<Effect> = .none
    if let oldAttempt {
      effects.append(.cancelTimer(attempt: oldAttempt))
    }
    effects.append(.trigger(target: target, isRepeat: false))
    effects.append(.scheduleTimer(attempt: attempt, due: due))
    return effects
  }
}

/// Pure state machine governing pointer click vs drag disambiguation with threshold hysteresis.
public enum DragMachine: StateMachine {
  public static let defaultThreshold: Float = 4.0

  public enum State: Sendable, Equatable {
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

  public enum Event: Sendable, Equatable {
    case pointerDown(nodeID: NodeID, position: SIMD2<Float>, button: PointerButton = .primary)
    case pointerMove(position: SIMD2<Float>, threshold: Float = DragMachine.defaultThreshold)
    case pointerUp(position: SIMD2<Float>, button: PointerButton = .primary)
    case cancel
  }

  public enum Effect: Sendable, Equatable {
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

  public static func step(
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

/// Pure, `Attempt`-fenced state machine governing non-activating overlay show/hide presence.
public enum OverlayPresenceMachine: StateMachine {
  public enum State: Sendable, Equatable {
    case hidden
    case entering(attempt: Attempt)
    case visible
    case exiting(attempt: Attempt, due: Double)
  }

  public enum Event: Sendable, Equatable {
    case show
    case enterCompleted(attempt: Attempt)
    case hide(now: Double, exitDuration: Double)
    case exitCompleted(attempt: Attempt, now: Double)
    case dismissImmediately
  }

  public enum Effect: Sendable, Equatable {
    case mountOverlay
    case startEnterAnimation(attempt: Attempt)
    case startExitAnimation(attempt: Attempt, due: Double)
    case cancelAnimation(attempt: Attempt)
    case unmountOverlay
  }

  public static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.hidden, .show):
      let attempt = sequence.next()
      state = .entering(attempt: attempt)
      return .two(.mountOverlay, .startEnterAnimation(attempt: attempt))

    case (.exiting(let oldAttempt, _), .show):
      let attempt = sequence.next()
      state = .entering(attempt: attempt)
      return .two(.cancelAnimation(attempt: oldAttempt), .startEnterAnimation(attempt: attempt))

    case (.entering(let expected), .enterCompleted(let got)):
      guard got == expected else { return .none }
      state = .visible
      return .none

    case (.entering(let oldAttempt), .hide(let now, let exitDuration)):
      return beginExit(
        now: now,
        exitDuration: exitDuration,
        cancelling: oldAttempt,
        state: &state,
        sequence: &sequence
      )

    case (.visible, .hide(let now, let exitDuration)):
      return beginExit(
        now: now,
        exitDuration: exitDuration,
        cancelling: nil,
        state: &state,
        sequence: &sequence
      )

    case (.exiting(let expected, let due), .exitCompleted(let got, let now)):
      guard got == expected && now.isFinite && now >= due else { return .none }
      state = .hidden
      return .one(.unmountOverlay)

    case (.entering(let attempt), .dismissImmediately),
      (.exiting(let attempt, _), .dismissImmediately):
      _ = sequence.next()
      state = .hidden
      return .two(.cancelAnimation(attempt: attempt), .unmountOverlay)

    case (.visible, .dismissImmediately):
      _ = sequence.next()
      state = .hidden
      return .one(.unmountOverlay)

    default:
      return .none
    }
  }

  private static func beginExit(
    now: Double,
    exitDuration: Double,
    cancelling oldAttempt: Attempt?,
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    guard now.isFinite && exitDuration.isFinite else { return .none }
    let safeDuration = max(exitDuration, 0.0)
    let due = now + safeDuration
    guard due.isFinite else { return .none }
    var effects: Effects<Effect> = .none
    if let oldAttempt {
      effects.append(.cancelAnimation(attempt: oldAttempt))
    }
    if safeDuration == 0.0 {
      _ = sequence.next()
      state = .hidden
      effects.append(.unmountOverlay)
      return effects
    }
    let attempt = sequence.next()
    state = .exiting(attempt: attempt, due: due)
    effects.append(.startExitAnimation(attempt: attempt, due: due))
    return effects
  }
}
