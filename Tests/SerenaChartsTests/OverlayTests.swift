import SerenaCharts
import SerenaCore
import SerenaLayout
import SerenaTesting
import SerenaUI
import Testing

@AppActor
private final class OverlayProbe {
  var proxy: ChartProxy?
  var category: String?
}

private struct NumericPlot: View {
  @State private var selection = ChartSelection<Double>()

  var body: some View {
    let axis = ChartAxis.linear(0...8, extent: 0, grid: false) { "\(Int($0))" }
    Chart("Average", x: axis, y: axis) {
      if let hover = selection.hover {
        RuleMark(x: hover, annotation: "Current")
      }
      if let range = selection.range {
        RectangleMark(xStart: range.lowerBound, xEnd: range.upperBound)
      }
      LineMark(x: -2, y: 2)
      LineMark(x: 10, y: 2)
    }
    .chartXSelection($selection)
    .frame(height: 80)
  }
}

@Suite("Chart overlays")
struct OverlayTests {
  @Test("A state binding drives conditional marks and clamps a drag leaving the window")
  @AppActor
  func stateSelection() async throws {
    let session = try await HeadlessSession(width: 160, height: 80) { NumericPlot() }
    try await session.settle()
    let plot = try await session.framebuffer()
    #expect(plot.pixel(x: 40, y: 60) != plot.pixel(x: 40, y: 10))
    func send(_ x: Float, _ phase: PointerPhase) async throws {
      let event = PointerEvent(position: SIMD2(x, 10), button: .primary, phase: phase)
      try await session.host.dispatch(.pointer(event))
      try await session.settle()
    }
    try await send(40, .moved)
    #expect(try await session.treeJSON().contains("Rule, Current, 2"))
    try await send(40, .down)
    try await send(180, .moved)
    try await send(180, .up)
    let tree = try await session.treeJSON()
    #expect(!tree.contains("Rule, Current"))
    #expect(tree.contains("Range, 2 – 8"))
    try await session.click(at: SIMD2(20, 10))
    #expect(try await !session.treeJSON().contains("Range,"))
  }

  @Test("A custom overlay gets the measured inset plot and keeps sparse weeks after resize")
  @AppActor
  func customOverlay() async throws {
    let probe = OverlayProbe()
    let weeks = ChartAxis.categories(["W3", "W4", "W5"], extent: 20) { $0 }
    let count = ChartAxis.linear(0...10, extent: 40) { "\(Int($0)) commits" }
    let session = try await HeadlessSession(width: 340, height: 120) {
      Chart("Commits", x: weeks, y: count) {
        BarMark(x: "W3", y: 5, color: .red)
        BarMark(x: "W5", y: 9, color: .green)
      }
      .chartOverlay { proxy in
        Color.clear.contentShape(Rectangle())
          .onContinuousHover { phase in
            probe.proxy = proxy
            if case .active(let point) = phase {
              probe.category = proxy.value(atX: point.x - proxy.plotFrame.x, as: String.self)
            } else {
              probe.category = nil
            }
          }
      }
    }
    try await session.settle()
    let hover = PointerEvent(position: SIMD2(190, 40), phase: .moved)
    try await session.host.dispatch(.pointer(hover))
    #expect(probe.category == "W4")
    #expect(probe.proxy?.plotFrame == LayoutRect(x: 40, y: 0, width: 300, height: 100))
    #expect(probe.proxy?.position(forX: "W5") == 250)
    #expect(probe.proxy?.value(atX: 300, as: String.self) == "W5")
    try await session.host.dispatch(.resize(width: 220, height: 140))
    try await session.settle()
    try await session.host.dispatch(.pointer(hover))
    #expect(probe.category == "W5")
    #expect(probe.proxy?.plotFrame == LayoutRect(x: 40, y: 0, width: 180, height: 120))
    #expect(probe.proxy?.position(forX: "W5") == 150)
    try await session.host.dispatch(.pointer(PointerEvent(position: SIMD2(10, 40), phase: .moved)))
    #expect(probe.category == nil)
  }
}
