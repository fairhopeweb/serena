import SerenaCore
import SerenaLayout
import SerenaMotion
import Testing

@Suite("SerenaMotion Scene, Scroll & Trace")
struct MotionSceneTests {
  @Test("MotionScene enter, revive, and exit presence lifecycle keeps exiting nodes mounted")
  func motionScenePresenceLifecycle() {
    var scene = MotionScene(capacity: 8)
    let modalID: MotionNodeID = 100
    let transition = Transition(
      opacity: 0.0,
      scale: 0.9,
      offset: SIMD2(0.0, 16.0),
      blur: 4.0,
      enterCurve: .linear(duration: 0.2),
      exitCurve: .linear(duration: 0.2)
    )
    let baseRect = LayoutRect(x: 40, y: 50, width: 200, height: 120)
    let target = SceneTargetNode(id: modalID, rect: baseRect, transition: transition)

    scene.commit(targets: [target], at: 0.0)
    #expect(scene.phase(of: modalID) == .entering)
    let startPresented = scene.presentedNode(id: modalID)
    #expect(abs((startPresented?.opacity ?? -1.0) - 0.0) < 1e-6)
    #expect(abs((startPresented?.scale.x ?? -1.0) - 0.9) < 1e-6)
    #expect(abs((startPresented?.scale.y ?? -1.0) - 0.9) < 1e-6)
    #expect(abs((startPresented?.rect.y ?? 0.0) - 66.0) < 1e-4)
    #expect(abs((startPresented?.blur ?? -1.0) - 4.0) < 1e-6)

    let enterMidActive = scene.tick(at: 0.1)
    #expect(enterMidActive)
    #expect(abs((scene.presentedNode(id: modalID)?.opacity ?? 0.0) - 0.5) < 1e-4)

    let enterDoneActive = scene.tick(at: 0.25)
    #expect(!enterDoneActive)
    #expect(scene.phase(of: modalID) == .present)
    #expect(scene.presentedNode(id: modalID)?.rect == baseRect)

    // Remove -> stays mounted in .exiting, then revives mid-exit without unmounting.
    scene.commit(targets: [], at: 0.30)
    #expect(scene.phase(of: modalID) == .exiting)
    #expect(scene.mountedCount == 1)
    let exitMidActive = scene.tick(at: 0.40)
    #expect(exitMidActive)
    #expect(abs((scene.presentedNode(id: modalID)?.opacity ?? 0.0) - 0.5) < 1e-3)

    scene.commit(targets: [target], at: 0.40)
    #expect(scene.phase(of: modalID) == .entering)
    #expect(scene.exitingCount == 0)
    #expect(scene.drainExitedNodes().isEmpty)
    _ = scene.tick(at: 0.70)
    #expect(scene.phase(of: modalID) == .present)

    // Second removal settles and unmounts cleanly.
    scene.commit(targets: [], at: 0.80)
    let exitStillActive = scene.tick(at: 0.90)
    #expect(exitStillActive)
    let exitDoneActive = scene.tick(at: 1.05)
    #expect(!exitDoneActive)
    #expect(scene.mountedCount == 0)
    #expect(scene.presentedNode(id: modalID) == nil)
    #expect(scene.drainExitedNodes() == [modalID])
  }

  @Test("MotionScene reduced-motion mode replaces spatial transforms with opacity fade fallback")
  func motionSceneReducedMotion() {
    var scene = MotionScene(capacity: 8, reducedMotion: true, reducedFadeDuration: 0.16)
    let id: MotionNodeID = 11
    let transition = Transition(
      opacity: 0.0,
      scale: 0.85,
      offset: SIMD2(0.0, 24.0),
      blur: 6.0,
      enterCurve: .spring(.bouncy),
      exitCurve: .spring(.bouncy)
    )
    let r1 = LayoutRect(x: 0, y: 0, width: 100, height: 40)
    let r2 = LayoutRect(x: 120, y: 80, width: 160, height: 40)

    scene.commit(targets: [SceneTargetNode(id: id, rect: r1, transition: transition)], at: 0.0)
    let fadeActive = scene.tick(at: 0.08)
    #expect(fadeActive)
    let mid = scene.presentedNode(id: id)
    #expect((mid?.opacity ?? 0.0) > 0.1 && (mid?.opacity ?? 1.0) < 0.9)
    #expect(mid?.scale == SIMD2(1.0, 1.0))
    #expect(mid?.rect == r1)
    #expect(mid?.blur == 0.0)

    _ = scene.tick(at: 0.25)
    scene.commit(targets: [SceneTargetNode(id: id, rect: r2, transition: transition)], at: 0.30)
    #expect(scene.presentedNode(id: id)?.rect == r2)
  }

  @Test("ScrollPhysics handles fling deceleration, overscroll bounce-back, and axis locking")
  func scrollPhysicsFlingAndBounce() {
    var scroll = ScrollPhysics(
      contentSize: SIMD2(400.0, 2000.0),
      viewportSize: SIMD2(400.0, 600.0),
      decay: .normal,
      bounceSpring: .snappy,
      axisLock: .vertical
    )

    scroll.fling(velocity: SIMD2(500.0, 800.0))
    #expect(scroll.velocity.x == 0.0)
    let expectedY = scroll.projectedOffset().y
    for _ in 0..<600 where !scroll.step(dt: 1.0 / 120.0) {
      break
    }
    #expect(!scroll.isAnimating)
    #expect(abs(scroll.offset.y - expectedY) < 1.0)

    scroll.offset = SIMD2(0.0, 1300.0)
    scroll.fling(velocity: SIMD2(0.0, 2500.0))
    var sawOverscroll = false
    for _ in 0..<400 {
      let active = scroll.step(dt: 1.0 / 120.0)
      if scroll.offset.y > scroll.maxOffset.y + 1.0 {
        sawOverscroll = true
      }
      if !active {
        break
      }
    }
    #expect(sawOverscroll)
    #expect(!scroll.isOverscrolled)
    #expect(abs(scroll.offset.y - scroll.maxOffset.y) < 0.1)

    scroll.offset = .zero
    scroll.beginDrag()
    scroll.drag(by: SIMD2(40.0, -120.0))
    #expect(scroll.offset.x == 0.0)
    #expect(scroll.offset.y < 0.0 && scroll.offset.y > -120.0)
    scroll.endDrag(velocity: .zero)
    for _ in 0..<300 where !scroll.step(dt: 1.0 / 120.0) {
      break
    }
    #expect(abs(scroll.offset.y) < 0.1)
    #expect(!scroll.isAnimating)
  }

  @Test("MotionTrace emits valid motion-lint JSONL for smooth animated scenes")
  func motionTraceJSONLExport() {
    var scene = MotionScene(capacity: 8)
    let nodeID: MotionNodeID = 5
    let r1 = LayoutRect(x: 0, y: 0, width: 100, height: 40)
    let r2 = LayoutRect(x: 200, y: 0, width: 100, height: 40)

    scene.commit(
      targets: [SceneTargetNode(id: nodeID, rect: r1)], at: 0.0, animateInsertions: false)
    scene.commit(
      targets: [SceneTargetNode(id: nodeID, rect: r2, layoutCurve: .spring(.smooth))],
      at: 0.0
    )

    var smoothTrace = MotionTrace(launch: "card-slide", width: 800, height: 600, hz: 120, scale: 2)
    for frame in 0..<24 {
      let t = Double(frame) / 120.0
      _ = scene.tick(at: t)
      smoothTrace.recordFrame(
        at: t, nodes: scene.presentedNodes(), exited: scene.drainExitedNodes())
    }

    let lines = smoothTrace.toJSONL().split(separator: "\n")
    #expect(lines.count == 25)
    #expect(lines[0].contains("\"type\":\"header\""))
    #expect(lines[0].contains("\"launch\":\"card-slide\""))
    #expect(lines[0].contains("\"platform\":\"serena\""))
    #expect(lines[1].contains("\"id\":5"))
    #expect(lines[1].contains("\"p\":\"present\""))
    #expect(!smoothTrace.hasHitch(maxFrameDelta: 0.0125, maxVelocityJump: 800.0))
  }

  @Test("MotionTrace detects velocity pops, retarget continuity, and frame hitches")
  func motionTraceContinuityChecks() {
    let nodeID: MotionNodeID = 5
    var retargetTrace = MotionTrace()
    retargetTrace.recordSample(at: 0.08, node: nodeID, property: .x, value: 42.0, velocity: 350.0)
    retargetTrace.recordSample(at: 0.08, node: nodeID, property: .x, value: 42.0, velocity: 350.0)
    #expect(retargetTrace.maxVelocityJump(node: nodeID, property: .x) == 0.0)
    #expect(!retargetTrace.hasHitch(node: nodeID, property: .x, velocityThreshold: 1.0))

    let makeNode: (Float) -> PresentedNode = { x in
      PresentedNode(
        id: nodeID,
        rect: LayoutRect(x: x, y: 0, width: 100, height: 40),
        opacity: 1,
        scale: SIMD2(1, 1),
        rotation: 0,
        blur: 0,
        phase: .present
      )
    }
    var popTrace = MotionTrace(hz: 120)
    popTrace.recordFrame(at: 0.0, nodes: [makeNode(0)])
    popTrace.recordFrame(at: 1.0 / 120.0, nodes: [makeNode(2)])
    popTrace.recordFrame(at: 2.0 / 120.0, nodes: [makeNode(80)])
    #expect(popTrace.maxVelocityJump(node: nodeID, property: .x) > 5_000.0)
    #expect(popTrace.hasHitch(node: nodeID, property: .x, velocityThreshold: 1_000.0))

    popTrace.recordFrame(at: 0.10, nodes: [makeNode(200)])
    #expect(popTrace.hasHitch())
  }

  @Test("Edge cases: overdamped springs, instant curves, delay override, and automatic axis lock")
  func edgeCasesCoverage() {
    var store = AnimationStore(capacity: 8)
    let id: MotionNodeID = 55

    store.set(node: id, property: .cornerRadius, value: 0.0, at: 0.0)
    store.animate(
      node: id,
      property: .cornerRadius,
      to: 16.0,
      curve: .spring(Spring(duration: 0.25, bounce: -0.4)),
      at: 0.0
    )
    for step in 1...40 {
      _ = store.tick(at: Double(step) / 120.0)
      let r = store.value(node: id, property: .cornerRadius) ?? 0.0
      #expect(r >= 0.0 && r <= 16.001)
    }
    let stillActive = store.tick(at: 3.0)
    #expect(!stillActive)

    store.clearSettledEvents()
    store.animate(node: id, property: .cornerRadius, to: 4.0, curve: .instant, at: 3.0)
    var drainedCount = 0
    store.drainSettledEvents { event in
      drainedCount += 1
      #expect(event == SettledEvent(node: id, property: .cornerRadius, value: 4.0))
    }
    #expect(drainedCount == 1)

    store.set(node: id, property: .blur, value: 0.0, at: 0.0)
    store.animate(
      node: id, property: .blur, to: 20.0, curve: .linear(duration: 0.2), delay: 0.5, at: 0.0)
    store.animate(
      node: id, property: .blur, to: 5.0, curve: .linear(duration: 0.2), delay: 0.1, at: 0.0)
    _ = store.tick(at: 0.4)
    #expect(store.value(node: id, property: .blur) == 5.0)

    var autoScroll = ScrollPhysics(
      contentSize: SIMD2(1000.0, 1000.0),
      viewportSize: SIMD2(400.0, 400.0),
      axisLock: .automatic
    )
    autoScroll.beginDrag()
    autoScroll.drag(by: SIMD2(10.0, 1.0))
    autoScroll.drag(by: SIMD2(20.0, 15.0))
    #expect(autoScroll.offset.x == 30.0)
    #expect(autoScroll.offset.y == 0.0)
  }
}
