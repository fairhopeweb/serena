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
private final class NativeRegressionListModel {
  var scrollOffset: Double = 0.0
  var syncCount: Int = 0
  let maxOffset: Double = 500.0 * 24.0 - 240.0

  func scroll(by deltaY: Float) {
    guard deltaY.isFinite else { return }
    syncCount += 1
    scrollOffset = min(max(scrollOffset + Double(deltaY), 0.0), maxOffset)
  }
}

private struct HiddenIndicatorVirtualListView: View {
  let model: NativeRegressionListModel

  var body: some View {
    VirtualList(
      totalCount: 500,
      rowHeight: 24.0,
      overscan: 4,
      scrollOffset: model.scrollOffset,
      viewportHeight: 240.0,
      onScroll: { deltaY in model.scroll(by: deltaY) }
    ) { idx in
      Box().frame(width: 200, height: 24).id("hrow-\(idx)")
    }
    .frame(width: 200, height: 240)
    .scrollIndicators(.hidden)
    .id("hidden-vlist")
  }
}

private struct VisibleIndicatorVirtualListView: View {
  let model: NativeRegressionListModel

  var body: some View {
    VirtualList(
      totalCount: 500,
      rowHeight: 24.0,
      overscan: 4,
      scrollOffset: model.scrollOffset,
      viewportHeight: 240.0,
      onScroll: { deltaY in model.scroll(by: deltaY) }
    ) { idx in
      Box().frame(width: 200, height: 24).id("vreg-row-\(idx)")
    }
    .frame(width: 200, height: 240)
    .id("visible-vlist")
  }
}

extension VirtualListScrollPhysicsTests {
  @Test("focusChange(false) during active OS momentum cancels momentum and fades scrollbar")
  @AppActor
  func focusLossClearsOSMomentumAndFadesBar() async throws {
    let model = NativeRegressionListModel()
    let host = await SerenaAppHost.start(
      root: VisibleIndicatorVirtualListView(model: model),
      width: 300,
      height: 300
    )
    _ = try await host.commitAndRender(at: 0.0)
    let listID = try #require(host.nodeID(forKey: "visible-vlist"))
    let inside = SIMD2<Float>(60.0, 60.0)

    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: inside, delta: SIMD2(0, 20), phase: .began,
          isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.10
    )
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: inside, delta: .zero, phase: .ended,
          isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.11
    )
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: inside, delta: SIMD2(0, 16), phase: .momentum,
          momentumPhase: .began, isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.12
    )
    _ = try await host.presentCurrentFrame(at: 0.22)
    #expect(await host.pipeline.scrollBarOverlayState(for: listID)?.phase == .visible)

    try await host.dispatch(.focusChange(false), at: 0.24)
    #expect(await host.pipeline.virtualScrollSyncSnapshot(for: [listID]).first?.isActive == false)
    _ = try await host.presentCurrentFrame(at: 1.40)
    #expect(!(await host.hasActiveAnimations))
  }

  @Test("Drifted .mayBegin over non-scrollable background catches coasting pane and blocks ticks")
  @AppActor
  func driftedMayBeginCatchesCoastingPane() async throws {
    let model = NativeRegressionListModel()
    let host = await SerenaAppHost.start(
      root: VisibleIndicatorVirtualListView(model: model),
      width: 300,
      height: 300
    )
    _ = try await host.commitAndRender(at: 0.0)
    let listID = try #require(host.nodeID(forKey: "visible-vlist"))
    let inside = SIMD2<Float>(60.0, 60.0)
    let outside = SIMD2<Float>(280.0, 280.0)

    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: inside, delta: SIMD2(0, 20), phase: .began,
          isPrecise: true, hasNativePhases: true
        )
      ),
      at: 1.00
    )
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: inside, delta: .zero, phase: .ended,
          isPrecise: true, hasNativePhases: true
        )
      ),
      at: 1.01
    )
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: inside, delta: SIMD2(0, 16), phase: .momentum,
          momentumPhase: .began, isPrecise: true, hasNativePhases: true
        )
      ),
      at: 1.02
    )
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: outside, delta: .zero, phase: .mayBegin,
          isPrecise: true, hasNativePhases: true
        )
      ),
      at: 1.03
    )
    let caughtY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: outside, delta: SIMD2(0, 40), phase: .momentum,
          momentumPhase: .changed, isPrecise: true, hasNativePhases: true
        )
      ),
      at: 1.04
    )
    let afterY = try #require(await host.pipeline.scrollOffset(for: listID)).y
    #expect(abs(afterY - caughtY) < 1e-5)
  }

  @Test(
    "Hidden-indicator VirtualList marks needsPresent and completes final sync on momentum.ended")
  @AppActor
  func hiddenIndicatorVirtualListFinalSyncOnMomentumEnded() async throws {
    let model = NativeRegressionListModel()
    let host = await SerenaAppHost.start(
      root: HiddenIndicatorVirtualListView(model: model),
      width: 240,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)
    let listID = try #require(host.nodeID(forKey: "hidden-vlist"))
    let pt = SIMD2<Float>(60.0, 60.0)

    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: pt, delta: SIMD2(0, 10), phase: .began,
          isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.10
    )
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: pt, delta: .zero, phase: .ended,
          isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.11
    )
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: pt, delta: SIMD2(0, 6), phase: .momentum,
          momentumPhase: .began, isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.12
    )
    _ = host.consumeNeedsPresent()
    try await host.dispatch(
      .scroll(
        ScrollEvent(
          position: pt, delta: .zero, phase: .momentum,
          momentumPhase: .ended, isPrecise: true, hasNativePhases: true
        )
      ),
      at: 0.13
    )
    #expect(host.needsPresent)
    #expect(await host.pipeline.scrollBarOverlayState(for: listID) == nil)
    #expect(abs(model.scrollOffset - 16.0) < 0.05)
  }
}
