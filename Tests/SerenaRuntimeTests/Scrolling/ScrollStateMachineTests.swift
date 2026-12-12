import SerenaCore
import SerenaMotion
import SerenaRuntime
import Testing

@Suite("ScrollInteractionMachine & ScrollBarFadeMachine Unit Tests")
struct ScrollStateMachineTests {
  static func samplePhysics(
    offset: SIMD2<Double> = .zero,
    velocity: SIMD2<Double> = .zero,
    maxOffset: SIMD2<Double> = SIMD2(0, 600),
    axisLock: ScrollAxisLock = .vertical,
    dragging: Bool = false,
    animating: Bool = false,
    overscrolled: Bool = false
  ) -> ScrollInteractionMachine.PhysicsSnapshot {
    ScrollInteractionMachine.PhysicsSnapshot(
      offset: offset, velocity: velocity, maxOffset: maxOffset, axisLock: axisLock,
      isCurrentlyDragging: dragging, isAnimating: animating, isOverscrolled: overscrolled
    )
  }

  @Test("ScrollBarFadeMachine fades in, holds after scrolling, then fades out")
  func scrollBarFadeLifecycle() {
    var runner = StateMachineRunner<ScrollBarFadeMachine>(initialState: .init())
    #expect(runner.state.phase == .hidden)
    #expect(runner.state.opacity == 0.0)
    #expect(runner.state.overlayState == nil)

    let actEffects = runner.send(.activity(timestamp: 1.0, fallbackTimestamp: 1.0))
    #expect(runner.state.phase == .fadingIn)
    #expect(actEffects == .one(.scheduleFrame))
    #expect(runner.attempts.current == Attempt(rawValue: 0))
    #expect(runner.state.needsAnimationTick)

    // Mid fade-in at 50% (0.04s of 0.08s)
    _ = runner.send(.tick(now: 1.04, isScrollActive: true))
    #expect(runner.state.phase == .fadingIn)
    #expect(abs(runner.state.opacity - 0.5) < 0.01)

    // Complete fade-in while scroll active -> .visible
    let visEffects = runner.send(.tick(now: 1.09, isScrollActive: true))
    #expect(runner.state.phase == .visible)
    #expect(runner.state.opacity == 1.0)
    #expect(visEffects == .one(.becameVisible))
    #expect(!runner.state.needsAnimationTick)

    // Settled -> .holding
    _ = runner.send(.settled(timestamp: 1.10, isScrollActive: false))
    #expect(runner.state.phase == .holding)
    #expect(runner.state.needsAnimationTick)

    // Still holding before 0.75s
    _ = runner.send(.tick(now: 1.50, isScrollActive: false))
    #expect(runner.state.phase == .holding)
    #expect(runner.state.opacity == 1.0)

    // Past 0.75s -> .fadingOut with cubic decay
    _ = runner.send(.tick(now: 2.00, isScrollActive: false))
    #expect(runner.state.phase == .fadingOut)
    #expect(runner.state.opacity > 0.0 && runner.state.opacity < 1.0)

    // Mid-fade interruption by new activity reverses cleanly into .fadingIn from current opacity
    let midOpacity = runner.state.opacity
    _ = runner.send(.activity(timestamp: 2.01, fallbackTimestamp: 2.01))
    #expect(runner.state.phase == .fadingIn)
    #expect(abs(runner.state.opacity - midOpacity) < 1e-5)

    // Large tick finishes fade-in, hold, and fade-out straight back to .hidden
    let hideEffects = runner.send(.tick(now: 4.0, isScrollActive: false))
    #expect(runner.state.phase == .hidden)
    #expect(runner.state.opacity == 0.0)
    #expect(hideEffects == .one(.becameHidden))
  }

  @Test("ScrollBarFadeMachine deferred timestamp syncs cleanly on first tick")
  func scrollBarFadeDeferredSync() {
    var runner = StateMachineRunner<ScrollBarFadeMachine>(initialState: .init())
    _ = runner.send(.activity(timestamp: nil, fallbackTimestamp: 0.0))
    #expect(runner.state.phase == .fadingIn)
    // First tick after long idle at t = 100.0 syncs phase start instead of skipping fade-in.
    _ = runner.send(.tick(now: 100.0, isScrollActive: false))
    #expect(runner.state.phase == .fadingIn)
    #expect(runner.state.opacity == 0.0)
    _ = runner.send(.tick(now: 100.04, isScrollActive: false))
    #expect(runner.state.phase == .fadingIn)
    #expect(abs(runner.state.opacity - 0.5) < 0.02)
  }

  @Test("ScrollInteractionMachine native drag -> overscroll release suppresses OS momentum")
  func nativeDragOverscrollSuppression() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    #expect(runner.state.phase == .idle)

    let mayEffects = runner.send(
      .gesture(
        delta: .zero, phase: .mayBegin, momentumPhase: .none, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 1.0,
        physics: Self.samplePhysics(animating: true)
      )
    )
    if case .mayBegin(.native, _, _, _) = runner.state.phase {
    } else {
      Issue.record("Expected .mayBegin(.native), got \(runner.state.phase)")
    }
    var sawEndDrag = false
    mayEffects.forEachEffect { if case .endDrag = $0 { sawEndDrag = true } }
    #expect(sawEndDrag)

    _ = runner.send(
      .gesture(
        delta: SIMD2(0, -25), phase: .changed, momentumPhase: .none, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 1.016,
        physics: Self.samplePhysics()
      )
    )
    #expect(runner.state.isGestureActive)
    #expect(runner.state.hasNativePhases)

    // Ending while overscrolled enters .suppressingOSMomentum so OS momentum does not fight bounce.
    _ = runner.send(
      .gesture(
        delta: .zero, phase: .ended, momentumPhase: .none, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 1.032,
        physics: Self.samplePhysics(offset: SIMD2(0, -20), dragging: true, overscrolled: true)
      )
    )
    #expect(runner.state.isSuppressingOSMomentum)
    #expect(runner.state.pendingEndTimestamp == 1.032)

    // Incoming OS momentum while suppressed emits zero effects.
    let suppressed = runner.send(
      .gesture(
        delta: SIMD2(0, -15), phase: .momentum, momentumPhase: .changed, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 1.048,
        physics: Self.samplePhysics(offset: SIMD2(0, -18), animating: true, overscrolled: true)
      )
    )
    #expect(suppressed.isEmpty)

    // OS momentum ended clears suppression cleanly.
    _ = runner.send(
      .gesture(
        delta: .zero, phase: .momentum, momentumPhase: .ended, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 1.080,
        physics: Self.samplePhysics()
      )
    )
    #expect(runner.state.phase == .idle)
  }

  @Test("ScrollInteractionMachine native OS momentum glides then hands off boundary bounce")
  func nativeOSMomentumAndBoundaryHandoff() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    let glide = runner.send(
      .gesture(
        delta: SIMD2(0, 40), phase: .momentum, momentumPhase: .began, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 2.0,
        physics: Self.samplePhysics(offset: SIMD2(0, 500), maxOffset: SIMD2(0, 600))
      )
    )
    #expect(runner.state.isOSMomentumActive)
    var sawSetOffset = false
    glide.forEachEffect {
      if case .setOffset(let p, true) = $0 { sawSetOffset = (p == SIMD2(0, 540)) }
    }
    #expect(sawSetOffset)

    // Crossing maxOffset (600) launches fling and transitions to .suppressingOSMomentum.
    let bounce = runner.send(
      .gesture(
        delta: SIMD2(0, 80), phase: .momentum, momentumPhase: .changed, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 2.016,
        physics: Self.samplePhysics(offset: SIMD2(0, 540), maxOffset: SIMD2(0, 600))
      )
    )
    #expect(runner.state.isSuppressingOSMomentum)
    var sawFling = false
    bounce.forEachEffect {
      if case .fling(let v) = $0 { sawFling = v.y > 0.0 }
    }
    #expect(sawFling)
  }

  @Test("ScrollInteractionMachine implicit fallback releases after 45 ms inactivity timeout")
  func implicitFallbackInactivityRelease() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    _ = runner.send(
      .gesture(
        delta: SIMD2(0, 30), phase: .changed, momentumPhase: .none, isPrecise: true,
        hasNativePhases: false, hasAttachedSurface: false, timestamp: 5.0,
        physics: Self.samplePhysics()
      )
    )
    _ = runner.send(
      .gesture(
        delta: SIMD2(0, 30), phase: .changed, momentumPhase: .none, isPrecise: true,
        hasNativePhases: false, hasAttachedSurface: false, timestamp: 5.016,
        physics: Self.samplePhysics(offset: SIMD2(0, 30), dragging: true)
      )
    )
    #expect(runner.state.gestureSource == .implicitFallback)

    // Before 45 ms: waits for inactivity.
    let waitEffects = runner.send(
      .tickInactivity(now: 5.040, physics: Self.samplePhysics(offset: SIMD2(0, 60), dragging: true))
    )
    #expect(waitEffects == .one(.waitForInactivity))

    // At >= 45 ms: computes release velocity and transitions to .inertial.
    let releaseEffects = runner.send(
      .tickInactivity(now: 5.070, physics: Self.samplePhysics(offset: SIMD2(0, 60), dragging: true))
    )
    var releaseVelY = 0.0
    releaseEffects.forEachEffect {
      if case .endDrag(let v) = $0 { releaseVelY = v.y }
    }
    #expect(releaseVelY > 1_000.0)
    if case .inertial = runner.state.phase {
    } else {
      Issue.record("Expected .inertial after inactivity release, got \(runner.state.phase)")
    }
  }
}
