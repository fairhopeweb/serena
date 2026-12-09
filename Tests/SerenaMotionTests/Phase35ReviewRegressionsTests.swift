import SerenaCore
import SerenaLayout
import SerenaMotion
import Testing

@Suite("Phase 35 Review Blocker Regressions (SerenaMotion)")
struct Phase35MotionReviewRegressionsTests {
  @Test(
    "Blocker 1: repeatForever, repeatCount(Int.max), and LoopSpec stay O(1) and finite at 1e308"
  )
  func repeatOverflowAndLoopLargeTimeSafety() {
    // 1. repeatForever ticked at 1e18 and Double.greatestFiniteMagnitude never traps/NaNs.
    var infStore = AnimationStore(capacity: 4)
    let id1: MotionNodeID = 1
    infStore.set(node: id1, property: .x, value: 0.0)
    infStore.animate(
      node: id1,
      property: .x,
      to: 100.0,
      spec: MotionAnimationSpec(
        curve: .linear(duration: 0.2),
        repeatForever: true,
        autoreverses: true
      ),
      at: 0.0
    )
    _ = infStore.tick(at: 1e18)
    let v1 = infStore.value(node: id1, property: .x) ?? .nan
    #expect(v1.isFinite && v1 >= 0.0 && v1 <= 100.0)
    #expect(infStore.isActive(node: id1, property: .x) == true)

    _ = infStore.tick(at: Double.greatestFiniteMagnitude)
    let vMax = infStore.value(node: id1, property: .x) ?? .nan
    #expect(vMax.isFinite && vMax >= 0.0 && vMax <= 100.0)
    #expect(infStore.isActive(node: id1, property: .x) == true)

    // 2. repeatCount(Int.max) ticked at 1e18 finishes in O(1) without looping or trapping.
    var hugeCountStore = AnimationStore(capacity: 4)
    let id2: MotionNodeID = 2
    hugeCountStore.set(node: id2, property: .x, value: 0.0)
    hugeCountStore.animate(
      node: id2,
      property: .x,
      to: 100.0,
      spec: MotionAnimationSpec(
        curve: .linear(duration: 0.2),
        repeatCount: Int.max,
        autoreverses: true
      ),
      at: 0.0
    )
    _ = hugeCountStore.tick(at: 1e18)
    let v2 = hugeCountStore.value(node: id2, property: .x) ?? .nan
    #expect(v2.isFinite && v2 >= 0.0 && v2 <= 100.0)
    #expect(hugeCountStore.isActive(node: id2, property: .x) == false)

    // 3. LoopSpec.sample at time = 1e308 with fps = 60 stays finite inside [min, max].
    let loop = LoopSpec(
      property: .opacity,
      from: 0.2,
      to: 0.9,
      duration: 0.5,
      waveform: .sine,
      autoreverses: true,
      phaseOffset: 0.3,
      fps: 60.0
    )
    let sampledHuge = loop.sample(at: 1e308, startTime: 0.0)
    #expect(sampledHuge.isFinite && sampledHuge >= 0.2 && sampledHuge <= 0.9)
    let sampledMax = loop.sample(at: Double.greatestFiniteMagnitude, startTime: 0.0)
    #expect(sampledMax.isFinite && sampledMax >= 0.2 && sampledMax <= 0.9)
  }

  @Test(
    "Blocker 2: Delayed interruption cancels prior completion & primary settles during delay"
  )
  func delayedCompletionAndPrimarySettleDuringDelay() {
    var store = AnimationStore(capacity: 4)
    let id: MotionNodeID = 10
    store.set(node: id, property: .x, value: 0.0)

    // Active track tagged with completion token 101.
    store.animate(
      node: id,
      property: .x,
      to: 100.0,
      spec: MotionAnimationSpec(
        curve: .linear(duration: 0.2),
        completionToken: 101
      ),
      at: 0.0
    )
    _ = store.tick(at: 0.1)

    // Interrupt with an UNTAGGED delayed animation (delay: 0.5, completionToken: 0).
    store.animate(
      node: id,
      property: .x,
      to: 200.0,
      spec: MotionAnimationSpec(
        curve: .linear(duration: 0.2),
        delay: 0.5,
        completionToken: 0
      ),
      at: 0.1
    )
    let cancelEvents = store.drainCompletionEvents()
    #expect(cancelEvents.contains(MotionCompletionEvent(token: 101, finished: false)))

    // Primary settles at t = 0.2 while delayed animation doesn't fire until t = 0.6.
    _ = store.tick(at: 0.25)
    #expect(abs((store.value(node: id, property: .x) ?? 0.0) - 100.0) < 1e-6)
    #expect(abs(store.velocity(node: id, property: .x) ?? 1.0) < 1e-6)
    #expect(store.isActive(node: id, property: .x) == true)

    // Delayed animation runs 0.6..0.8 and must NOT re-emit token 101!
    _ = store.tick(at: 0.9)
    #expect(abs((store.value(node: id, property: .x) ?? 0.0) - 200.0) < 1e-4)
    #expect(store.drainCompletionEvents().isEmpty)
  }

  @Test("Blocker 2: Additive over repeating track, zero-vel decay, and >8 layers stay continuous")
  func additiveEdgeCasesAndOverflowContinuity() {
    // 1. Additive over repeating track falls back cleanly with zero zombie repeats.
    var repStore = AnimationStore(capacity: 4)
    let rID: MotionNodeID = 20
    repStore.set(node: rID, property: .x, value: 0.0)
    repStore.animate(
      node: rID,
      property: .x,
      to: 100.0,
      spec: MotionAnimationSpec(curve: .linear(duration: 0.2), repeatCount: 5, autoreverses: true),
      at: 0.0
    )
    _ = repStore.tick(at: 0.05)
    repStore.animate(
      node: rID,
      property: .x,
      to: 200.0,
      spec: MotionAnimationSpec(curve: .spring(.snappy), blend: .additive),
      at: 0.05
    )
    _ = repStore.tick(at: 2.0)
    #expect(repStore.isActive(node: rID, property: .x) == false)
    #expect(abs((repStore.value(node: rID, property: .x) ?? 0.0) - 200.0) < 1e-4)

    // 2. Additive .decay with v0 == 0 does not leave unresolved discontinuity.
    var decayStore = AnimationStore(capacity: 4)
    let dID: MotionNodeID = 21
    decayStore.set(node: dID, property: .x, value: 0.0)
    decayStore.animate(
      node: dID, property: .x, to: 100.0,
      spec: MotionAnimationSpec(curve: .spring(.smooth)), at: 0.0
    )
    _ = decayStore.tick(at: 0.05)
    decayStore.animate(
      node: dID, property: .x, to: 300.0,
      spec: MotionAnimationSpec(
        curve: .decay(DecayCurve(rate: 0.998)), initialVelocity: 0.0, blend: .additive
      ),
      at: 0.05
    )
    _ = decayStore.tick(at: 2.0)
    #expect(decayStore.isActive(node: dID, property: .x) == false)
    #expect((decayStore.value(node: dID, property: .x) ?? .nan).isFinite)

    // 3. > 8 simultaneous additive pushes fold oldest layer smoothly with C0 continuity.
    var stackStore = AnimationStore(capacity: 4)
    let sID: MotionNodeID = 22
    stackStore.set(node: sID, property: .x, value: 0.0)
    stackStore.animate(
      node: sID, property: .x, to: 50.0,
      spec: MotionAnimationSpec(curve: .spring(.smooth)), at: 0.0
    )
    for step in 1...12 {
      let t = Double(step) * 0.01
      _ = stackStore.tick(at: t)
      let before = stackStore.value(node: sID, property: .x) ?? .nan
      stackStore.animate(
        node: sID,
        property: .x,
        to: Double(step + 1) * 50.0,
        spec: MotionAnimationSpec(curve: .spring(.smooth), blend: .additive),
        at: t
      )
      let after = stackStore.value(node: sID, property: .x) ?? .nan
      #expect(abs(after - before) < 1e-6, "Jump on additive push \(step): \(before) -> \(after)")
    }
    _ = stackStore.tick(at: 4.0)
    #expect(abs((stackStore.value(node: sID, property: .x) ?? 0.0) - 650.0) < 1e-3)
  }

  @Test("Blocker 3 & Suggestion 2: Subnormal/non-finite keyframes and SceneTargetNode stay finite")
  func subnormalKeyframesAndSceneTargetSanitization() {
    let track = ScalarKeyframeTrack(
      initialValue: 0.0,
      keyframes: [
        ScalarKeyframe(target: 50.0, duration: .leastNonzeroMagnitude, kind: .linear),
        ScalarKeyframe(target: 100.0, duration: .leastNonzeroMagnitude, kind: .cubic),
        ScalarKeyframe(target: 120.0, duration: .nan, kind: .linear),
        ScalarKeyframe(target: 150.0, duration: 0.2, kind: .cubic),
        ScalarKeyframe(target: 200.0, duration: .infinity, kind: .linear),
      ]
    )
    let probeTimes: [Double] = [-.infinity, -1.0, 0.0, 1e-12, 0.1, 0.2, 10.0, .nan, .infinity]
    for t in probeTimes {
      let sample = track.sample(at: t)
      #expect(sample.value.isFinite, "Non-finite value at t=\(t)")
      #expect(sample.velocity.isFinite, "Non-finite velocity at t=\(t)")
    }
    // +.infinity clamps to final target rather than jumping back to initialValue.
    #expect(track.sample(at: .infinity).value == 200.0)

    // SceneTargetNode sanitizes all non-finite numeric fields.
    let target = SceneTargetNode(
      id: 99,
      rect: LayoutRect(x: 0, y: 0, width: 50, height: 50),
      opacity: .nan,
      scale: SIMD2(.nan, .infinity),
      rotation: .infinity,
      offset: SIMD2(-.infinity, .nan),
      cornerRadii: SIMD4(.nan, .infinity, -.infinity, 4.0),
      blur: .nan,
      backdropBlur: .infinity,
      borderWidth: -.infinity,
      shadowSigma: .nan,
      shadowOffset: SIMD2(.nan, .infinity)
    )
    #expect(target.opacity == 1.0)
    #expect(target.scale == SIMD2(1.0, 1.0))
    #expect(target.rotation == 0.0)
    #expect(target.offset == .zero)
    #expect(target.cornerRadii == SIMD4(0.0, 0.0, 0.0, 4.0))
    #expect(target.blur == 0.0)
    #expect(target.backdropBlur == 0.0)
    #expect(target.borderWidth == 0.0)
    #expect(target.shadowSigma == 0.0)
    #expect(target.shadowOffset == .zero)
  }
}
