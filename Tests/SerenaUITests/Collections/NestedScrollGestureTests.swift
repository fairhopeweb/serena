import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaUI
import Testing

@Suite("Nested scroll gesture routing")
@AppActor
struct NestedScrollGestureTests {
  private func makeHost(
    _ axis: Axis.Set = .horizontal, count: Int = 6
  ) async throws -> SerenaAppHost<some View> {
    let host = await SerenaAppHost.start(
      root: ScrollView(.vertical) {
        ScrollView(axis) {
          ForEach(0..<count, id: \.self) { _ in Box().frame(width: 100, height: 50) }
        }
        .frame(width: 240, height: 80)
        .id("row")
        Box().frame(width: 240, height: 600)
      }
      .frame(width: 240, height: 200)
      .id("feed"),
      width: 240, height: 200
    )
    _ = try await host.commitAndRender(at: 0)
    return host
  }

  private func send(
    _ host: SerenaAppHost<some View>, _ phase: ScrollInputPhase, _ delta: SIMD2<Float>,
    at time: Double, y: Float = 30, momentum: ScrollMomentumPhase = .none
  ) async throws {
    let event = ScrollEvent(
      position: SIMD2(80, y), delta: delta, phase: phase, momentumPhase: momentum,
      isPrecise: phase != .discrete, hasNativePhases: phase != .discrete
    )
    try await host.dispatch(.scroll(event), at: time)
  }

  @Test("A vertical trackpad gesture over a horizontal strip stays on the feed through momentum")
  func verticalDrag() async throws {
    let host = try await makeHost()
    try await send(host, .mayBegin, .zero, at: 0.01)
    try await send(host, .began, .zero, at: 0.02)
    try await send(host, .changed, SIMD2(1, 16), at: 0.03, y: 250)
    try await send(host, .changed, SIMD2(20, 2), at: 0.04)
    try await send(host, .ended, .zero, at: 0.05)
    try await send(host, .momentum, SIMD2(1, 10), at: 0.06, momentum: .began)
    try await send(host, .momentum, .zero, at: 0.07, momentum: .ended)
    #expect(await host.scrollGeometry(forKey: "feed")?.contentOffset.y == 28)
    #expect(await host.scrollGeometry(forKey: "row")?.contentOffset == .zero)
  }

  @Test("Horizontal intent retains the strip, then a fresh wheel event can scroll the feed")
  func horizontalDrag() async throws {
    let host = try await makeHost()
    try await send(host, .began, .zero, at: 0.01)
    try await send(host, .changed, SIMD2(20, 1), at: 0.02, y: 140)
    try await send(host, .changed, SIMD2(2, 20), at: 0.03)
    try await send(host, .ended, .zero, at: 0.04)
    #expect(await host.scrollGeometry(forKey: "row")?.contentOffset.x == 22)
    #expect(await host.scrollGeometry(forKey: "feed")?.contentOffset == .zero)
    try await send(host, .discrete, SIMD2(0, 12), at: 0.05)
    #expect(await host.scrollGeometry(forKey: "feed")?.contentOffset.y == 12)
  }

  @Test("The first directional begin honors touch-down even after the pointer leaves")
  func driftingBegin() async throws {
    let host = try await makeHost()
    try await send(host, .mayBegin, .zero, at: 0.01)
    try await send(host, .began, SIMD2(1, 16), at: 0.02, y: 250)
    try await send(host, .changed, SIMD2(0, 6), at: 0.03, y: 250)
    try await send(host, .ended, .zero, at: 0.04, y: 250)
    #expect(await host.scrollGeometry(forKey: "feed")?.contentOffset.y == 22)
    #expect(await host.scrollGeometry(forKey: "row")?.contentOffset == .zero)
  }

  @Test("A fitting child yields to its parent, a scrollable child keeps its own edge bounce")
  func childExtent() async throws {
    let fitting = try await makeHost(.vertical, count: 1)
    try await send(fitting, .began, SIMD2(0, 23), at: 0.01)
    #expect(await fitting.scrollGeometry(forKey: "feed")?.contentOffset.y == 23)
    let overflow = try await makeHost(.vertical)
    try await send(overflow, .began, SIMD2(0, -23), at: 0.01)
    #expect(await overflow.scrollGeometry(forKey: "feed")?.contentOffset == .zero)
    let row = try #require(await overflow.scrollGeometry(forKey: "row"))
    #expect(row.contentOffset.y < 0)
  }
}
