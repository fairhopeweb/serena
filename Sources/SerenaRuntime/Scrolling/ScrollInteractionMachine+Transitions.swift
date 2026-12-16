import SerenaCore
import SerenaMotion

extension ScrollInteractionMachine {
  internal static func stepGesture(
    state: inout State,
    sequence: inout AttemptSequence,
    delta: SIMD2<Double>,
    phase: ScrollGesturePhase,
    momentumPhase: ScrollGestureMomentumPhase,
    isPrecise: Bool,
    hasNativePhases: Bool,
    hasAttachedSurface: Bool,
    timestamp: Double,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    guard timestamp.isFinite else { return .none }
    if let last = state.lastEventTimestamp, timestamp < last { return .none }
    // Synthetic momentum terminals can omit device flags. Never treat one as a wheel step.
    if phase == .momentum && (momentumPhase == .ended || momentumPhase == .cancelled) {
      guard state.isOSMomentumActive || state.isSuppressingOSMomentum else { return .none }
      state.phase = physics.isAnimating ? .inertial(attempt: sequence.next()) : .idle
      return .two(.notifyScrollBarSettled(timestamp: timestamp), .markChanged)
    }
    let isDiscrete = phase == .discrete || (!isPrecise && (phase == .changed || phase == .momentum))
    if isDiscrete {
      return stepDiscrete(
        state: &state, sequence: &sequence, delta: delta, timestamp: timestamp,
        hasAttachedSurface: hasAttachedSurface, physics: physics
      )
    }
    if hasNativePhases || (state.hasNativePhases && (phase == .cancelled || phase == .ended)) {
      return stepNative(
        state: &state, sequence: &sequence, delta: delta, phase: phase,
        momentumPhase: momentumPhase, timestamp: timestamp,
        hasAttachedSurface: hasAttachedSurface, physics: physics
      )
    }
    return stepFallback(
      state: &state, sequence: &sequence, delta: delta, phase: phase,
      timestamp: timestamp, hasAttachedSurface: hasAttachedSurface, physics: physics
    )
  }

  private static func stepNative(
    state: inout State,
    sequence: inout AttemptSequence,
    delta: SIMD2<Double>,
    phase: ScrollGesturePhase,
    momentumPhase: ScrollGestureMomentumPhase,
    timestamp: Double,
    hasAttachedSurface: Bool,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    switch phase {
    case .mayBegin:
      return stepNativeMayBegin(
        state: &state, sequence: &sequence, timestamp: timestamp, physics: physics
      )
    case .began, .changed:
      return stepNativeDrag(
        state: &state, sequence: &sequence, delta: delta, timestamp: timestamp, physics: physics
      )
    case .ended, .cancelled:
      return stepNativeEnd(
        state: &state, sequence: &sequence, timestamp: timestamp, physics: physics
      )
    case .momentum:
      return stepNativeMomentum(
        state: &state, sequence: &sequence, delta: delta, momentumPhase: momentumPhase,
        timestamp: timestamp, physics: physics
      )
    case .discrete:
      return stepDiscrete(
        state: &state, sequence: &sequence, delta: delta, timestamp: timestamp,
        hasAttachedSurface: hasAttachedSurface, physics: physics
      )
    }
  }

  private static func stepNativeMayBegin(
    state: inout State,
    sequence: inout AttemptSequence,
    timestamp: Double,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    let hadAnim = state.springTarget != nil
    let wasActive =
      physics.isAnimating || physics.isOverscrolled || hadAnim || state.isOSMomentumActive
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
      source: .native, enteredDrag: enteredDrag,
      lastEventTimestamp: timestamp, attempt: sequence.next()
    )
    if wasActive {
      effects.append(.markScrollBarActive(timestamp: timestamp))
      effects.append(.markChanged)
    }
    return effects
  }

  private static func stepNativeDrag(
    state: inout State,
    sequence: inout AttemptSequence,
    delta: SIMD2<Double>,
    timestamp: Double,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    let hadAnim = state.springTarget != nil
    state.pendingEndTimestamp = nil
    if !state.isGestureActive || !state.hasNativePhases {
      state.velocityRing.reset()
    }
    let attempt: Attempt =
      if case .dragging(.native, _, _, let active) = state.phase {
        active
      } else {
        sequence.next()
      }
    state.phase = .dragging(
      source: .native, enteredDrag: true, lastEventTimestamp: timestamp, attempt: attempt
    )
    if delta != .zero {
      state.velocityRing.recordSample(delta: delta, timestamp: timestamp)
    }
    var effects = Effects<Effect>.none
    if !physics.isCurrentlyDragging {
      effects.append(.beginDrag)
    }
    effects.append(.drag(delta))
    if delta != .zero || hadAnim {
      effects.append(.markScrollBarActive(timestamp: timestamp))
      effects.append(.markChanged)
    }
    return effects
  }

  private static func stepNativeEnd(
    state: inout State,
    sequence: inout AttemptSequence,
    timestamp: Double,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    guard state.isGestureActive && state.hasNativePhases else { return .none }
    let wasDragging = physics.isCurrentlyDragging
    let wasOverscrolled = physics.isOverscrolled
    var effects = Effects<Effect>.none
    if wasOverscrolled {
      effects.append(.endDrag(velocity: .zero))
      state.pendingEndTimestamp = timestamp
      state.phase = .suppressingOSMomentum(lastEventTimestamp: timestamp, attempt: sequence.next())
    } else {
      if wasDragging { effects.append(.endDrag(velocity: .zero)) }
      state.phase = .idle
    }
    effects.append(.notifyScrollBarSettled(timestamp: timestamp))
    if wasDragging || wasOverscrolled {
      effects.append(.markChanged)
    }
    return effects
  }

  private static func stepNativeMomentum(
    state: inout State,
    sequence: inout AttemptSequence,
    delta: SIMD2<Double>,
    momentumPhase: ScrollGestureMomentumPhase,
    timestamp: Double,
    physics: PhysicsSnapshot
  ) -> Effects<Effect> {
    switch state.phase {
    case .idle, .osMomentum:
      break
    case .suppressingOSMomentum(_, let attempt):
      // Suppression expires after silence, not while the OS is still delivering deltas.
      state.phase = .suppressingOSMomentum(lastEventTimestamp: timestamp, attempt: attempt)
      return .none
    case .mayBegin, .dragging, .springAnimation, .inertial:
      return .none
    }
    guard !physics.isCurrentlyDragging else { return .none }
    if physics.isOverscrolled {
      state.phase = .suppressingOSMomentum(lastEventTimestamp: timestamp, attempt: sequence.next())
      return .none
    }
    var effects = Effects<Effect>.none
    let bounds = physics.maxOffset
    let canX = physics.axisLock != .vertical && bounds.x > Self.scrollableAxisThreshold
    let canY = physics.axisLock != .horizontal && bounds.y > Self.scrollableAxisThreshold
    let filtered = SIMD2(canX ? delta.x : 0.0, canY ? delta.y : 0.0)
    let prev = previousOSMomentum(from: state.phase, fallbackTimestamp: timestamp)
    let blended = ScrollVelocityRing.blendOSMomentumVelocity(
      delta: filtered, momentumPhase: momentumPhase, timestamp: timestamp,
      lastEventTimestamp: prev.timestamp, previousVelocity: prev.velocity,
      hasPreviousVelocity: prev.hasVelocity
    )
    let proposed = physics.offset + filtered
    let crossedX = canX && (proposed.x < 0.0 || proposed.x > bounds.x)
    let crossedY = canY && (proposed.y < 0.0 || proposed.y > bounds.y)
    if !crossedX && !crossedY {
      state.phase = .osMomentum(
        lastEventTimestamp: timestamp, velocity: blended.velocity,
        hasVelocity: blended.hasVelocity, attempt: prev.attempt ?? sequence.next()
      )
      effects.append(.setOffset(proposed, clearVelocity: true))
      effects.append(.markScrollBarActive(timestamp: timestamp))
      // A zero-delta first sample still needs a wake to start the momentum watchdog.
      if filtered != .zero || prev.attempt == nil { effects.append(.markChanged) }
      return effects
    }
    var bouncedOffset = physics.offset
    let vx = resolveMomentumBounceAxis(
      crossed: crossedX, scrollable: canX, proposed: proposed.x, maxBound: bounds.x,
      delta: filtered.x, tracked: blended.velocity.x,
      hasTracked: blended.hasVelocity, offset: &bouncedOffset.x
    )
    let vy = resolveMomentumBounceAxis(
      crossed: crossedY, scrollable: canY, proposed: proposed.y, maxBound: bounds.y,
      delta: filtered.y, tracked: blended.velocity.y,
      hasTracked: blended.hasVelocity, offset: &bouncedOffset.y
    )
    state.pendingEndTimestamp = timestamp
    state.phase = .suppressingOSMomentum(lastEventTimestamp: timestamp, attempt: sequence.next())
    effects.append(.setOffset(bouncedOffset, clearVelocity: false))
    effects.append(.fling(velocity: SIMD2(vx, vy)))
    effects.append(.markScrollBarActive(timestamp: timestamp))
    effects.append(.markChanged)
    return effects
  }

  private static func previousOSMomentum(
    from phase: Phase,
    fallbackTimestamp: Double
  ) -> (timestamp: Double, velocity: SIMD2<Double>, hasVelocity: Bool, attempt: Attempt?) {
    if case .osMomentum(let ts, let vel, let hasV, let attempt) = phase {
      return (ts, vel, hasV, attempt)
    }
    return (fallbackTimestamp, .zero, false, nil)
  }

  private static func resolveMomentumBounceAxis(
    crossed: Bool,
    scrollable: Bool,
    proposed: Double,
    maxBound: Double,
    delta: Double,
    tracked: Double,
    hasTracked: Bool,
    offset: inout Double
  ) -> Double {
    if crossed {
      offset = proposed < 0.0 ? 0.0 : maxBound
      let fallback = min(
        max(
          delta / ScrollVelocityRing.defaultFirstMomentumDT,
          -ScrollVelocityRing.maxOSMomentumSpeed
        ),
        ScrollVelocityRing.maxOSMomentumSpeed
      )
      return (hasTracked && tracked * delta > 0.0 && abs(tracked) > 1.0) ? tracked : fallback
    }
    if scrollable {
      offset = proposed
      return hasTracked ? tracked : 0.0
    }
    return 0.0
  }
}
