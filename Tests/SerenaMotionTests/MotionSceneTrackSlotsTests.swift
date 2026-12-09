import SerenaCore
import SerenaLayout
import SerenaMotion
import Testing

@Suite("SerenaMotion SceneTrackSlots & Incremental commitDelta")
struct MotionSceneTrackSlotsTests {
  @Test("commitDelta matches full commit across updates, exits, revivals, and OKLab color motion")
  func commitDeltaParityWithFullCommit() {
    var full = MotionScene(capacity: 16)
    var delta = MotionScene(capacity: 16)

    let initial: [SceneTargetNode] = [
      SceneTargetNode(
        id: 1,
        rect: LayoutRect(x: 0, y: 0, width: 100, height: 40),
        opacity: 1.0,
        fill: Color.srgb(red: 0.2, green: 0.4, blue: 0.8),
        transition: .fade,
        layoutCurve: .spring(.snappy)
      ),
      SceneTargetNode(
        id: 2,
        rect: LayoutRect(x: 0, y: 50, width: 100, height: 40),
        opacity: 1.0,
        fill: Color.srgb(red: 0.8, green: 0.2, blue: 0.3),
        transition: .fade,
        layoutCurve: .spring(.snappy)
      ),
      SceneTargetNode(
        id: 3,
        rect: LayoutRect(x: 0, y: 100, width: 100, height: 40),
        opacity: 1.0,
        fill: Color.srgb(red: 0.3, green: 0.7, blue: 0.4),
        transition: .identity,
        layoutCurve: .instant
      ),
    ]

    full.commit(targets: initial, at: 0.0, animateInsertions: false)
    delta.commit(targets: initial, at: 0.0, animateInsertions: false)

    // Move node 1 + recolor it, remove node 2 (animated fade exit) and node 3 (instant unmount).
    let updatedNode1 = SceneTargetNode(
      id: 1,
      rect: LayoutRect(x: 80, y: 20, width: 140, height: 50),
      opacity: 0.75,
      cornerRadius: 12.0,
      blur: 4.0,
      fill: Color.srgb(red: 0.9, green: 0.8, blue: 0.1),
      transition: .fade,
      layoutCurve: .spring(.snappy)
    )
    full.commit(targets: [updatedNode1], at: 0.016, animateInsertions: false)
    delta.commitDelta(
      updatedTargets: [updatedNode1],
      removedIDs: [2, 3],
      at: 0.016,
      animateInsertions: false
    )

    #expect(full.mountedCount == delta.mountedCount)
    #expect(full.exitingCount == delta.exitingCount)
    #expect(delta.phase(of: 2) == .exiting)
    #expect(delta.phase(of: 3) == nil)

    // Step mid-flight and compare presented nodes bit-for-bit.
    _ = full.tick(at: 0.08)
    _ = delta.tick(at: 0.08)
    #expect(full.presentedNode(id: 1) == delta.presentedNode(id: 1))
    #expect(full.presentedNode(id: 2) == delta.presentedNode(id: 2))

    // Revive node 2 mid-exit via commitDelta and settle both scenes.
    let revivedNode2 = initial[1]
    full.commit(targets: [updatedNode1, revivedNode2], at: 0.10, animateInsertions: false)
    delta.commitDelta(
      updatedTargets: [revivedNode2],
      removedIDs: [],
      at: 0.10,
      animateInsertions: false
    )
    #expect(full.exitingCount == 0 && delta.exitingCount == 0)
    #expect(full.phase(of: 2) == delta.phase(of: 2))

    _ = full.tick(at: 2.0)
    _ = delta.tick(at: 2.0)
    let p1Full = full.presentedNode(id: 1)
    let p1Delta = delta.presentedNode(id: 1)
    #expect(p1Full == p1Delta)
    #expect(p1Delta?.fill == updatedNode1.fill)
    #expect(p1Delta?.rect == updatedNode1.rect)
  }

  @Test("commitDelta overlapping ID in both updatedTargets and removedIDs matches full commit")
  func commitDeltaOverlapParity() {
    let n1 = SceneTargetNode(
      id: 1, rect: LayoutRect(x: 0, y: 0, width: 40, height: 20),
      opacity: 1.0, fill: Color(red: 1, green: 0, blue: 0, alpha: 1)
    )
    let n2 = SceneTargetNode(
      id: 2, rect: LayoutRect(x: 50, y: 0, width: 40, height: 20),
      opacity: 1.0, fill: Color(red: 0, green: 1, blue: 0, alpha: 1)
    )
    let n3 = SceneTargetNode(
      id: 3, rect: LayoutRect(x: 100, y: 0, width: 40, height: 20),
      opacity: 1.0, fill: Color(red: 0, green: 0, blue: 1, alpha: 1)
    )

    var full = MotionScene()
    var delta = MotionScene()
    full.commit(targets: [n1, n2, n3], at: 0.0, animateInsertions: false)
    delta.commit(targets: [n1, n2, n3], at: 0.0, animateInsertions: false)

    // Overlap: node 2 is in BOTH updatedTargets and removedIDs; node 3 is genuinely removed.
    let n2Updated = SceneTargetNode(
      id: 2, rect: LayoutRect(x: 60, y: 12, width: 48, height: 24),
      opacity: 0.75, fill: Color(red: 0.2, green: 0.8, blue: 0.4, alpha: 1),
      transition: .fade
    )
    full.commit(targets: [n1, n2Updated], at: 0.016, animateInsertions: false)
    delta.commitDelta(
      updatedTargets: [n2Updated],
      removedIDs: [2, 3],
      at: 0.016,
      animateInsertions: false
    )

    #expect(delta.mountedCount == full.mountedCount)
    #expect(delta.exitingCount == full.exitingCount)
    #expect(delta.phase(of: 2) == full.phase(of: 2))
    #expect(delta.phase(of: 3) == full.phase(of: 3))
    #expect(delta.presentedNode(id: 1) == full.presentedNode(id: 1))
    #expect(delta.presentedNode(id: 2) == full.presentedNode(id: 2))
    #expect(delta.presentedNode(id: 3) == full.presentedNode(id: 3))
  }
}
