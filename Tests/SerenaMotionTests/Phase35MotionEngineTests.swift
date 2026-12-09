import SerenaCore
import SerenaLayout
import SerenaMotion
import Testing

@Suite("Phase 35 SerenaMotion Engine")
struct Phase35MotionEngineTests {
  @Test("Lazy track allocation: static nodes allocate zero AnimationStore tracks")
  func lazyTrackAllocationZeroStaticOverhead() {
    var scene = MotionScene(capacity: 512)
    var targets: [SceneTargetNode] = []
    targets.reserveCapacity(500)
    for i in 1...500 {
      targets.append(
        SceneTargetNode(
          id: MotionNodeID(UInt64(i)),
          rect: LayoutRect(x: Float(i * 10), y: 0, width: 40, height: 20),
          opacity: 1.0,
          scale: SIMD2(1.0, 1.0),
          cornerRadii: SIMD4(repeating: 6.0),
          fill: Color.srgb(red: 0.2, green: 0.5, blue: 0.9),
          borderColor: .white,
          borderWidth: 1.0,
          transition: .identity,
          animation: .spring(.snappy)
        )
      )
    }
    scene.commit(targets: targets, at: 0.0, animateInsertions: false)
    #expect(scene.mountedCount == 500)
    #expect(scene.store.trackCount == 0)
    #expect(scene.store.activeTrackCount == 0)

    // Instant update still allocates 0 tracks.
    targets[0].offset = SIMD2(24.0, -12.0)
    targets[0].animation = .instant
    scene.commit(targets: targets, at: 0.016, animateInsertions: false)
    #expect(scene.store.trackCount == 0)
    #expect(scene.presentedNode(id: 1)?.offset == SIMD2(24.0, -12.0))

    // Animated change on one property allocates ONLY that property's tracks.
    targets[0].offset = SIMD2(80.0, 40.0)
    targets[0].animation = .spring(.snappy)
    scene.commit(targets: targets, at: 0.032, animateInsertions: false)
    #expect(scene.store.trackCount == 2)
    #expect(scene.store.activeTrackCount == 2)
  }

  private static func makeFullTarget(
    id: MotionNodeID,
    shifted: Bool
  ) -> SceneTargetNode {
    if !shifted {
      return SceneTargetNode(
        id: id,
        rect: LayoutRect(x: 10, y: 20, width: 100, height: 60),
        opacity: 1.0,
        scale: SIMD2(1.0, 1.0),
        rotation: 0.0,
        offset: .zero,
        cornerRadii: SIMD4(-4.0, 8.0, -12.0, 2.0),
        blur: 0.0,
        backdropBlur: 0.0,
        fill: Color.srgb(red: 0.1, green: 0.2, blue: 0.8),
        borderColor: Color.srgb(red: 0.8, green: 0.1, blue: 0.1),
        borderWidth: 1.0,
        shadowColor: Color.srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.2),
        shadowSigma: 2.0,
        shadowOffset: SIMD2(0.0, 2.0),
        transition: .identity,
        animation: .spring(.smooth)
      )
    }
    return SceneTargetNode(
      id: id,
      rect: LayoutRect(x: 90, y: 60, width: 140, height: 80),
      opacity: 0.5,
      scale: SIMD2(1.8, 0.6),
      rotation: 1.2,
      offset: SIMD2(60.0, -40.0),
      cornerRadii: SIMD4(-18.0, 20.0, 0.0, 14.0),
      blur: 8.0,
      backdropBlur: 12.0,
      fill: Color.srgb(red: 0.9, green: 0.3, blue: 0.2),
      borderColor: Color.srgb(red: 0.1, green: 0.9, blue: 0.2),
      borderWidth: 6.0,
      shadowColor: Color.srgb(red: 0.0, green: 0.0, blue: 0.2, alpha: 0.8),
      shadowSigma: 16.0,
      shadowOffset: SIMD2(10.0, 18.0),
      transition: .identity,
      animation: .spring(.smooth)
    )
  }

  @Test("MotionTrace proves C1 velocity continuity across mid-flight retargets for all properties")
  func c1VelocityContinuityAllProperties() {
    var scene = MotionScene(capacity: 8)
    let id: MotionNodeID = 7
    let base = Self.makeFullTarget(id: id, shifted: false)
    let targetA = Self.makeFullTarget(id: id, shifted: true)
    scene.commit(targets: [base], at: 0.0, animateInsertions: false)
    scene.commit(targets: [targetA], at: 0.0, animateInsertions: false)

    let auditedProps: [MotionProperty] = [
      .scale, .scaleY, .rotation, .offsetX, .offsetY,
      .cornerRadius, .cornerRadiusTR, .cornerRadiusBR, .cornerRadiusBL,
      .borderWidth, .shadowSigma, .shadowOffsetX, .shadowOffsetY, .backdropBlur,
    ]
    var trace = MotionTrace(hz: 120.0)
    _ = scene.tick(at: 0.08)
    let midBefore = scene.presentedNode(id: id)
    // Squircle signs preserved mid-flight (corner 0 negative; corner 2 shrinking to 0 negative).
    #expect((midBefore?.cornerRadii.x ?? 0.0) < -4.0)
    #expect((midBefore?.cornerRadii.z ?? 0.0) < 0.0)
    for prop in auditedProps {
      let v = scene.store.value(node: id, property: prop) ?? .nan
      let vel = scene.store.velocity(node: id, property: prop) ?? .nan
      trace.recordSample(at: 0.08, node: id, property: prop, value: v, velocity: vel)
    }

    // Mid-flight retarget back toward base.
    scene.commit(targets: [base], at: 0.08, animateInsertions: false)
    for prop in auditedProps {
      let v = scene.store.value(node: id, property: prop) ?? .nan
      let vel = scene.store.velocity(node: id, property: prop) ?? .nan
      trace.recordSample(at: 0.08, node: id, property: prop, value: v, velocity: vel)
      #expect(
        trace.maxVelocityJump(node: id, property: prop) < 1e-6,
        "Velocity discontinuity on \(prop)"
      )
    }

    _ = scene.tick(at: 3.0)
    let settled = scene.presentedNode(id: id)
    #expect(settled?.scale == base.scale)
    #expect(settled?.offset == base.offset)
    #expect(settled?.borderWidth == base.borderWidth)
    #expect(settled?.shadowSigma == base.shadowSigma)
    #expect(settled?.backdropBlur == base.backdropBlur)
  }

  @Test("Delay, repeatCount (autoreversing and non-autoreversing), and repeatForever")
  func delayAndRepeatModes() {
    var store = AnimationStore(capacity: 16)
    let id1: MotionNodeID = 1
    let id2: MotionNodeID = 2
    let id3: MotionNodeID = 3

    // 1. Delay: stays active during delay window, moves after delay elapses.
    store.set(node: id1, property: .x, value: 0.0, at: 0.0)
    store.animate(
      node: id1,
      property: .x,
      to: 100.0,
      spec: MotionAnimationSpec(curve: .linear(duration: 0.2), delay: 0.1),
      at: 0.0
    )
    #expect(store.isActive(node: id1, property: .x) == true)
    _ = store.tick(at: 0.05)
    #expect(store.value(node: id1, property: .x) == 0.0)
    #expect(store.isActive(node: id1, property: .x) == true)
    _ = store.tick(at: 0.20)
    #expect(abs((store.value(node: id1, property: .x) ?? 0.0) - 50.0) < 1e-3)
    _ = store.tick(at: 0.35)
    #expect(store.value(node: id1, property: .x) == 100.0)
    #expect(store.isActive(node: id1, property: .x) == false)

    // 2. repeatCount(3, autoreverses: true): 0->100 (0..0.1), 100->0 (0.1..0.2), 0->100 (0.2..0.3).
    var repStore = AnimationStore(capacity: 8)
    repStore.set(node: id2, property: .x, value: 0.0, at: 0.0)
    repStore.animate(
      node: id2,
      property: .x,
      to: 100.0,
      spec: MotionAnimationSpec(
        curve: .linear(duration: 0.1), repeatCount: 3, autoreverses: true
      ),
      at: 0.0
    )
    _ = repStore.tick(at: 0.05)
    #expect(abs((repStore.value(node: id2, property: .x) ?? 0.0) - 50.0) < 1.0)
    _ = repStore.tick(at: 0.15)
    #expect(abs((repStore.value(node: id2, property: .x) ?? 0.0) - 50.0) < 1.0)
    #expect((repStore.velocity(node: id2, property: .x) ?? 0.0) < 0.0)
    _ = repStore.tick(at: 0.25)
    #expect((repStore.velocity(node: id2, property: .x) ?? 0.0) > 0.0)
    _ = repStore.tick(at: 0.35)
    #expect(repStore.value(node: id2, property: .x) == 100.0)
    #expect(repStore.isActive(node: id2, property: .x) == false)

    // 3. repeatCount(3, autoreverses: false) & repeatForever(autoreverses: true).
    var nonRevStore = AnimationStore(capacity: 8)
    nonRevStore.set(node: id2, property: .y, value: 0.0, at: 0.0)
    nonRevStore.animate(
      node: id2,
      property: .y,
      to: 100.0,
      spec: MotionAnimationSpec(
        curve: .linear(duration: 0.1), repeatCount: 3, autoreverses: false
      ),
      at: 0.0
    )
    _ = nonRevStore.tick(at: 0.15)
    #expect((nonRevStore.velocity(node: id2, property: .y) ?? 0.0) > 0.0)
    _ = nonRevStore.tick(at: 0.35)
    #expect(nonRevStore.isActive(node: id2, property: .y) == false)

    nonRevStore.set(node: id3, property: .opacity, value: 0.2, at: 0.35)
    nonRevStore.animate(
      node: id3,
      property: .opacity,
      to: 1.0,
      spec: MotionAnimationSpec(
        curve: .linear(duration: 0.2), repeatForever: true, autoreverses: true
      ),
      at: 0.35
    )
    let foreverTick = nonRevStore.tick(at: 10.5)
    #expect(foreverTick)
    #expect(nonRevStore.isActive(node: id3, property: .opacity) == true)
  }

  @Test("Additive and Proportional blend modes preserve C1 continuity and CSS reversing shortening")
  func additiveAndProportionalBlends() {
    // 1. Additive blend: continuous position & velocity when stacking deltas; bounded <= 8 layers.
    var store = AnimationStore(capacity: 8)
    let id: MotionNodeID = 10
    store.set(node: id, property: .x, value: 0.0, at: 0.0)
    store.animate(
      node: id, property: .x, to: 100.0,
      spec: MotionAnimationSpec(curve: .spring(.smooth), blend: .additive), at: 0.0
    )
    _ = store.tick(at: 0.08)
    let posBefore = store.value(node: id, property: .x) ?? .nan
    let velBefore = store.velocity(node: id, property: .x) ?? .nan

    for step in 1...10 {
      store.animate(
        node: id, property: .x, to: 100.0 + Double(step) * 20.0,
        spec: MotionAnimationSpec(curve: .spring(.snappy), blend: .additive),
        at: 0.08 + Double(step - 1) * 0.01
      )
      if step == 1 {
        let posAfter = store.value(node: id, property: .x) ?? .nan
        let velAfter = store.velocity(node: id, property: .x) ?? .nan
        #expect(abs(posAfter - posBefore) < 1e-6)
        #expect(abs(velAfter - velBefore) < 1e-6)
      }
    }
    _ = store.tick(at: 3.0)
    #expect(abs((store.value(node: id, property: .x) ?? 0.0) - 300.0) < 1e-4)
    #expect(store.isActive(node: id, property: .x) == false)

    // 2. Proportional blend: reversing from 25% of 1.0s linear finishes in ~0.25s, not 1.0s!
    var propStore = AnimationStore(capacity: 8)
    let pID: MotionNodeID = 20
    propStore.set(node: pID, property: .x, value: 0.0, at: 0.0)
    propStore.animate(
      node: pID, property: .x, to: 100.0,
      spec: MotionAnimationSpec(curve: .linear(duration: 1.0), blend: .proportional), at: 0.0
    )
    _ = propStore.tick(at: 0.25)
    #expect(abs((propStore.value(node: pID, property: .x) ?? 0.0) - 25.0) < 1e-3)
    propStore.animate(
      node: pID, property: .x, to: 0.0,
      spec: MotionAnimationSpec(curve: .linear(duration: 1.0), blend: .proportional), at: 0.25
    )
    _ = propStore.tick(at: 0.51)
    #expect(propStore.isActive(node: pID, property: .x) == false)
    #expect(abs((propStore.value(node: pID, property: .x) ?? 99.0)) < 1e-3)
  }
}

extension Phase35MotionEngineTests {
  @Test("MotionCompletionEvent distinguishes .logicallyComplete vs .removed and immediate no-op")
  func completionCriteriaLogicallyCompleteVsRemoved() {
    var store = AnimationStore(capacity: 8)
    let id1: MotionNodeID = 1
    let id2: MotionNodeID = 2
    let spring = Spring(duration: 0.35, bounce: 0.0)

    store.set(node: id1, property: .x, value: 0.0, at: 0.0)
    store.set(node: id2, property: .x, value: 0.0, at: 0.0)
    store.animate(
      node: id1, property: .x, to: 100.0,
      spec: MotionAnimationSpec(
        curve: .spring(spring), completionToken: 101, completionCriteria: .logicallyComplete
      ),
      at: 0.0
    )
    store.animate(
      node: id2, property: .x, to: 100.0,
      spec: MotionAnimationSpec(
        curve: .spring(spring), completionToken: 202, completionCriteria: .removed
      ),
      at: 0.0
    )

    var logicalTime: Double?
    var removedTime: Double?
    for step in 1...240 {
      let t = Double(step) / 120.0
      _ = store.tick(at: t)
      for ev in store.drainCompletionEvents() {
        #expect(ev.finished)
        if ev.token == 101 { logicalTime = t }
        if ev.token == 202 { removedTime = t }
      }
    }
    #expect(logicalTime != nil && removedTime != nil)
    #expect((logicalTime ?? 99.0) < (removedTime ?? 0.0))

    // Zero-track commit in MotionScene emits immediate completion.
    var scene = MotionScene(capacity: 8)
    let target = SceneTargetNode(
      id: 9, rect: LayoutRect(x: 0, y: 0, width: 40, height: 40), transition: .identity
    )
    scene.commit(targets: [target], at: 0.0, animateInsertions: false, completionTokens: [999])
    let immediate = scene.drainCompletionEvents()
    #expect(immediate == [MotionCompletionEvent(token: 999, finished: true)])
  }

  @Test("VelocityTracker computes 20-sample least-squares velocity and resets on 40 ms stop-gap")
  func velocityTrackerLeastSquaresAndStopGap() {
    var tracker = VelocityTracker()
    for i in 0..<10 {
      let t = Double(i) * 0.008  // 125 Hz over 72 ms
      tracker.addSample(position: SIMD2(400.0 * t, -250.0 * t), at: t)
    }
    let vel = tracker.velocity(at: 0.072)
    #expect(abs(vel.x - 400.0) < 1e-3)
    #expect(abs(vel.y - (-250.0)) < 1e-3)

    // 45 ms pause at reference time zeroes velocity.
    #expect(tracker.velocity(at: 0.120) == .zero)

    // Adding a sample after a >= 40 ms gap resets prior history.
    tracker.addSample(position: SIMD2(100.0, 100.0), at: 0.200)
    #expect(tracker.sampleCount == 1)
    #expect(tracker.velocity(at: 0.200) == .zero)
    tracker.addSample(position: SIMD2(110.0, 100.0), at: 0.210)
    #expect(abs(tracker.velocity(at: 0.210).x - 1_000.0) < 1e-3)
  }

  @Test("LoopSpec, Stagger, and KeyframeTrack (Linear, Spring, Cubic Catmull-Rom C1, Move)")
  func loopsStaggerAndKeyframes() {
    // 1. LoopSpec with fps quantization & reducedMotion fallback.
    let loop = LoopSpec(
      property: .opacity, from: 0.2, to: 1.0, duration: 1.0,
      waveform: .triangle, autoreverses: true, fps: 4.0
    )
    #expect(abs(loop.sample(at: 0.0) - 0.2) < 1e-6)
    #expect(abs(loop.sample(at: 0.10) - 0.2) < 1e-6)  // Quantized to t=0.0 at 4 fps
    #expect(abs(loop.sample(at: 0.26) - 0.6) < 1e-6)  // Quantized to t=0.25 -> u=0.25 -> 0.5
    #expect(loop.sample(at: 0.26, reducedMotion: true) == 1.0)

    // 2. Stagger orderings (.first, .last, .center, .index) + cap.
    let firstStagger = Stagger(step: 0.05, order: .first)
    #expect(abs(firstStagger.delay(for: 0, count: 4) - 0.0) < 1e-6)
    #expect(abs(firstStagger.delay(for: 3, count: 4) - 0.15) < 1e-6)

    let lastStagger = Stagger(step: 0.05, order: .last)
    #expect(abs(lastStagger.delay(for: 3, count: 4) - 0.0) < 1e-6)
    #expect(abs(lastStagger.delay(for: 0, count: 4) - 0.15) < 1e-6)

    let centerStagger = Stagger(step: 0.05, order: .center)
    #expect(centerStagger.delay(for: 1, count: 3) == 0.0)
    let c0 = centerStagger.delay(for: 0, count: 3)
    let c2 = centerStagger.delay(for: 2, count: 3)
    #expect(abs(c0 - c2) < 1e-6)

    let anchorStagger = Stagger(step: 0.05, order: .index(1), maxTotalDelay: 0.08)
    #expect(anchorStagger.delay(for: 1, count: 5) == 0.0)
    #expect(abs(anchorStagger.delay(for: 4, count: 5) - 0.08) < 1e-6)

    // 3. Keyframes: Linear, Spring, Catmull-Rom C1 Cubic, and Move.
    let cubicTrack = ScalarKeyframeTrack(
      initialValue: 0.0,
      keyframes: [
        .cubic(100.0, duration: 0.4),
        .cubic(40.0, duration: 0.4),
      ]
    )
    let leftKnot = cubicTrack.sample(at: 0.4 - 1e-6)
    let rightKnot = cubicTrack.sample(at: 0.4 + 1e-6)
    #expect(abs(leftKnot.value - 100.0) < 1e-3)
    #expect(abs(rightKnot.value - 100.0) < 1e-3)
    #expect(abs(leftKnot.velocity - rightKnot.velocity) < 1e-2)

    struct KeyframePayload: Sendable {
      var x: Double
      var scale: SIMD2<Double>
    }
    let trackX = KeyframeTrack(\KeyframePayload.x) {
      LinearKeyframe(50.0, duration: 0.2)
      MoveKeyframe(100.0)
      SpringKeyframe(200.0, duration: 0.4, spring: .snappy)
    }
    let trackS = KeyframeTrack(\KeyframePayload.scale) {
      LinearKeyframe(SIMD2(2.0, 0.5), duration: 0.6)
    }
    let initial = KeyframePayload(x: 0.0, scale: SIMD2(1.0, 1.0))
    let timeline = KeyframeTimeline(
      initialValue: initial,
      tracks: [trackX.compile(initialRoot: initial), trackS.compile(initialRoot: initial)]
    )
    #expect(abs(timeline.value(time: 0.1).x - 25.0) < 1e-3)
    #expect(timeline.value(time: 0.21).x >= 100.0)
    #expect(abs(timeline.value(time: 0.3).scale.x - 1.5) < 1e-3)
  }

  @Test("Separate enter/exit endpoints, node-relative offsetFraction, and commitExitAnimation")
  func asymmetricEndpointsOffsetFractionAndExitOverride() {
    var scene = MotionScene(capacity: 8)
    let id: MotionNodeID = 42
    let rect = LayoutRect(x: 100, y: 50, width: 40, height: 24)
    let slide = Transition(
      enter: TransitionEndpoint(
        opacity: 1.0, offsetFraction: SIMD2(-1.0, 0.0), curve: .linear(duration: 0.2)
      ),
      exit: TransitionEndpoint(
        opacity: 1.0, offsetFraction: SIMD2(1.0, 0.0)
      )
    )
    let target = SceneTargetNode(id: id, rect: rect, transition: slide)

    // Commit 1 mounts entering from leading (-40 pt, exact node width!).
    scene.commit(targets: [target], at: 0.0, animateInsertions: true)
    #expect(abs((scene.presentedNode(id: id)?.rect.x ?? 0.0) - 60.0) < 1e-3)
    _ = scene.tick(at: 0.25)
    #expect(scene.phase(of: id) == .present)

    // Commit 2 removes with slow exit override (.easeOut 0.6s) -> exits toward trailing (+40 pt)!
    scene.commit(
      targets: [],
      at: 0.25,
      exitAnimation: MotionAnimationSpec(curve: .linear(duration: 0.6))
    )
    #expect(scene.phase(of: id) == .exiting)
    _ = scene.tick(at: 0.55)
    #expect(scene.phase(of: id) == .exiting)
    #expect((scene.presentedNode(id: id)?.rect.x ?? 0.0) > 105.0)
    _ = scene.tick(at: 0.90)
    #expect(scene.mountedCount == 0)

    // Re-mount and remove with `exitAnimation: .instant` (withAnimation(nil)) -> instant unmount!
    scene.commit(targets: [target], at: 1.0, animateInsertions: false)
    #expect(scene.mountedCount == 1)
    scene.commit(targets: [], at: 1.1, exitAnimation: .instant)
    #expect(scene.mountedCount == 0)
  }
}
