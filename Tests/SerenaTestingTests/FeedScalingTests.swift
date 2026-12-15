import Observation
import SerenaCore
import SerenaLayout
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@Observable
@AppActor
private final class FeedState {
  var keys: Range<Int>
  var width: Float = 160
  var height: Float = 20
  @ObservationIgnored var builds = 0

  init(count: Int) { keys = 0..<count }
}

private struct FeedWindow: View {
  let data: FeedState
  let list: ListController

  var body: some View {
    let latest = data.keys.upperBound - 1
    return List(data.keys, id: \.self, controller: list, autoMeasureRowHeights: true) { key in
      data.builds += 1
      return ObservedSubtree(id: "message-\(key)") {
        Box().frame(height: key == latest ? data.height : 20).id("cell-\(key)")
      }
    }
    .defaultScrollAnchor(.bottom)
    .frame(width: data.width, height: 100).id("timeline")
  }
}

@AppActor
@Suite("Headless feed scaling")
struct FeedScalingTests {
  @Test("Streaming, jumps, history and flings scale with viewport size")
  func scaling() async throws {
    let small = try await exercise(count: 200)
    let large = try await exercise(count: 20_000)
    #expect(small > 0)
    #expect(Double(large) / Double(small) <= 1.05)
  }

  private func exercise(count: Int) async throws -> Int {
    let data = FeedState(count: count)
    // Five 100 pt screens fit in 25 buffered rows. Keep two more rows for the boundary guard.
    let list = ListController(
      count: count, estimatedRowHeight: 20, viewportExtent: 100, overscan: 27
    )
    let session = try await HeadlessSession(width: 160, height: 100) {
      FeedWindow(data: data, list: list)
    }
    let host = session.host
    let timeline = try #require(host.nodeID(forKey: "timeline"))
    #expect(list.scrollOffset == Double(count * 20 - 100))
    data.keys = 0..<(count + 1)
    for step in 1...20 {
      data.height += 1
      _ = try await host.commitAndRender(at: Double(step) / 120, readback: false)
      let last = try #require(host.layoutRect(forKey: "cell-\(count)"))
      let prior = try #require(host.layoutRect(forKey: "cell-\(count - 1)"))
      #expect(last.y + last.height == 100)
      #expect(prior.y + prior.height == last.y)
    }
    let anchor = count / 2
    list.scrollTo(id: anchor, offset: 4)
    _ = try await host.commitAndRender(at: 0.2)
    let key = "cell-\(anchor)"
    #expect(host.layoutRect(forKey: key)?.y == -4)
    let evaluations = host.evaluationCount(forSubtree: "message-\(anchor)")
    let velocity = SIMD2<Double>(0, 1_200)
    await host.pipeline.fling(nodeID: timeline, velocity: velocity)
    for start in [-50, -49] {
      data.keys = start..<(count + 1)
      _ = await host.commit()
      let live = try #require(await host.pipeline.scrollSnapKinematics(for: timeline))
      #expect(live.offset.y == Double((anchor - start) * 20 + 4))
      #expect(live.velocity == velocity)
      #expect(host.layoutRect(forKey: key)?.y == -4)
      #expect(host.evaluationCount(forSubtree: "message-\(anchor)") == evaluations)
    }
    data.width = 148
    list.scrollTo(id: anchor)
    _ = try await host.commitAndRender(at: 0.3)
    #expect(!list.isRowMeasured(at: list.count - 1))
    let builds = data.builds
    for _ in 0..<5 {
      try await session.scroll(at: SIMD2(40, 40), delta: SIMD2(0, 100), phase: .discrete)
    }
    #expect(list.scrollOffset == Double((anchor + 49) * 20 + 500))
    #expect(data.builds == builds)
    return data.builds
  }
}
