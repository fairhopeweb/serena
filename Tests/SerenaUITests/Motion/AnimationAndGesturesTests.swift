import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import SerenaUI
import Testing

private func findAnimNode(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
  if node.key == key { return node }
  for child in node.children {
    if let match = findAnimNode(child, key: key) { return match }
  }
  return nil
}

@AppActor
private func sendPointer<V: View>(
  _ host: SerenaAppHost<V>,
  at pos: SIMD2<Float>,
  phase: PointerPhase,
  time: Double
) async throws {
  let ev = PointerEvent(position: pos, button: .primary, phase: phase, timestamp: time)
  try await host.dispatch(.pointer(ev))
}

@Suite("Animations, Transitions, Namespace, Gestures, & Interactions")
struct AnimationAndGesturesTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Animation presets, modifiers, reducedMotion, .animation(_:value:), and ContentTransition")
  @AppActor
  func animationsValueModifierAndContentTransition() async throws {
    let defaultSpring = Animation.default
    let fastEase = Animation.easeInOut(duration: 0.4).speed(2.0).delay(0.1).repeatCount(3)
    let forever = Animation.linear(duration: 0.5).repeatForever(autoreverses: false)
    #expect(!defaultSpring.motionCurve.isInstant)
    #expect(abs(fastEase.motionCurve.logicalDuration - 0.2) < 1e-6)
    #expect(fastEase.delaySeconds == 0.1 && fastEase.repeatCountValue == 3)
    #expect(forever.isRepeatingForever && !forever.autoreverses)
    #expect(Animation.snappy.motionCurve == .spring(.snappy))
    #expect(Animation.bouncy.motionCurve == .spring(.bouncy))
    #expect(Animation.smooth.motionCurve == .spring(.smooth))

    let model = Phase25AnimModel()
    let host = await SerenaAppHost.start(
      root: Phase25ValueAnimationView(model: model),
      width: 300,
      height: 200
    )
    _ = await host.commit(at: 0.0)
    #expect(findAnimNode(host.lowerDescriptor(), key: "val-anim-box")?.motion == nil)

    model.unrelatedTick += 1
    _ = await host.commit(at: 0.1)
    #expect(findAnimNode(host.lowerDescriptor(), key: "val-anim-box")?.motion == nil)

    model.valueFlag = true
    #expect(
      findAnimNode(host.lowerDescriptor(), key: "val-anim-box")?.motion
        == .easeInOut(duration: 0.3)
    )
    _ = await host.commit(at: 0.2)
    #expect(findAnimNode(host.lowerDescriptor(), key: "val-anim-box")?.motion == nil)

    model.numericValue = 2
    let numericDesc = try #require(findAnimNode(host.lowerDescriptor(), key: "numeric-text"))
    #expect(
      numericDesc.motion == .spring(.snappy)
        && numericDesc.textContentTransition == .numericTextUp
    )

    let reducedHost = await SerenaAppHost.start(
      root: Phase25ValueAnimationView(model: model),
      width: 300,
      height: 200,
      reducedMotion: true
    )
    _ = try await reducedHost.commitAndRender(at: 0.0)
    withAnimation(.spring(response: 0.6, dampingFraction: 0.7)) {
      model.valueFlag = false
    }
    _ = try await reducedHost.commitAndRender(at: 0.05)
    let reducedPresented = try #require(await reducedHost.presentedNode(forKey: "val-anim-box"))
    #expect(abs(reducedPresented.rect.width - 60) < 0.5)
  }

  @Test("AnyTransition presets, combined, asymmetric, and @Namespace matchedGeometryEffect")
  @AppActor
  func transitionsAndMatchedGeometry() async throws {
    let slide = AnyTransition.slide.motionTransition
    #expect(slide.enter.offsetFraction.x < 0 && slide.exit.offsetFraction.x > 0)

    let combo = AnyTransition.opacity
      .combined(with: .scale(scale: 0.5))
      .combined(with: .offset(x: 12, y: -6))
      .motionTransition
    #expect(combo.enter.opacity == 0.0)
    #expect(abs(combo.enter.scale.x - 0.5) < 1e-6 && abs(combo.enter.scale.y - 0.5) < 1e-6)
    #expect(combo.enter.offset == SIMD2(12, -6))

    let asym = AnyTransition.asymmetric(insertion: .move(edge: .top), removal: .opacity)
      .motionTransition
    #expect(asym.enter.offsetFraction.y < 0 && asym.exit.opacity == 0.0)

    let model = Phase25AnimModel()
    let host = await SerenaAppHost.start(
      root: Phase25MatchedGeometryScene(model: model),
      width: 320,
      height: 200
    )
    _ = await host.commit(at: 0.0)
    if host.needsCommit { _ = await host.commit(at: 0.01) }
    let sourceRect = try #require(host.layoutRect(forKey: "mg-source"))
    let followerRect = try #require(host.layoutRect(forKey: "mg-follower"))
    #expect(abs(followerRect.width - sourceRect.width) < 0.5)
    #expect(abs(followerRect.height - sourceRect.height) < 0.5)

    let leftHeroID = try #require(host.nodeID(forKey: "hero-node"))
    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
      model.heroOnRight = true
    }
    _ = try await host.commitAndRender(at: 0.05)
    let rightHeroID = try #require(host.nodeID(forKey: "hero-node"))
    #expect(leftHeroID == rightHeroID)
  }

  @Test("Tap, double-tap, LongPress, Drag, Magnify, and Rotate gestures")
  @AppActor
  func concreteGesturesDispatch() async throws {
    let model = Phase25GestureModel()
    let host = await SerenaAppHost.start(
      root: Phase25GesturesScene(model: model),
      width: 480,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)

    let tapRect = try #require(host.layoutRect(forKey: "g-tap"))
    let tapPt = SIMD2(tapRect.x + 10, tapRect.y + 10)
    try await sendPointer(host, at: tapPt, phase: .down, time: 0.1)
    try await sendPointer(host, at: tapPt, phase: .up, time: 0.15)
    #expect(model.taps == 1)

    let dblRect = try #require(host.layoutRect(forKey: "g-dbltap"))
    let dblPt = SIMD2(dblRect.x + 10, dblRect.y + 10)
    for t in [0.3, 0.45] {
      try await sendPointer(host, at: dblPt, phase: .down, time: t)
      try await sendPointer(host, at: dblPt, phase: .up, time: t + 0.05)
    }
    #expect(model.doubleTaps == 1)

    let lpRect = try #require(host.layoutRect(forKey: "g-long"))
    let lpPt = SIMD2(lpRect.x + 10, lpRect.y + 10)
    try await sendPointer(host, at: lpPt, phase: .down, time: 1.0)
    try await sendPointer(host, at: lpPt, phase: .up, time: 1.1)
    #expect(model.longPresses == 0)
    try await sendPointer(host, at: lpPt, phase: .down, time: 1.5)
    try await sendPointer(host, at: lpPt, phase: .up, time: 1.9)
    #expect(model.longPresses == 1)

    let dragRect = try #require(host.layoutRect(forKey: "g-drag"))
    let d0 = SIMD2(dragRect.x + 10, dragRect.y + 10)
    let d1 = SIMD2(dragRect.x + 50, dragRect.y + 22)
    try await sendPointer(host, at: d0, phase: .down, time: 2.0)
    try await sendPointer(host, at: d1, phase: .moved, time: 2.05)
    try await sendPointer(host, at: d1, phase: .up, time: 2.1)
    #expect(abs(model.dragTranslation.x - 40) < 0.5 && abs(model.dragTranslation.y - 12) < 0.5)

    let mrRect = try #require(host.layoutRect(forKey: "g-mag-rot"))
    let mrPt = SIMD2(mrRect.x + 20, mrRect.y + 16)
    try await host.dispatch(.magnify(MagnifyEvent(delta: 0.35, position: mrPt)), at: 2.5)
    try await host.dispatch(
      .magnify(MagnifyEvent(delta: 0.0, position: mrPt, phase: .ended)), at: 2.6)
    await host.dispatchRotate(angleDelta: .degrees(30), at: mrPt, phase: .changed, timestamp: 2.7)
    await host.dispatchRotate(angleDelta: .degrees(15), at: mrPt, phase: .ended, timestamp: 2.8)
    #expect(abs(model.magnifyScale - 1.35) < 0.01 && model.magnifyEnded)
    #expect(abs(model.rotateDegrees - 45) < 0.5 && model.rotateEnded)
  }

  @Test("Keyboard shortcuts and .draggable / .dropDestination lifecycle")
  @AppActor
  func shortcutsAndDragDrop() async throws {
    let model = Phase25GestureModel()
    let host = await SerenaAppHost.start(
      root: Phase25GesturesScene(model: model),
      width: 480,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)

    try await host.dispatch(.key(KeyEvent(code: .s, modifiers: [.meta])), at: 3.0)
    try await host.dispatch(.key(KeyEvent(code: .enter, modifiers: [])), at: 3.1)
    try await host.dispatch(.key(KeyEvent(code: .d, modifiers: [.meta])), at: 3.2)
    #expect(model.shortcutsFired == ["save", "confirm"])

    _ = await host.invokeSemanticAction(.focus, on: "sc-field")
    try await host.dispatch(.key(KeyEvent(code: .enter, modifiers: [])), at: 3.3)
    try await host.dispatch(.key(KeyEvent(code: .s, modifiers: [.meta])), at: 3.4)
    #expect(model.shortcutsFired == ["save", "confirm", "save"])

    let srcRect = try #require(host.layoutRect(forKey: "dnd-source"))
    let dstRect = try #require(host.layoutRect(forKey: "dnd-target"))
    let srcPt = SIMD2(srcRect.x + 15, srcRect.y + 15)
    let dstPt = SIMD2(dstRect.x + 25, dstRect.y + 12)
    try await sendPointer(host, at: srcPt, phase: .down, time: 4.0)
    try await sendPointer(host, at: dstPt, phase: .moved, time: 4.1)
    try await sendPointer(host, at: dstPt, phase: .up, time: 4.2)
    #expect(model.isDropTargetedHistory == [true, false])
    #expect(model.droppedPayloads == ["payload-42"])
    #expect(abs(model.droppedLocation.x - 25) < 0.5 && abs(model.droppedLocation.y - 12) < 0.5)
  }

  @Test("ReorderContainer/reorderable and SwipeActionsContainer/swipeActions")
  @AppActor
  func reorderAndSwipeActions() async throws {
    let model = Phase25GestureModel()
    let host = await SerenaAppHost.start(
      root: Phase25ReorderAndSwipeScene(model: model),
      width: 300,
      height: 260
    )
    _ = try await host.commitAndRender(at: 0.0)

    let row0 = try #require(host.layoutRect(forKey: "ro-0"))
    let row2 = try #require(host.layoutRect(forKey: "ro-2"))
    let rStart = SIMD2(row0.x + 30, row0.y + 12)
    let rEnd = SIMD2(row2.x + 30, row2.y + 20)
    try await sendPointer(host, at: rStart, phase: .down, time: 0.1)
    try await sendPointer(host, at: rEnd, phase: .moved, time: 0.2)
    try await sendPointer(host, at: rEnd, phase: .up, time: 0.3)
    #expect(model.movedFrom == 0 && model.movedTo == 3)

    let swipe1 = try #require(host.layoutRect(forKey: "swipe-row-1"))
    let s1Start = SIMD2(swipe1.x + 160, swipe1.y + 16)
    let s1Mid = SIMD2(swipe1.x + 90, swipe1.y + 16)
    try await sendPointer(host, at: s1Start, phase: .down, time: 1.0)
    try await sendPointer(host, at: s1Mid, phase: .moved, time: 1.1)
    try await sendPointer(host, at: s1Mid, phase: .up, time: 1.2)
    _ = try await host.commitAndRender(at: 1.3)
    #expect(await host.invokeSemanticAction(.press, on: "swipe-arc-1"))
    #expect(model.swipeTriggered == ["archive-1"])

    let swipe0 = try #require(host.layoutRect(forKey: "swipe-row-0"))
    let s0Start = SIMD2(swipe0.x + 190, swipe0.y + 16)
    let s0End = SIMD2(swipe0.x + 10, swipe0.y + 16)
    try await sendPointer(host, at: s0Start, phase: .down, time: 2.0)
    try await sendPointer(host, at: s0End, phase: .moved, time: 2.1)
    try await sendPointer(host, at: s0End, phase: .up, time: 2.2)
    #expect(model.swipeTriggered == ["archive-1", "delete-0"])
  }
}

@Suite("Gesture and transition regressions")
struct GestureAndTransitionRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Blocker 2: Gesture rebuilds refresh captured closures and swap recognizer types cleanly")
  @AppActor
  func gestureRebuildsRefreshClosuresAndSwapTypes() async throws {
    let model = Phase25Blocker2Model()
    let host = await SerenaAppHost.start(
      root: Phase25Blocker2View(model: model),
      width: 240,
      height: 160
    )
    _ = try await host.commitAndRender(at: 0.0)

    let cRect = try #require(host.layoutRect(forKey: "b2-closure"))
    let cPt = SIMD2(cRect.x + 20, cRect.y + 20)
    try await sendPointer(host, at: cPt, phase: .down, time: 0.1)
    try await sendPointer(host, at: cPt, phase: .up, time: 0.15)
    #expect(model.capturedVersions == [1])

    model.version = 2
    _ = try await host.commitAndRender(at: 0.2)
    try await sendPointer(host, at: cPt, phase: .down, time: 0.3)
    try await sendPointer(host, at: cPt, phase: .up, time: 0.35)
    #expect(model.capturedVersions == [1, 2])

    let sRect = try #require(host.layoutRect(forKey: "b2-swap"))
    let sPt = SIMD2(sRect.x + 15, sRect.y + 20)
    try await sendPointer(host, at: sPt, phase: .down, time: 0.5)
    try await sendPointer(host, at: sPt, phase: .up, time: 0.55)
    #expect(model.events == ["tap1"])

    model.mode = .drag
    _ = try await host.commitAndRender(at: 0.6)
    let dragEnd = SIMD2(sPt.x + 36, sPt.y)
    try await sendPointer(host, at: sPt, phase: .down, time: 0.7)
    try await sendPointer(host, at: dragEnd, phase: .moved, time: 0.75)
    try await sendPointer(host, at: dragEnd, phase: .up, time: 0.8)
    #expect(model.events == ["tap1", "drag"] && abs(model.dragDX - 36) < 0.5)

    model.mode = .tap2
    _ = try await host.commitAndRender(at: 0.9)
    for t in [1.0, 1.15] {
      try await sendPointer(host, at: sPt, phase: .down, time: t)
      try await sendPointer(host, at: sPt, phase: .up, time: t + 0.05)
    }
    #expect(model.events == ["tap1", "drag", "tap2"])
  }

  @Test("Blocker 3: ExclusiveGesture buffers inputs and never fires second before first fails")
  @AppActor
  func exclusiveGestureDoesNotFireSecondPrematurely() async throws {
    let model = Phase25Blocker3Model()
    let host = await SerenaAppHost.start(
      root: Phase25Blocker3View(model: model),
      width: 240,
      height: 160
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Double-tap wins first -> single-tap callback MUST NOT fire on tap 1 or tap 2.
    let tapRect = try #require(host.layoutRect(forKey: "b3-taps"))
    let tapPt = SIMD2(tapRect.x + 20, tapRect.y + 20)
    try await sendPointer(host, at: tapPt, phase: .down, time: 0.1)
    try await sendPointer(host, at: tapPt, phase: .up, time: 0.15)
    #expect(model.events.isEmpty)
    try await sendPointer(host, at: tapPt, phase: .down, time: 0.25)
    try await sendPointer(host, at: tapPt, phase: .up, time: 0.30)
    #expect(model.events == ["double"])

    // Single tap followed by timeout fails first -> replays buffered events into second cleanly.
    model.events.removeAll()
    try await sendPointer(host, at: tapPt, phase: .down, time: 1.0)
    try await sendPointer(host, at: tapPt, phase: .up, time: 1.05)
    #expect(model.events.isEmpty)
    host.advanceGestures(at: 1.60)
    #expect(model.events == ["single"])

    // Tap vs Drag: clean tap fires only tap; drag fails tap and replays into drag cleanly.
    model.events.removeAll()
    let tdRect = try #require(host.layoutRect(forKey: "b3-tap-drag"))
    let tdStart = SIMD2(tdRect.x + 15, tdRect.y + 20)
    try await sendPointer(host, at: tdStart, phase: .down, time: 2.0)
    try await sendPointer(host, at: tdStart, phase: .up, time: 2.05)
    #expect(model.events == ["tap"])

    model.events.removeAll()
    let tdMid = SIMD2(tdStart.x + 25, tdStart.y)
    let tdEnd = SIMD2(tdStart.x + 50, tdStart.y)
    try await sendPointer(host, at: tdStart, phase: .down, time: 3.0)
    try await sendPointer(host, at: tdMid, phase: .moved, time: 3.05)
    try await sendPointer(host, at: tdEnd, phase: .up, time: 3.10)
    #expect(model.events == ["drag-changed", "drag-ended"])
    #expect(abs(model.dragDX - 50) < 0.5)
  }

  @Test("Blocker 4: Per-host withAnimation isolates hosts, ignores no-ops, and restores nested")
  @AppActor
  func perHostWithAnimationIsolationNoOpAndNesting() async throws {
    let modelA = Phase25TxHostModel()
    let modelB = Phase25TxHostModel()
    let hostA = await SerenaAppHost.start(
      root: Phase25TxSingleBoxView(model: modelA),
      width: 200,
      height: 100
    )
    let hostB = await SerenaAppHost.start(
      root: Phase25TxSingleBoxView(model: modelB),
      width: 200,
      height: 100
    )
    _ = await hostA.commit(at: 0.0)
    _ = await hostB.commit(at: 0.0)

    // (a) Multi-host isolation: animating modelA does NOT affect hostB.
    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
      modelA.a = 1
    }
    modelB.a = 1
    let descA = hostA.lowerDescriptor()
    let descB = hostB.lowerDescriptor()
    #expect(findAnimNode(descA, key: "tx-box")?.motion != nil)
    #expect(findAnimNode(descB, key: "tx-box")?.motion == nil)
    _ = await hostA.commit(at: 0.1)
    _ = await hostB.commit(at: 0.1)

    // (b) No-op withAnimation does NOT leak into a later unrelated mutation.
    withAnimation(.easeInOut(duration: 0.5)) {
      _ = 1 + 1
    }
    modelA.a = 0
    #expect(findAnimNode(hostA.lowerDescriptor(), key: "tx-box")?.motion == nil)
    _ = await hostA.commit(at: 0.2)

    // (c) Nested withAnimation(.spring()) { withAnimation(nil) { a = 1 }; b = 2 }.
    let nestedModel = Phase25TxHostModel()
    let nestedHost = await SerenaAppHost.start(
      root: Phase25TxNestedSubtreesView(model: nestedModel),
      width: 240,
      height: 120
    )
    _ = await nestedHost.commit(at: 0.0)

    let outerSpring = Animation.spring(response: 0.45, dampingFraction: 0.8)
    withAnimation(outerSpring) {
      withAnimation(nil) {
        nestedModel.a = 1
      }
      nestedModel.b = 2
    }
    let nestedDesc = nestedHost.lowerDescriptor()
    #expect(findAnimNode(nestedDesc, key: "tx-box-a")?.motion == .instant)
    #expect(findAnimNode(nestedDesc, key: "tx-box-b")?.motion == outerSpring.motionCurve)
  }

  @Test("Blocker 5 & Cleanups: Scoped @Environment in gestures/DnD, inset clipShape, typed IDs")
  @AppActor
  func scopedEnvironmentInGesturesAndCleanups() async throws {
    let log = Phase25EnvCallbackLog()
    var dismissCount = 0
    let scopedRoot = Phase25EnvScopedGestureView(log: log)
      .environment(\.p25ScopedTag, "scoped-panel")
      .environment(\.dismiss, DismissAction { dismissCount += 1 })
    let host = await SerenaAppHost.start(root: scopedRoot, width: 240, height: 140)
    _ = try await host.commitAndRender(at: 0.0)

    let tapRect = try #require(host.layoutRect(forKey: "b5-tap"))
    let tapPt = SIMD2(tapRect.x + 15, tapRect.y + 15)
    try await sendPointer(host, at: tapPt, phase: .down, time: 0.1)
    try await sendPointer(host, at: tapPt, phase: .up, time: 0.15)
    #expect(log.gestureTag == "scoped-panel" && dismissCount == 1)

    let dragRect = try #require(host.layoutRect(forKey: "b5-drag"))
    let dropRect = try #require(host.layoutRect(forKey: "b5-drop"))
    let dStart = SIMD2(dragRect.x + 15, dragRect.y + 15)
    let dEnd = SIMD2(dropRect.x + 20, dropRect.y + 15)
    try await sendPointer(host, at: dStart, phase: .down, time: 0.5)
    try await sendPointer(host, at: dEnd, phase: .moved, time: 0.6)
    try await sendPointer(host, at: dEnd, phase: .up, time: 0.7)
    #expect(log.dragTag == "scoped-panel" && log.dropTag == "scoped-panel" && dismissCount == 2)

    // Cleanups 1 & 7: inset RoundedRectangle clipShape uses clipShapePrimitives;
    // Int(1) and String("1") produce distinct NodeIDs.
    let typedHost = await SerenaAppHost.start(
      root: Phase25TypedMatchedView(),
      width: 160,
      height: 80
    )
    _ = await typedHost.commit(at: 0.0)
    let typedDesc = typedHost.lowerDescriptor()
    let intNode = try #require(findAnimNode(typedDesc, key: "mg-int-1"))
    let strNode = try #require(findAnimNode(typedDesc, key: "mg-str-1"))
    #expect(intNode.id != strNode.id)
    #expect(!intNode.visual.clipShapePrimitives.isEmpty)
  }
}
