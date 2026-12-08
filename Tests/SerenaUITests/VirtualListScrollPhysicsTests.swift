import Observation
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import SerenaUI
import Testing

@AppActor
@Observable
private final class PhysicsVirtualListModel {
  var totalCount: Int
  let rowHeight: Float
  let viewportHeight: Float
  var scrollOffset: Double = 0.0
  var syncCount: Int = 0

  init(totalCount: Int = 5_000, rowHeight: Float = 24.0, viewportHeight: Float = 240.0) {
    self.totalCount = totalCount
    self.rowHeight = rowHeight
    self.viewportHeight = viewportHeight
  }

  var maxOffset: Double {
    max(0.0, Double(totalCount) * Double(rowHeight) - Double(viewportHeight))
  }

  func scroll(by deltaY: Float) {
    guard deltaY.isFinite else { return }
    syncCount += 1
    scrollOffset = min(max(scrollOffset + Double(deltaY), 0.0), maxOffset)
  }

  func jump(toRow row: Int) {
    let clamped = min(max(row, 0), max(totalCount - 1, 0))
    scrollOffset = min(Double(clamped) * Double(rowHeight), maxOffset)
  }
}

private struct PhysicsVirtualListView: View {
  let model: PhysicsVirtualListModel

  var body: some View {
    VirtualList(
      totalCount: model.totalCount,
      rowHeight: model.rowHeight,
      overscan: 4,
      scrollOffset: model.scrollOffset,
      viewportHeight: model.viewportHeight,
      onScroll: { deltaY in model.scroll(by: deltaY) }
    ) { idx in
      Box()
        .frame(width: 240, height: model.rowHeight)
        .background(
          idx.isMultiple(of: 2)
            ? Color(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0)
            : Color(red: 0.1, green: 0.3, blue: 0.7, alpha: 1.0)
        )
        .id("vrow-\(idx)")
    }
    .frame(width: 240, height: model.viewportHeight)
    .id("physics-vlist")
  }
}

@Suite("SerenaUI Unified 120 Hz VirtualList Scroll Physics")
struct VirtualListScrollPhysicsTests {
  @Test("VirtualList overscrolls at top with shifted rows, zero commits, and bounces back to 0")
  @AppActor
  func virtualListTopOverscrollAndBounceBack() async throws {
    let model = PhysicsVirtualListModel(totalCount: 500, rowHeight: 24.0, viewportHeight: 240.0)
    let host = await SerenaAppHost.start(
      root: PhysicsVirtualListView(model: model),
      width: 240,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)
    let listID = try #require(host.nodeID(forKey: "physics-vlist"))
    let initialCommits = host.session.commitCount
    let pt = SIMD2<Float>(80.0, 80.0)

    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .began, isPrecise: true)),
      at: 0.10
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: SIMD2(0, -60.0), phase: .changed, isPrecise: true)),
      at: 0.11
    )

    let overscrollY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(overscrollY < -10.0)
    #expect(model.scrollOffset == 0.0)
    #expect(host.session.commitCount == initialCommits)

    // Row 0 visually shifted DOWN below container top (negative scroll shift -> positive y).
    let row0Hit = await host.pick(at: SIMD2(80.0, Float(-overscrollY) + 4.0))
    #expect(row0Hit.key == "vrow-0")

    // Release fingers -> smoothly bounces back to exact 0.0 without extra commits.
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .ended, isPrecise: true)),
      at: 0.12
    )
    #expect(await host.hasActiveAnimations)

    for frame in 1...240 {
      _ = try await host.presentCurrentFrame(at: 0.12 + Double(frame) / 120.0)
      if !(await host.hasActiveAnimations) { break }
    }
    let settledY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(abs(settledY) < 0.05)
    #expect(model.scrollOffset == 0.0)
    #expect(host.session.commitCount == initialCommits)
  }

  @Test("VirtualList fast flick coasts across rows, syncs model seamlessly, and honors jumps")
  @AppActor
  func virtualListCoastSyncAndProgrammaticJump() async throws {
    let model = PhysicsVirtualListModel(totalCount: 5_000, rowHeight: 24.0, viewportHeight: 240.0)
    let host = await SerenaAppHost.start(
      root: PhysicsVirtualListView(model: model),
      width: 240,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)
    let listID = try #require(host.nodeID(forKey: "physics-vlist"))
    let pt = SIMD2<Float>(80.0, 80.0)

    // Rapid 2-finger flick downward.
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .began, isPrecise: true)),
      at: 0.100
    )
    for i in 1...4 {
      try await host.dispatch(
        .scroll(
          ScrollEvent(
            position: pt, delta: SIMD2(0, 32.0), phase: .changed, isPrecise: true
          )
        ),
        at: 0.100 + Double(i) * 0.008
      )
    }
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .ended, isPrecise: true)),
      at: 0.136
    )

    let releaseOffset = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(await host.hasActiveAnimations)

    var prevOffset = releaseOffset
    var t = 0.136
    // Verify 24 consecutive 120 Hz frames advance monotonically, then finish coasting at 30 Hz.
    for frame in 1...240 {
      t += frame <= 24 ? (1.0 / 120.0) : (1.0 / 30.0)
      _ = try await host.presentCurrentFrame(at: t)
      let current = try #require(await host.pipeline.scrollOffset(for: listID)).y
      #expect(current >= prevOffset - 1e-3)
      prevOffset = current
      if !(await host.hasActiveAnimations) && !host.needsCommit { break }
    }
    // Commit final settled sync if pending.
    if host.needsCommit {
      t += 1.0 / 60.0
      _ = try await host.presentCurrentFrame(at: t)
    }

    let settledOffset = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(!(await host.hasActiveAnimations))
    #expect(settledOffset > releaseOffset + 800.0)
    #expect(abs(model.scrollOffset - settledOffset) < 1.0)
    #expect(model.syncCount >= 5)

    // Verify newly materialized row at the settled position is live and pickable.
    let topRowIndex = Int((settledOffset / Double(model.rowHeight)).rounded(.down))
    #expect(host.nodeID(forKey: "vrow-\(topRowIndex)") != nil)

    // External programmatic jump (e.g. "25k" / "Tail") resets ScrollPhysics cleanly.
    model.jump(toRow: 2_500)
    _ = try await host.presentCurrentFrame(at: t + 0.1)
    let jumpedOffset = try #require(await host.pipeline.scrollOffset(for: listID)).y
    let expectedJump = 2_500.0 * Double(model.rowHeight)
    #expect(abs(jumpedOffset - expectedJump) < 0.5)
    #expect(!(await host.hasActiveAnimations))
    #expect(host.nodeID(forKey: "vrow-2500") != nil)
  }

  @Test("VirtualList bottom coast bounce stays bounded and gesture capture tracks cursor drift")
  @AppActor
  func virtualListBottomBounceAndGestureCapture() async throws {
    let model = PhysicsVirtualListModel(totalCount: 30, rowHeight: 24.0, viewportHeight: 240.0)
    let host = await SerenaAppHost.start(
      root: PhysicsVirtualListView(model: model),
      width: 300,
      height: 300
    )
    _ = try await host.commitAndRender(at: 0.0)
    let listID = try #require(host.nodeID(forKey: "physics-vlist"))
    let insidePt = SIMD2<Float>(60.0, 60.0)
    let driftedOutsidePt = SIMD2<Float>(280.0, 280.0)

    // Begin gesture inside VirtualList, then drift pointer outside during .changed and .ended.
    try await host.dispatch(
      .scroll(ScrollEvent(position: insidePt, delta: .zero, phase: .began, isPrecise: true)),
      at: 0.100
    )
    for i in 1...4 {
      try await host.dispatch(
        .scroll(
          ScrollEvent(
            position: driftedOutsidePt, delta: SIMD2(0, 60.0), phase: .changed, isPrecise: true
          )
        ),
        at: 0.100 + Double(i) * 0.008
      )
    }
    try await host.dispatch(
      .scroll(
        ScrollEvent(position: driftedOutsidePt, delta: .zero, phase: .ended, isPrecise: true)
      ),
      at: 0.136
    )

    var peakBottomOvershoot = 0.0
    for frame in 1...480 {
      _ = try await host.presentCurrentFrame(at: 0.136 + Double(frame) / 120.0)
      let y = try #require(await host.pipeline.scrollOffset(for: listID)).y
      peakBottomOvershoot = max(peakBottomOvershoot, y - model.maxOffset)
      if !(await host.hasActiveAnimations) && !host.needsCommit { break }
    }
    #expect(peakBottomOvershoot > 10.0)
    #expect(peakBottomOvershoot < Double(model.viewportHeight) * 0.28)
    let finalY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(abs(finalY - model.maxOffset) < 0.1)
  }
}

extension VirtualListScrollPhysicsTests {
  @Test("Two-finger .began arrests VirtualList coasting momentum immediately")
  @AppActor
  func twoFingerBeganArrestsVirtualListMomentum() async throws {
    let model = PhysicsVirtualListModel(totalCount: 500, rowHeight: 24.0, viewportHeight: 240.0)
    let host = await SerenaAppHost.start(
      root: PhysicsVirtualListView(model: model),
      width: 240,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)
    let listID = try #require(host.nodeID(forKey: "physics-vlist"))
    let pt = SIMD2<Float>(60.0, 60.0)

    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .began, isPrecise: true)),
      at: 0.100
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: SIMD2(0, 40.0), phase: .changed, isPrecise: true)),
      at: 0.108
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: SIMD2(0, 40.0), phase: .changed, isPrecise: true)),
      at: 0.116
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .ended, isPrecise: true)),
      at: 0.124
    )
    _ = try await host.presentCurrentFrame(at: 0.140)
    #expect(await host.hasActiveAnimations)

    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .began, isPrecise: true)),
      at: 0.148
    )
    let caughtY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    _ = try await host.presentCurrentFrame(at: 0.200)
    let stillCaughtY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(abs(stillCaughtY - caughtY) < 1e-5)

    // Overlay scrollbar finishes auto-fade and parks at 0% CPU.
    _ = try await host.presentCurrentFrame(at: 1.500)
    #expect(!(await host.hasActiveAnimations))
  }

  @Test("Focus loss mid-overscroll cancels active gesture, marks needsPresent, and bounces to 0")
  @AppActor
  func focusLossMidOverscrollCancelsAndBouncesBack() async throws {
    let model = PhysicsVirtualListModel(totalCount: 500, rowHeight: 24.0, viewportHeight: 240.0)
    let host = await SerenaAppHost.start(
      root: PhysicsVirtualListView(model: model),
      width: 240,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)
    let listID = try #require(host.nodeID(forKey: "physics-vlist"))
    let pt = SIMD2<Float>(80.0, 80.0)

    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .began, isPrecise: true)),
      at: 0.100
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: SIMD2(0, -60.0), phase: .changed, isPrecise: true)),
      at: 0.110
    )
    _ = host.consumeNeedsPresent()
    let overscrolledY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(overscrolledY < -10.0)

    // Window focus loss cancels the captured scroll gesture without waiting for .ended.
    try await host.dispatch(.focusChange(false), at: 0.120)
    #expect(host.needsPresent)
    #expect(await host.hasActiveAnimations)

    for frame in 1...240 {
      _ = try await host.presentCurrentFrame(at: 0.120 + Double(frame) / 120.0)
      if !(await host.hasActiveAnimations) { break }
    }
    let settledY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(abs(settledY) < 0.05)
    #expect(!(await host.hasActiveAnimations))
  }

  @Test("VirtualList content-size change on file switch resets stale velocity and overscroll")
  @AppActor
  func virtualListContentSizeSwitchResetsStaleVelocityAndOverscroll() async throws {
    let model = PhysicsVirtualListModel(totalCount: 500, rowHeight: 24.0, viewportHeight: 240.0)
    let host = await SerenaAppHost.start(
      root: PhysicsVirtualListView(model: model),
      width: 240,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)
    let listID = try #require(host.nodeID(forKey: "physics-vlist"))
    let pt = SIMD2<Float>(80.0, 80.0)

    // Launch a downward flick on File A (500 rows), then switch to shorter File B (120 rows) at 0.
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .began, isPrecise: true)),
      at: 0.100
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: SIMD2(0, 30.0), phase: .changed, isPrecise: true)),
      at: 0.108
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: SIMD2(0, 30.0), phase: .changed, isPrecise: true)),
      at: 0.116
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .ended, isPrecise: true)),
      at: 0.124
    )
    #expect(await host.hasActiveAnimations)

    // Switch files while mid-coast: totalCount changes and scrollOffset resets to 0.0.
    model.totalCount = 120
    model.scrollOffset = 0.0
    _ = try await host.presentCurrentFrame(at: 0.140)

    let afterSwitchY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(abs(afterSwitchY) < 0.05)
    #expect(!(await host.hasActiveAnimations))

    // Subsequent frames stay stably at 0.0 (no inherited File A momentum).
    _ = try await host.presentCurrentFrame(at: 0.200)
    let stillZeroY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(abs(stillZeroY) < 0.05)
  }

  @Test("AppHost routes native macOS mayBegin and zero-delta momentum.ended with cursor drift")
  @AppActor
  func appHostNativePhasesAndMomentumRoutingWithDrift() async throws {
    let model = PhysicsVirtualListModel(totalCount: 500, rowHeight: 24.0, viewportHeight: 240.0)
    let host = await SerenaAppHost.start(
      root: PhysicsVirtualListView(model: model),
      width: 300,
      height: 300
    )
    _ = try await host.commitAndRender(at: 0.0)
    let listID = try #require(host.nodeID(forKey: "physics-vlist"))
    let inside = SIMD2<Float>(60.0, 60.0)
    let outside = SIMD2<Float>(280.0, 280.0)

    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: inside, delta: .zero, phase: .mayBegin,
          isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.100
    )
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: inside, delta: SIMD2(0, 30.0), phase: .began,
          isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.108
    )
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: outside, delta: .zero, phase: .ended,
          isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.116
    )
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: outside, delta: SIMD2(0, 24.0), phase: .momentum,
          momentumPhase: .began, isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.124
    )
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: outside, delta: .zero, phase: .momentum,
          momentumPhase: .ended, isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.132
    )
    let offsetY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(abs(offsetY - 54.0) < 0.05)

    // After momentum.ended, overlay scrollbar fades out cleanly and parks at 0% CPU.
    _ = try await host.presentCurrentFrame(at: 1.50)
    #expect(!(await host.hasActiveAnimations))
  }
}
