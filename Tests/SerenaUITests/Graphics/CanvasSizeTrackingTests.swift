import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

@Suite("Local drawing geometry")
struct CanvasSizeTrackingTests {
  @Test("Scrolling a drawing does not request another layout or reevaluate the row")
  @AppActor
  func scroll() async throws {
    let view = ScrollView(.vertical, showsIndicators: false) {
      ObservedSubtree(id: "art") {
        VStack(spacing: 0) {
          Canvas { _, _ in }
            .frame(width: .percent(1), height: .points(28))
            .id("drawing")
          Circle().fill(.blue)
            .frame(width: .percent(1), height: .points(28))
            .id("shape")
          Box().clipShape(Circle())
            .frame(width: .percent(1), height: .points(28))
            .id("clip")
          Box().glassEffect(in: Capsule())
            .frame(width: .percent(1), height: .points(28))
            .id("glass")
          Box().frame(width: 100, height: 300)
        }
        .frame(width: 140, height: 412)
      }
    }
    .frame(width: 140, height: 120)
    .id("scroll")
    let host = await SerenaAppHost.start(root: view, width: 140, height: 120)
    for step in 0..<4 {
      _ = try await host.commitAndRender(at: Double(step) / 60)
      if !host.needsCommit { break }
    }
    #expect(!host.needsCommit)
    let evaluations = host.evaluationCount(forSubtree: "art")
    for key in ["drawing", "shape", "clip", "glass"] {
      let id = try #require(host.nodeID(forKey: key))
      let report = try #require(host.geometry.geometryReaderReportsByNodeID[id])
      #expect(report.checkedAxes == .horizontal)
    }
    for step in 1...6 {
      let wheel = ScrollEvent(position: [70, 60], delta: [0, 6], phase: .changed)
      try await host.dispatch(.scroll(wheel), at: Double(step) / 60 + 0.1)
      #expect(!host.needsCommit)
      if host.needsCommit { _ = try await host.commitAndRender() }
    }
    let geometry = try #require(await host.scrollGeometry(forKey: "scroll"))
    #expect(geometry.contentOffset.y > 20)
    #expect(host.evaluationCount(forSubtree: "art") == evaluations)
  }

  @Test("Resizing still resolves the canvas drawing size")
  @AppActor
  func resize() async throws {
    var sizes: [SIMD2<Float>] = []
    let view = Canvas { _, size in sizes.append(size) }
      .frame(width: .percent(1), height: .percent(1))
    let host = await SerenaAppHost.start(root: view, width: 120, height: 80)
    _ = try await host.commitAndRender(at: 0)
    if host.needsCommit { _ = try await host.commitAndRender(at: 0.01) }
    #expect(sizes.last == [120, 80])
    try await host.dispatch(.resize(width: 160, height: 90), at: 0.02)
    _ = try await host.commitAndRender(at: 0.03)
    if host.needsCommit { _ = try await host.commitAndRender(at: 0.04) }
    #expect(sizes.last == [160, 90])
    #expect(!host.needsCommit)
  }
}
