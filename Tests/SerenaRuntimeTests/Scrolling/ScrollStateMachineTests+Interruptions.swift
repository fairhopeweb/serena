import SerenaCore
import SerenaMotion
import SerenaRuntime
import Testing

extension ScrollStateMachineTests {
  private static func gesture(
    _ phase: ScrollGesturePhase,
    momentum: ScrollGestureMomentumPhase = .none,
    delta: Double = 0,
    at timestamp: Double,
    native: Bool = true,
    precise: Bool = true,
    physics: ScrollInteractionMachine.PhysicsSnapshot = samplePhysics()
  ) -> ScrollInteractionMachine.Event {
    .gesture(
      delta: SIMD2(0, delta), phase: phase, momentumPhase: momentum,
      isPrecise: precise, hasNativePhases: native, hasAttachedSurface: true,
      timestamp: timestamp, physics: physics
    )
  }

  @Test("Buffered native phases cannot supersede a spring, fling, or active drag")
  func bufferedNativePhases() {
    let physics = Self.samplePhysics()
    let target = SIMD2<Double>(0, 200)
    let interruptions: [ScrollInteractionMachine.Event] = [
      .setOffset(target: target, animated: true, physics: physics),
      .applySnap(target: target, physics: physics),
      Self.gesture(.discrete, delta: 20, at: 2, native: false, precise: false),
      .fling(velocity: SIMD2(0, 300)),
      Self.gesture(.mayBegin, at: 2),
      Self.gesture(.began, delta: 5, at: 2),
      Self.gesture(.changed, delta: 5, at: 2, native: false),
    ]
    for interruption in interruptions {
      var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
      runner.send(Self.gesture(.momentum, momentum: .began, delta: 5, at: 1))
      runner.send(interruption)
      let interrupted = runner
      let snapshot = Self.samplePhysics(
        dragging: runner.state.isGestureActive, animating: !runner.state.isGestureActive
      )
      for phase in [ScrollGestureMomentumPhase.began, .changed, .ended, .cancelled] {
        let effects = runner.send(
          Self.gesture(.momentum, momentum: phase, delta: 4, at: 3, physics: snapshot)
        )
        #expect(effects.isEmpty)
        #expect(runner == interrupted)
      }
      let synthetic = runner.send(
        Self.gesture(.momentum, momentum: .cancelled, at: 3, native: false, precise: false)
      )
      #expect(synthetic.isEmpty)
      let emptyScroll = runner.send(.immediateScroll(delta: .zero, velocity: .zero))
      #expect(emptyScroll.isEmpty)
      #expect(runner == interrupted)
      if !runner.state.hasNativePhases {
        for phase in [ScrollGesturePhase.ended, .cancelled] {
          let effects = runner.send(Self.gesture(phase, at: 3, physics: snapshot))
          #expect(effects.isEmpty)
          #expect(runner == interrupted)
        }
      }
    }
  }

  @Test("Only the current gesture or momentum stream accepts its terminal event once")
  func terminalOwnership() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    runner.send(Self.gesture(.began, delta: 5, at: 3))
    let dragging = Self.samplePhysics(dragging: true)
    let staleEnd = runner.send(Self.gesture(.ended, at: 2, physics: dragging))
    #expect(staleEnd.isEmpty)
    #expect(runner.state.isGestureActive)
    runner.send(Self.gesture(.ended, at: 3, physics: dragging))
    #expect(runner.state.phase == .idle)

    runner.send(Self.gesture(.momentum, momentum: .began, delta: 10, at: 4))
    let staleCancel = runner.send(Self.gesture(.momentum, momentum: .cancelled, at: 3))
    #expect(staleCancel.isEmpty)
    let duplicateLift = runner.send(Self.gesture(.ended, at: 4))
    #expect(duplicateLift.isEmpty)
    #expect(runner.state.isOSMomentumActive)
    let terminal = runner.send(Self.gesture(.momentum, momentum: .cancelled, at: 5))
    #expect(terminal == .two(.notifyScrollBarSettled(timestamp: 5), .markChanged))
    #expect(runner.state.phase == .idle)
    let duplicateTerminal = runner.send(Self.gesture(.momentum, momentum: .ended, at: 5))
    #expect(duplicateTerminal.isEmpty)
  }

  @Test("Accepted timestamps survive idle and settling; ignored terminals cannot advance them")
  func idleInputWatermark() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    runner.send(Self.gesture(.momentum, momentum: .began, delta: 5, at: 1))
    runner.send(Self.gesture(.momentum, momentum: .ended, at: 2))
    let idle = runner
    let replay = runner.send(Self.gesture(.momentum, momentum: .changed, delta: 5, at: 1.5))
    #expect(replay.isEmpty)
    #expect(runner == idle)
    runner.send(Self.gesture(.momentum, momentum: .cancelled, at: 10))
    #expect(runner == idle)
    runner.send(Self.gesture(.began, at: 3))
    #expect(runner.state.isGestureActive)
    runner.send(Self.gesture(.ended, at: 4, physics: Self.samplePhysics(dragging: true)))
    runner.send(.fling(velocity: SIMD2(0, 100)))
    runner.send(.physicsSettled)
    let lateDrag = runner.send(Self.gesture(.changed, delta: 2, at: 3.5))
    #expect(lateDrag.isEmpty)
    #expect(runner.state.phase == .idle)
    runner.send(Self.gesture(.momentum, momentum: .began, delta: 10, at: 5))
    runner.send(.tickInactivity(now: 6, physics: Self.samplePhysics()))
    let lateMomentum = runner.send(Self.gesture(.momentum, momentum: .changed, delta: 1, at: 4.9))
    #expect(lateMomentum.isEmpty)
    #expect(runner.state.phase == .idle)
    runner.send(.reset)
    runner.send(Self.gesture(.began, at: 0))
    #expect(runner.state.isGestureActive)
  }

  @Test("A wheel step without a surface stays inline and signals a redraw")
  func detachedWheelStep() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    let effects = runner.send(
      .gesture(
        delta: SIMD2(0, 30), phase: .discrete, momentumPhase: .none, isPrecise: false,
        hasNativePhases: false, hasAttachedSurface: false, timestamp: 1,
        physics: Self.samplePhysics(dragging: true)
      )
    )
    #expect(
      effects
        == .three(.discreteStep(SIMD2(0, 30)), .markScrollBarActive(timestamp: 1), .markChanged)
    )
    #expect(runner.state.pendingEndTimestamp == 1)
  }

  @Test("Suppressed momentum expires after silence, not mid-stream when bounce settles")
  func suppressionRequiresSilence() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    runner.send(Self.gesture(.momentum, momentum: .began, delta: -10, at: 1))
    #expect(runner.state.isSuppressingOSMomentum)
    let suppressed = runner.send(Self.gesture(.momentum, momentum: .changed, delta: -3, at: 1.4))
    #expect(suppressed.isEmpty)
    runner.send(.tickInactivity(now: 1.6, physics: Self.samplePhysics()))
    #expect(runner.state.isSuppressingOSMomentum)
    runner.send(.tickInactivity(now: 2, physics: Self.samplePhysics()))
    #expect(runner.state.phase == .idle)
  }

  @Test("A valid terminal preserves bounce velocity and its first-frame delta clamp")
  func terminalDuringBounce() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    runner.send(Self.gesture(.momentum, momentum: .began, delta: -10, at: 1))
    let effects = runner.send(
      Self.gesture(
        .momentum, momentum: .ended, at: 1.01, physics: Self.samplePhysics(animating: true)
      )
    )
    #expect(effects == .two(.notifyScrollBarSettled(timestamp: 1.01), .markChanged))
    guard case .inertial = runner.state.phase else {
      Issue.record("Expected the bounce to keep running")
      return
    }
    runner.send(.springSettled)
    #expect(runner.state.pendingEndTimestamp == 1)
  }

  @Test("A fallback drag arrests inertia and applies its first delta in one inline batch")
  func fallbackBeginInterruptsInertia() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    runner.send(.fling(velocity: SIMD2(0, 800)))
    let effects = runner.send(
      Self.gesture(
        .began, delta: 4, at: 1, native: false, physics: Self.samplePhysics(animating: true)
      )
    )
    #expect(
      effects
        == .four(.beginDrag, .drag(SIMD2(0, 4)), .markScrollBarActive(timestamp: 1), .markChanged)
    )
    #expect(runner.state.gestureSource == .explicitFallback)
  }
}
