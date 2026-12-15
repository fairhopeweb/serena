import SerenaCore
import SerenaLayout
import Testing

@testable import SerenaMotion

@Suite("SerenaMotion Review Regressions")
struct MotionRegressionTests {
  // MARK: - 1. CubicBezier Boundary & Interior Slopes

  @Test("CubicBezier computes exact higher-order boundary slopes and tightens Newton solver")
  func cubicBezierBoundaryAndPrecision() {
    // .easeOut = (0, 0, 0.58, 1): 1st derivative is 0/0 at t=0; exact 2nd-order limit is y2/x2.
    let easeOutSlope0 = CubicBezier.easeOut.evaluateWithSlope(0.0).slope
    #expect(abs(easeOutSlope0 - (1.0 / 0.58)) < 1e-12)

    // .easeIn = (0.42, 0, 1, 1): 1st derivative is 0/0 at t=1; 2nd-order limit is (1-y1)/(1-x1).
    let easeInSlope1 = CubicBezier.easeIn.evaluateWithSlope(1.0).slope
    #expect(abs(easeInSlope1 - (1.0 / 0.58)) < 1e-12)

    // 3rd-order degenerate boundary limits return 1.0 cleanly.
    let zeroDegenerate = CubicBezier(x1: 0.0, y1: 0.0, x2: 0.0, y2: 0.0)
    let oneDegenerate = CubicBezier(x1: 1.0, y1: 1.0, x2: 1.0, y2: 1.0)
    #expect(zeroDegenerate.evaluateWithSlope(0.0).slope == 1.0)
    #expect(oneDegenerate.evaluateWithSlope(1.0).slope == 1.0)

    // Genuine vertical tangent clamps to 1e3.
    let vertical = CubicBezier(x1: 0.0, y1: 0.5, x2: 1.0, y2: 1.0)
    #expect(vertical.evaluateWithSlope(0.0).slope == 1e3)

    // Retargeting mid-flight onto an .easeOut tween preserves exact initial velocity.
    var store = AnimationStore(capacity: 8)
    let id: MotionNodeID = 1
    store.set(node: id, property: .x, value: 0.0, at: 0.0)
    store.animate(node: id, property: .x, to: 100.0, curve: .spring(.snappy), at: 0.0)
    _ = store.tick(at: 0.06)
    let vBefore = store.velocity(node: id, property: .x) ?? .nan
    store.animate(node: id, property: .x, to: 20.0, curve: .easeOut(duration: 0.3), at: 0.06)
    let vAfter = store.velocity(node: id, property: .x) ?? .nan
    #expect(abs(vAfter - vBefore) < 1e-9)
  }

  // MARK: - 2. MotionScene Stale SettledEvent Race

  @Test(
    "MotionScene ignores stale presence settle events and reconciles synchronous commit settles")
  func motionSceneStaleSettleRace() {
    var scene = MotionScene(capacity: 8)
    let id: MotionNodeID = 10
    let rect = LayoutRect(x: 0, y: 0, width: 100, height: 40)
    let target = SceneTargetNode(
      id: id,
      rect: rect,
      transition: Transition(
        opacity: 0.0,
        enterCurve: .linear(duration: 0.2),
        exitCurve: .linear(duration: 0.2)
      )
    )

    // Removing an entering node while its presence is still 0.0 unmounts synchronously on commit.
    scene.commit(targets: [target], at: 0.0)
    #expect(scene.phase(of: id) == .entering)
    scene.commit(targets: [], at: 0.0)
    #expect(scene.mountedCount == 0)
    #expect(scene.exitingCount == 0)
    #expect(scene.drainExitedNodes() == [id])

    // Mount, settle to .present, exit, then revive while presence is active to stay mounted.
    scene.commit(targets: [target], at: 1.0)
    _ = scene.tick(at: 1.3)
    #expect(scene.phase(of: id) == .present)
    scene.commit(targets: [], at: 1.4)
    _ = scene.tick(at: 1.5)
    scene.commit(targets: [target], at: 1.5)
    let active = scene.tick(at: 1.55)
    #expect(active)
    #expect(scene.phase(of: id) == .entering)
    #expect(scene.mountedCount == 1)
  }

  // MARK: - 3. Decay Presence Fallback, Post-Unmount Return, Reduced-Motion Opacity-1

  @Test(
    "MotionScene prevents decay presence wedges, returns accurate tick state, and fades opacity-1")
  func motionSceneDecayReturnAndReducedOpacity() {
    var scene = MotionScene(capacity: 8)
    let id: MotionNodeID = 20
    let rect1 = LayoutRect(x: 0, y: 0, width: 80, height: 40)
    let rect2 = LayoutRect(x: 200, y: 0, width: 80, height: 40)
    let decayTransition = Transition(
      opacity: 0.0,
      enterCurve: .decay(.normal),
      exitCurve: .decay(.normal)
    )

    // Decay presence curve falls back cleanly so enter -> present and exit -> unmount never wedge.
    scene.commit(
      targets: [SceneTargetNode(id: id, rect: rect1, transition: decayTransition)], at: 0.0)
    #expect(scene.phase(of: id) == .entering)
    let enterStillActive = scene.tick(at: 3.0)
    #expect(!enterStillActive)
    #expect(scene.phase(of: id) == .present)

    // Exit a long layout tween with a shorter fade; tick returns false on the unmount frame.
    let fastExit = Transition(opacity: 0.0, exitCurve: .linear(duration: 0.1))
    scene.commit(
      targets: [
        SceneTargetNode(
          id: id, rect: rect2, transition: fastExit, layoutCurve: .linear(duration: 2.0))
      ],
      at: 3.0
    )
    scene.commit(targets: [], at: 3.0)
    let stillActiveAfterUnmount = scene.tick(at: 3.15)
    #expect(!stillActiveAfterUnmount)
    #expect(scene.mountedCount == 0)

    // Reduced motion with opacity == 1.0 spatial-only transition falls back to opacity fade from 0.
    var reduced = MotionScene(capacity: 8, reducedMotion: true, reducedFadeDuration: 0.2)
    let spatialOnly = Transition(opacity: 1.0, scale: 0.85, offset: SIMD2(0.0, 24.0))
    reduced.commit(
      targets: [SceneTargetNode(id: id, rect: rect1, transition: spatialOnly)], at: 0.0)
    _ = reduced.tick(at: 0.1)
    let mid = reduced.presentedNode(id: id)
    #expect((mid?.opacity ?? 1.0) > 0.1 && (mid?.opacity ?? 1.0) < 0.9)
    #expect(mid?.scale == SIMD2(1.0, 1.0))
    #expect(mid?.rect == rect1)
  }

  // MARK: - 4. ScrollPhysics Overscroll Catch, Hard-Clamp Dead Zone, Fling Axis Reset

  @Test(
    "ScrollPhysics avoids overscroll-catch pop, hard-clamp dead zone, and stale fling axis lock")
  func scrollPhysicsOverscrollCatchAndDeadZone() {
    // Inverse rubber-band round-trip accuracy.
    let forward = DecayCurve.rubberBand(overshoot: -90.0, dimension: 600.0, coefficient: 0.55)
    let inverted = DecayCurve.inverseRubberBand(
      offset: forward, dimension: 600.0, coefficient: 0.55)
    #expect(abs(inverted - (-90.0)) < 1e-9)

    // Catching an already-overscrolled viewport continues smoothly without snapping back toward 0.
    var scroll = ScrollPhysics(
      contentSize: SIMD2(400.0, 1200.0),
      viewportSize: SIMD2(400.0, 600.0),
      offset: SIMD2(0.0, -40.0)
    )
    scroll.beginDrag()
    scroll.drag(by: SIMD2(0.0, -2.0))
    #expect(scroll.offset.y < -40.0 && scroll.offset.y > -42.0)

    // With allowsOverscroll = false, dragging past 0 leaves no dead zone when reversing direction.
    var clamped = ScrollPhysics(
      contentSize: SIMD2(400.0, 1200.0),
      viewportSize: SIMD2(400.0, 600.0),
      allowsOverscroll: false
    )
    clamped.beginDrag()
    clamped.drag(by: SIMD2(0.0, -200.0))
    #expect(clamped.offset.y == 0.0)
    clamped.drag(by: SIMD2(0.0, 25.0))
    #expect(clamped.offset.y == 25.0)

    // Direct fling resets resolved automatic axis lock from an earlier drag.
    var autoScroll = ScrollPhysics(
      contentSize: SIMD2(1000.0, 1000.0),
      viewportSize: SIMD2(400.0, 400.0),
      axisLock: .automatic
    )
    autoScroll.beginDrag()
    autoScroll.drag(by: SIMD2(20.0, 0.0))
    autoScroll.fling(velocity: SIMD2(0.0, 600.0))
    #expect(autoScroll.velocity.y == 600.0)
  }

  // MARK: - 5 & 6. MotionTrace RFC 8259 Escaping & Non-Finite/Teleport/Monotonic Audits

  @Test("MotionTrace escapes all RFC 8259 control characters and flags non-finite/teleport hitches")
  func motionTraceEscapingAndDiscontinuities() {
    let tricky = "a\u{0008}\u{000C}\u{0000}\u{001F}\"\\\n\r\tb"
    let trace = MotionTrace(launch: tricky)
    let header = trace.toJSONL()
    #expect(header.contains("\\b"))
    #expect(header.contains("\\f"))
    #expect(header.contains("\\u0000"))
    #expect(header.contains("\\u001f"))
    let bodyWithoutNewline = header.dropLast()
    #expect(!bodyWithoutNewline.unicodeScalars.contains { $0.value < 0x20 })

    let id: MotionNodeID = 3
    // Explicit NaN velocity triggers infinite jump and hitch.
    var nanVelTrace = MotionTrace()
    nanVelTrace.recordSample(at: 0.0, node: id, property: .x, value: 0.0, velocity: .nan)
    #expect(nanVelTrace.maxVelocityJump(node: id, property: .x) == .infinity)
    #expect(nanVelTrace.hasHitch())

    // Same-timestamp non-zero displacement (dt == 0 teleport) flags hitch.
    var teleportTrace = MotionTrace()
    teleportTrace.recordSample(at: 0.1, node: id, property: .x, value: 0.0, velocity: 10.0)
    teleportTrace.recordSample(at: 0.1, node: id, property: .x, value: 50.0, velocity: 10.0)
    #expect(teleportTrace.maxVelocityJump(node: id, property: .x) == .infinity)
    #expect(teleportTrace.hasHitch(node: id, property: .x, velocityThreshold: 100.0))

    // Non-monotonic frame timestamps flag hitch.
    var backwardsTrace = MotionTrace(hz: 120)
    backwardsTrace.recordFrame(at: 0.02, nodes: [])
    backwardsTrace.recordFrame(at: 0.01, nodes: [])
    #expect(backwardsTrace.maxFrameDelta() == .infinity)
    #expect(backwardsTrace.hasHitch())
  }

  // MARK: - 7 & 8. Non-Finite Guards, Overdamped Stability, Backwards Time & Zero-Alloc Visitors

  @Test("Non-finite inputs, large overdamped zeta, backwards ticks, and zero-alloc scene visitors")
  func nonFiniteOverdampedBackwardsAndVisitors() {
    // Non-finite Spring & large-t overflow safety.
    let badSpring = Spring(duration: .nan, bounce: .infinity)
    #expect(badSpring.omega.isFinite && badSpring.zeta.isFinite)
    let infSample = Spring.snappy.sample(
      from: 0.0, to: 100.0, initialVelocity: 50.0, elapsed: .infinity)
    #expect(infSample.value == 100.0 && infSample.velocity == 0.0)
    let hugeSample = Spring.snappy.sample(from: 0.0, to: 100.0, initialVelocity: 50.0, elapsed: 1e6)
    #expect(hugeSample.value == 100.0 && hugeSample.velocity == 0.0)

    // Strongly overdamped spring (zeta = 100) converges accurately without cancellation.
    let heavy = Spring(duration: 0.3, bounce: -0.99)
    let midHeavy = heavy.sample(from: 0.0, to: 100.0, elapsed: 0.5)
    #expect(midHeavy.value.isFinite && midHeavy.value > 0.0 && midHeavy.value < 100.0)
    let endHeavy = heavy.sample(from: 0.0, to: 100.0, elapsed: 100.0)
    #expect(abs(endHeavy.value - 100.0) < 1e-2)

    // Non-finite OKLab & Color guard.
    #expect(OKLabColor(Color(red: .nan, green: 0, blue: 0, alpha: 1)).toColor() == .clear)
    var corruptedLab = OKLabColor(.white)
    corruptedLab.l = .infinity
    #expect(corruptedLab.toColor() == .clear)
    #expect(OKLabColor(l: .infinity, a: 0, b: 0, alpha: 1).toColor() == .black)

    // AnimationStore ignores NaN and keeps tick(at:) strictly monotonic.
    var store = AnimationStore(capacity: 8)
    let id: MotionNodeID = 8
    store.set(node: id, property: .x, value: 10.0, at: 0.0)
    store.set(node: id, property: .x, value: .nan, at: 0.0)
    #expect(store.value(node: id, property: .x) == 10.0)
    store.animate(node: id, property: .x, to: 110.0, curve: .linear(duration: 1.0), at: 0.0)
    _ = store.tick(at: 0.5)
    let atHalf = store.value(node: id, property: .x) ?? 0.0
    _ = store.tick(at: 0.2)
    #expect(store.time == 0.5)
    #expect(store.value(node: id, property: .x) == atHalf)
    _ = store.tick(at: .nan)
    #expect(store.time == 0.5)

    // ScrollPhysics non-finite guards.
    var scroll = ScrollPhysics(contentSize: SIMD2(400, 1000), viewportSize: SIMD2(400, 600))
    scroll.drag(by: SIMD2(.nan, .infinity))
    _ = scroll.step(dt: .nan)
    _ = scroll.step(dt: .infinity)
    #expect(scroll.offset.x.isFinite && scroll.offset.y.isFinite)

    // Zero-alloc MotionScene visitors match presentedNodes().
    var scene = MotionScene(capacity: 8)
    let r = LayoutRect(x: 10, y: 20, width: 50, height: 30)
    scene.commit(
      targets: [SceneTargetNode(id: 1, rect: r), SceneTargetNode(id: 2, rect: r)],
      at: 0.0,
      animateInsertions: false
    )
    #expect(scene.presentedCount == 2)
    var visitedIDs: [MotionNodeID] = []
    scene.forEachPresentedNode { node in
      visitedIDs.append(node.id)
    }
    #expect(visitedIDs == scene.presentedNodes().map(\.id))
  }

  // MARK: - 8. Pure-Swift hypot2 & cubeRoot IEEE-754 Edge Cases

  @Test(
    "TrackSegment.hypot2 and OKLabColor.cubeRoot preserve IEEE-754 NaN, Inf, -0.0, and magnitudes")
  func hypot2AndCubeRootEdgeCases() {
    // NaN propagation (must not be swallowed by Swift max/min).
    #expect(TrackSegment.hypot2(.nan, 1.0).isNaN)
    #expect(TrackSegment.hypot2(1.0, .nan).isNaN)
    #expect(TrackSegment.hypot2(.nan, 0.0).isNaN)
    #expect(TrackSegment.hypot2(0.0, .nan).isNaN)
    #expect(TrackSegment.hypot2(.nan, .nan).isNaN)

    // IEEE-754: hypot(±inf, anything including NaN) == +inf.
    #expect(TrackSegment.hypot2(.infinity, .nan) == .infinity)
    #expect(TrackSegment.hypot2(.nan, -.infinity) == .infinity)
    #expect(TrackSegment.hypot2(-.infinity, 0.0) == .infinity)
    #expect(TrackSegment.hypot2(1.0, .infinity) == .infinity)

    // Signed zero and standard Pythagorean triples.
    let zeroHyp = TrackSegment.hypot2(-0.0, -0.0)
    #expect(zeroHyp == 0.0 && zeroHyp.sign == .plus)
    #expect(abs(TrackSegment.hypot2(-3.0, 4.0) - 5.0) < 1e-12)

    // Extreme magnitudes must not overflow or underflow.
    let huge = TrackSegment.hypot2(3e200, 4e200)
    #expect(huge.isFinite && abs(huge / 5e200 - 1.0) < 1e-12)
    let tiny = TrackSegment.hypot2(3e-200, 4e-200)
    #expect(tiny > 0.0 && abs(tiny / 5e-200 - 1.0) < 1e-12)

    // OKLabColor.cubeRoot handles negative inputs, signed zeros, non-finite values, and extremes.
    #expect(abs(OKLabColor.cubeRoot(8.0) - 2.0) < 1e-12)
    #expect(abs(OKLabColor.cubeRoot(-8.0) + 2.0) < 1e-12)
    #expect(abs(OKLabColor.cubeRoot(-27.0) + 3.0) < 1e-12)
    let negZeroCube = OKLabColor.cubeRoot(-0.0)
    #expect(negZeroCube == 0.0 && negZeroCube.sign == .minus)
    #expect(OKLabColor.cubeRoot(.nan).isNaN)
    #expect(OKLabColor.cubeRoot(.infinity) == .infinity)
    #expect(OKLabColor.cubeRoot(-.infinity) == -.infinity)
    let hugeCube = OKLabColor.cubeRoot(1e201)
    #expect(hugeCube.isFinite && abs(hugeCube / 1e67 - 1.0) < 1e-12)
    let tinyCube = OKLabColor.cubeRoot(-1e-201)
    #expect(tinyCube < 0.0 && abs(tinyCube / -1e-67 - 1.0) < 1e-12)

    // Negative wide-gamut linear RGB channels round-trip through OKLab without NaN.
    let negLab = OKLabColor.linearToOKLab(r: -0.25, g: 0.5, b: -0.1)
    #expect(negLab.l.isFinite && negLab.a.isFinite && negLab.b.isFinite)
    let roundTrip = OKLabColor.oklabToLinear(l: negLab.l, a: negLab.a, b: negLab.b)
    #expect(abs(roundTrip.r - (-0.25)) < 1e-6)
    #expect(abs(roundTrip.g - 0.5) < 1e-6)
    #expect(abs(roundTrip.b - (-0.1)) < 1e-6)
  }
}
