import SerenaCore
import SerenaMotion

extension ScrollInteractionMachine {
  internal static func stepFallback(
    state: inout State,
    sequence: inout AttemptSequence,
    delta: SIMD2<Double>,
    phase: ScrollGesturePhase,
    timestamp: Double,
    hasAttachedSurface: Bool,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    switch phase {
    case .mayBegin:
      return stepFallbackMayBegin(
        state: &state, sequence: &sequence, timestamp: timestamp, physics: physics
      )
    case .began:
      return stepFallbackBegan(
        state: &state, sequence: &sequence, delta: delta, timestamp: timestamp, physics: physics
      )
    case .changed, .momentum:
      return stepFallbackChange(
        state: &state, sequence: &sequence, delta: delta, timestamp: timestamp, physics: physics
      )
    case .ended, .cancelled:
      return stepFallbackEnd(
        state: &state, sequence: &sequence, cancelled: phase == .cancelled,
        timestamp: timestamp, physics: physics
      )
    case .discrete:
      return stepDiscrete(
        state: &state, sequence: &sequence, delta: delta, timestamp: timestamp,
        hasAttachedSurface: hasAttachedSurface, physics: physics
      )
    }
  }

  private static func stepFallbackMayBegin(
    state: inout State,
    sequence: inout AttemptSequence,
    timestamp: Double,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    let hadAnim = state.springTarget != nil
    let wasActive = physics.isAnimating || physics.isOverscrolled || hadAnim
    var effects = Effects<Effect>.none
    if physics.isOverscrolled {
      effects.append(.beginDrag)
    } else if physics.isAnimating || hadAnim {
      effects.append(.endDrag(velocity: .zero))
    }
    let enteredDrag =
      physics.isOverscrolled || (physics.isCurrentlyDragging && !physics.isAnimating && !hadAnim)
    state.velocityRing.reset()
    state.pendingEndTimestamp = nil
    state.phase = .mayBegin(
      source: .explicitFallback, enteredDrag: enteredDrag,
      lastEventTimestamp: timestamp, attempt: sequence.next()
    )
    effects.append(.markScrollBarActive(timestamp: timestamp))
    if wasActive { effects.append(.markChanged) }
    return effects
  }

  private static func stepFallbackBegan(
    state: inout State,
    sequence: inout AttemptSequence,
    delta: SIMD2<Double>,
    timestamp: Double,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    let hadAnim = state.springTarget != nil
    let wasActive = physics.isAnimating || physics.isOverscrolled || hadAnim
    state.velocityRing.reset()
    state.pendingEndTimestamp = nil
    let attempt = sequence.next()
    state.phase = .mayBegin(
      source: .explicitFallback, enteredDrag: false,
      lastEventTimestamp: timestamp, attempt: attempt
    )
    if delta != .zero {
      // beginDrag arrests any active animation, including when catching an overscroll.
      return stepFallbackChange(
        state: &state, sequence: &sequence, delta: delta, timestamp: timestamp, physics: physics
      )
    }
    if physics.isOverscrolled {
      state.phase = .dragging(
        source: .explicitFallback, enteredDrag: true,
        lastEventTimestamp: timestamp, attempt: attempt
      )
      return .two(.beginDrag, .markChanged)
    }
    guard wasActive || physics.isCurrentlyDragging else { return .none }
    return .two(.endDrag(velocity: .zero), .markChanged)
  }

  private static func stepFallbackChange(
    state: inout State,
    sequence: inout AttemptSequence,
    delta: SIMD2<Double>,
    timestamp: Double,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    state.pendingEndTimestamp = nil
    var effects = Effects<Effect>.none
    switch state.phase {
    case .mayBegin(let source, let entered, _, let attempt):
      if !entered || !physics.isCurrentlyDragging { effects.append(.beginDrag) }
      state.phase = .dragging(
        source: source, enteredDrag: true, lastEventTimestamp: timestamp, attempt: attempt
      )
    case .dragging(let source, let entered, _, let attempt):
      if !entered || !physics.isCurrentlyDragging { effects.append(.beginDrag) }
      state.phase = .dragging(
        source: source, enteredDrag: true, lastEventTimestamp: timestamp, attempt: attempt
      )
    case .idle, .osMomentum, .suppressingOSMomentum, .springAnimation, .inertial:
      state.velocityRing.reset()
      effects.append(.beginDrag)
      state.phase = .dragging(
        source: .implicitFallback, enteredDrag: true,
        lastEventTimestamp: timestamp, attempt: sequence.next()
      )
    }
    effects.append(.drag(delta))
    if delta != .zero {
      state.velocityRing.recordSample(delta: delta, timestamp: timestamp)
    }
    effects.append(.markScrollBarActive(timestamp: timestamp))
    effects.append(.markChanged)
    return effects
  }

  private static func stepFallbackEnd(
    state: inout State,
    sequence: inout AttemptSequence,
    cancelled: Bool,
    timestamp: Double,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    guard state.isGestureActive else { return .none }
    var effects = Effects<Effect>.none
    let wasDragging = physics.isCurrentlyDragging
    if wasDragging {
      let releaseVelocity = state.velocityRing.computeReleaseVelocity(
        at: timestamp, offset: physics.offset, maxOffset: physics.maxOffset,
        isOverscrolled: physics.isOverscrolled, cancelled: cancelled,
        isInactivityFallback: false, now: timestamp
      )
      effects.append(.endDrag(velocity: releaseVelocity))
      state.pendingEndTimestamp = timestamp
    }
    state.velocityRing.reset()
    state.phase =
      (wasDragging && (physics.isOverscrolled || !cancelled))
      ? .inertial(attempt: sequence.next()) : .idle
    effects.append(.notifyScrollBarSettled(timestamp: timestamp))
    if wasDragging { effects.append(.markChanged) }
    return effects
  }

  internal static func stepDiscrete(
    state: inout State,
    sequence: inout AttemptSequence,
    delta: SIMD2<Double>,
    timestamp: Double,
    hasAttachedSurface: Bool,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    let existingTarget = state.springTarget?.target
    state.velocityRing.reset()
    state.pendingEndTimestamp = nil
    var effects = Effects<Effect>.none
    if hasAttachedSurface {
      if physics.isCurrentlyDragging { effects.append(.endDrag(velocity: .zero)) }
      let bounds = physics.maxOffset
      let canX = physics.axisLock != .vertical && bounds.x > Self.scrollableAxisThreshold
      let canY = physics.axisLock != .horizontal && bounds.y > Self.scrollableAxisThreshold
      let baseTarget = existingTarget ?? physics.offset
      let nextTarget = SIMD2(
        min(max(baseTarget.x + (canX ? delta.x : 0.0), 0.0), bounds.x),
        min(max(baseTarget.y + (canY ? delta.y : 0.0), 0.0), bounds.y)
      )
      let curX = physics.offset.x.isFinite ? physics.offset.x : 0.0
      let curY = physics.offset.y.isFinite ? physics.offset.y : 0.0
      if abs(curX - nextTarget.x) <= Self.positionEpsilon
        && abs(curY - nextTarget.y) <= Self.positionEpsilon
      {
        state.phase = .idle
        effects.append(.setOffset(nextTarget, clearVelocity: true))
      } else {
        state.phase = .springAnimation(
          target: ScrollSpringTarget(target: nextTarget, spring: Self.discreteWheelSpring),
          attempt: sequence.next()
        )
        state.pendingEndTimestamp = timestamp
        effects.append(.setOffset(SIMD2(curX, curY), clearVelocity: false))
      }
      effects.append(.markScrollBarActive(timestamp: timestamp))
      effects.append(.markChanged)
      return effects
    }
    state.phase = .inertial(attempt: sequence.next())
    state.pendingEndTimestamp = timestamp
    return .three(.discreteStep(delta), .markScrollBarActive(timestamp: timestamp), .markChanged)
  }
}

extension ScrollInteractionMachine {
  internal static func stepProgrammaticOffset(
    state: inout State,
    sequence: inout AttemptSequence,
    target: SIMD2<Double>,
    animated: Bool,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    state.velocityRing.reset()
    state.pendingEndTimestamp = nil
    let clamped = SIMD2(
      min(max(target.x.isFinite ? target.x : 0.0, 0.0), physics.maxOffset.x),
      min(max(target.y.isFinite ? target.y : 0.0, 0.0), physics.maxOffset.y)
    )
    let curX = physics.offset.x.isFinite ? physics.offset.x : 0.0
    let curY = physics.offset.y.isFinite ? physics.offset.y : 0.0
    let alreadyAtTarget =
      abs(curX - clamped.x) <= Self.positionEpsilon
      && abs(curY - clamped.y) <= Self.positionEpsilon
    var effects = Effects<Effect>.one(.endDrag(velocity: .zero))
    if animated && !alreadyAtTarget {
      state.phase = .springAnimation(
        target: ScrollSpringTarget(target: clamped, spring: physics.bounceSpring),
        attempt: sequence.next()
      )
      effects.append(.setOffset(SIMD2(curX, curY), clearVelocity: false))
    } else {
      state.phase = .idle
      effects.append(.setOffset(clamped, clearVelocity: false))
    }
    effects.append(.markScrollBarActive(timestamp: nil))
    effects.append(.markChanged)
    return effects
  }

  internal static func stepProgrammaticSnap(
    state: inout State,
    sequence: inout AttemptSequence,
    target: SIMD2<Double>,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    state.velocityRing.reset()
    state.pendingEndTimestamp = nil
    let clamped = SIMD2(
      min(max(target.x.isFinite ? target.x : 0.0, 0.0), physics.maxOffset.x),
      min(max(target.y.isFinite ? target.y : 0.0, 0.0), physics.maxOffset.y)
    )
    let safeVel = SIMD2(
      physics.velocity.x.isFinite ? physics.velocity.x : 0.0,
      physics.velocity.y.isFinite ? physics.velocity.y : 0.0
    )
    let curX = physics.offset.x.isFinite ? physics.offset.x : 0.0
    let curY = physics.offset.y.isFinite ? physics.offset.y : 0.0
    let settled =
      abs(curX - clamped.x) <= Self.positionEpsilon
      && abs(curY - clamped.y) <= Self.positionEpsilon
      && abs(safeVel.x) <= Self.velocityEpsilon
      && abs(safeVel.y) <= Self.velocityEpsilon
    var effects = Effects<Effect>.one(.endDrag(velocity: safeVel))
    if settled {
      state.phase = .idle
      effects.append(.setOffset(clamped, clearVelocity: true))
    } else {
      state.phase = .springAnimation(
        target: ScrollSpringTarget(target: clamped, spring: physics.bounceSpring),
        attempt: sequence.next()
      )
      effects.append(.setOffset(SIMD2(curX, curY), clearVelocity: false))
      effects.append(.markScrollBarActive(timestamp: nil))
    }
    effects.append(.markChanged)
    return effects
  }

  internal static func stepImmediateScroll(
    state: inout State,
    sequence: inout AttemptSequence,
    delta: SIMD2<Double>,
    velocity: SIMD2<Double>
  ) -> Effects<Effect> {
    guard delta != .zero || velocity != .zero else { return .none }
    state.beginInertia(attempt: sequence.next())
    var effects = Effects<Effect>.none
    if delta != .zero {
      effects.append(.beginDrag)
      effects.append(.drag(delta))
      effects.append(.endDrag(velocity: velocity))
      effects.append(.markChanged)
    } else if velocity != .zero {
      effects.append(.fling(velocity: velocity))
      effects.append(.markChanged)
    }
    return effects
  }

  internal static func stepTickInactivity(
    state: inout State,
    sequence: inout AttemptSequence,
    now: Double,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    switch state.phase {
    case .osMomentum(let lastTS, _, _, _):
      if now - lastTS >= Self.osMomentumIdleTimeout {
        state.phase = .idle
        return .one(.notifyScrollBarSettled(timestamp: now))
      }
      return .one(.waitForInactivity)
    case .suppressingOSMomentum(let lastTS, _):
      if !physics.isAnimating && now - lastTS >= Self.osMomentumIdleTimeout {
        state.phase = .idle
      }
      return .none
    case .mayBegin(.native, _, let lastTS, _), .dragging(.native, _, let lastTS, _):
      return watchdogTimeout(
        state: &state, lastTS: lastTS, timeout: Self.nativeDeadmanTimeout, now: now,
        isDragging: physics.isCurrentlyDragging, waitIfDragging: false
      )
    case .mayBegin(.explicitFallback, _, let lastTS, _),
      .dragging(.explicitFallback, _, let lastTS, _):
      return watchdogTimeout(
        state: &state, lastTS: lastTS, timeout: Self.explicitWatchdogTimeout, now: now,
        isDragging: physics.isCurrentlyDragging, waitIfDragging: true
      )
    case .mayBegin(.implicitFallback, _, let lastTS, _),
      .dragging(.implicitFallback, _, let lastTS, _):
      if now - lastTS >= Self.inactivityReleaseTimeout {
        let releaseVelocity = state.velocityRing.computeReleaseVelocity(
          at: lastTS, offset: physics.offset, maxOffset: physics.maxOffset,
          isOverscrolled: physics.isOverscrolled, cancelled: false,
          isInactivityFallback: true, now: now
        )
        state.velocityRing.reset()
        state.pendingEndTimestamp = lastTS
        state.phase = .inertial(attempt: sequence.next())
        return .one(.endDrag(velocity: releaseVelocity))
      }
      return .one(.waitForInactivity)
    case .idle, .springAnimation, .inertial:
      return .none
    }
  }

  private static func watchdogTimeout(
    state: inout State,
    lastTS: Double,
    timeout: Double,
    now: Double,
    isDragging: Bool,
    waitIfDragging: Bool
  ) -> Effects<Effect> {
    if now - lastTS >= timeout {
      var effects = Effects<Effect>.none
      if isDragging {
        effects.append(.endDrag(velocity: .zero))
        state.pendingEndTimestamp = lastTS + timeout
      }
      state.velocityRing.reset()
      state.phase = .idle
      return effects
    }
    return (waitIfDragging && isDragging) ? .one(.waitForInactivity) : .none
  }
}
