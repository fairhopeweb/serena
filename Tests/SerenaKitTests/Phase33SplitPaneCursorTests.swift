import Observation
import SerenaCore
import SerenaHost
import SerenaKit
import SerenaLayout
import SerenaRuntime
import SerenaUI
import Testing

@AppActor
@Observable
private final class SplitCursorModel {
  var ratio: Float = 0.4
}

private struct HorizontalSplitCursorHarness: View {
  let model: SplitCursorModel

  var body: some View {
    SplitPane(
      orientation: .horizontal,
      ratio: Binding(get: { model.ratio }, set: { model.ratio = $0 }),
      keyPrefix: "hsplit"
    ) {
      Box().background(Color.blue).frame(width: .percent(1.0), height: .percent(1.0))
    } second: {
      Box().background(Color.green).frame(width: .percent(1.0), height: .percent(1.0))
    }
  }
}

private struct VerticalSplitCursorHarness: View {
  let model: SplitCursorModel

  var body: some View {
    SplitPane(
      orientation: .vertical,
      ratio: Binding(get: { model.ratio }, set: { model.ratio = $0 }),
      keyPrefix: "vsplit"
    ) {
      Box().background(Color.blue).frame(width: .percent(1.0), height: .percent(1.0))
    } second: {
      Box().background(Color.green).frame(width: .percent(1.0), height: .percent(1.0))
    }
  }
}

@Suite("Phase 33 SplitPane Divider Cursor")
struct Phase33SplitPaneCursorTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Horizontal SplitPane divider hover reports .ewResize cursor")
  @AppActor
  func horizontalSplitPaneDividerCursor() async throws {
    let model = SplitCursorModel()
    let host = await SerenaAppHost.start(
      root: HorizontalSplitCursorHarness(model: model),
      width: 400,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)

    let handleRect = try #require(host.layoutRect(forKey: "hsplit.handle"))
    let center = SIMD2<Float>(
      handleRect.x + handleRect.width * 0.5,
      handleRect.y + handleRect.height * 0.5
    )
    try await host.dispatch(.pointer(PointerEvent(position: center, phase: .moved)), at: 0.1)
    #expect(host.activeCursorStyle == .ewResize)
  }

  @Test("Vertical SplitPane divider hover reports .nsResize cursor")
  @AppActor
  func verticalSplitPaneDividerCursor() async throws {
    let model = SplitCursorModel()
    let host = await SerenaAppHost.start(
      root: VerticalSplitCursorHarness(model: model),
      width: 400,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)

    let handleRect = try #require(host.layoutRect(forKey: "vsplit.handle"))
    let center = SIMD2<Float>(
      handleRect.x + handleRect.width * 0.5,
      handleRect.y + handleRect.height * 0.5
    )
    try await host.dispatch(.pointer(PointerEvent(position: center, phase: .moved)), at: 0.1)
    #expect(host.activeCursorStyle == .nsResize)
  }
}
