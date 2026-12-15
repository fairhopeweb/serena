import SerenaCore
import SerenaLayout
import SerenaUI
import Testing

@testable import SerenaCharts

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Chart domains and plot layout")
struct ScaleTests {
  private let axis = ChartAxis.linear(0...10, extent: 0) { String($0) }

  @Test("Time values round-trip without losing precision to large epoch offsets")
  func time() throws {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let end = start.addingTimeInterval(0.25)
    let time = ChartAxis.time(start...end, tickCount: 3, extent: 20) { _ in "Time" }
    let y = ChartAxis.linear(-2...3, extent: 40) { String($0) }
    let proxy = ChartProxy(x: time, y: y, size: SIMD2(240, 120))
    #expect(proxy.plotFrame == LayoutRect(x: 40, y: 0, width: 200, height: 100))
    let midpoint = start.addingTimeInterval(0.125)
    #expect(time.ticks() == [.date(start), .date(midpoint), .date(end)])
    #expect(proxy.value(atX: 100, as: Date.self) == midpoint)
    #expect(proxy.position(forX: midpoint) == 100)
    #expect(proxy.value(atX: 100, as: Double.self) == nil)
    #expect(proxy.position(forX: 0) == nil)
    #expect(proxy.value(atY: 60, as: Int.self) == 0)
    #expect(proxy.value(atY: 50, as: Float.self) == 0.5)
    #expect(proxy.position(forY: 3) == 0)
    #expect(proxy.position(forY: -2) == 100)
    #expect(proxy.value(atX: -1, as: Date.self) == nil)
    #expect(proxy.value(atX: 201, as: Date.self) == nil)
    #expect(proxy.value(atY: .nan, as: Double.self) == nil)
    #expect(proxy.position(forY: Double.infinity) == nil)
  }

  @Test("Degenerate, empty, tiny and overflow-prone domains remain finite")
  func extremes() {
    let single = ChartAxis.linear(3...3) { String($0) }
    let keys = ChartAxis.categories([]) { $0 }
    let empty = ChartProxy(x: keys, y: single, size: SIMD2(150, 80))
    #expect(empty.value(atX: 0, as: String.self) == nil)
    #expect(empty.position(forX: "") == nil)
    #expect(empty.position(forY: 3) == 29)
    #expect(single.ticks() == [.number(3)])
    let tiny = ChartProxy(x: single, y: keys, size: SIMD2(1, .infinity))
    #expect(tiny.plotFrame.size == .zero)
    #expect(tiny.value(atX: 0, as: Double.self) == nil)
    #expect(tiny.value(atY: 0, as: String.self) == nil)
    let top = Double.greatestFiniteMagnitude
    let wide = ChartAxis.linear(-top...top, tickCount: Int.max) { String($0) }
    let proxy = ChartProxy(x: wide, y: axis, size: SIMD2(100, 120))
    #expect(wide.ticks().count == 256)
    #expect(proxy.position(forX: 0) == 50)
    #expect(proxy.value(atX: 50, as: Double.self) == 0)
    #expect(proxy.value(atX: 100, as: Int.self) == nil)
    #expect(proxy.value(atX: 100, as: Float.self) == nil)
    let invalid = ChartScale.linear(0...Double.infinity)
    #expect(invalid.coordinate(at: 0) == nil)
    #expect(invalid.fraction(.number(1)) == nil)
  }

  @Test("Sparse categories have stable bands, signed stacks and no phantom or duplicate lanes")
  func categories() {
    let categories = ChartAxis.categories(["Z", "empty", "Z", "A"], extent: 0) { $0 }
    let number = ChartAxis.linear(-5...5, extent: 0) { String($0) }
    let chart = Chart("Events", x: number, y: categories) {
      BarMark(x: 2, y: "Z", height: 10)
      BarMark(x: -1, y: "Z", height: 10)
      BarMark(x: 6, y: "Z", height: 10)
      BarMark(x: -2, y: "Z", height: 10)
      BarMark(x: 1, y: "absent")
      BarMark(x: .nan, y: "Z")
      BarMark(xStart: -12, xEnd: 1, y: "A", height: 10)
    }
    let proxy = ChartProxy(x: chart.x, y: chart.y, size: SIMD2(100, 60))
    #expect(proxy.position(forY: "Z") == 10)
    #expect(proxy.value(atY: 30, as: String.self) == "empty")
    #expect(proxy.value(atY: 60, as: String.self) == "A")
    let layout = ChartLayout(proxy: proxy, marks: chart.marks)
    let rects = layout.elements.compactMap(\.bounds)
    #expect(
      rects == [
        LayoutRect(x: 50, y: 5, width: 20, height: 10),
        LayoutRect(x: 40, y: 5, width: 10, height: 10),
        LayoutRect(x: 70, y: 5, width: 30, height: 10),
        LayoutRect(x: 20, y: 5, width: 20, height: 10),
        LayoutRect(x: 0, y: 45, width: 60, height: 10),
      ])
  }

  @Test("Buckets floor before the epoch and clip to the visible time interval")
  func partialBuckets() {
    let time = ChartAxis.time(hour(-0.5)...hour(1.5), extent: 0) { _ in "" }
    let chart = Chart("Hours", x: time, y: axis) {
      BarMark(x: hour(-0.1), y: 5, unit: .hour)
      BarMark(x: hour(0), y: 4, unit: .hour)
      BarMark(x: hour(1.25), y: 10, unit: .hour)
      BarMark(x: hour(8), y: 4, unit: .hour)
    }
    let proxy = ChartProxy(x: time, y: axis, size: SIMD2(200, 100))
    let layout = ChartLayout(proxy: proxy, marks: chart.marks)
    #expect(
      layout.elements.compactMap(\.bounds) == [
        LayoutRect(x: 0, y: 50, width: 50, height: 50),
        LayoutRect(x: 50, y: 60, width: 100, height: 40),
        LayoutRect(x: 150, y: 0, width: 50, height: 100),
      ])
  }

  @Test("Invalid samples break a line without corrupting other interleaved series")
  func missingValues() throws {
    let chart = Chart("Events", x: axis, y: axis) {
      LineMark(x: 1, y: 1, series: "A")
      LineMark(x: 1, y: 2, series: "B")
      LineMark(x: 2, y: Double.nan, series: "A")
      LineMark(x: 3, y: 3, series: "A")
      LineMark(x: 3, y: 5, series: "B")
      RuleMark(x: Double.infinity)
      PointMark(x: 0, y: 0, radius: .nan)
    }
    let proxy = ChartProxy(x: axis, y: axis, size: SIMD2(100, 100))
    let layout = ChartLayout(proxy: proxy, marks: chart.marks)
    try #require(layout.elements.count == 4)
    guard case .line(nil, _) = layout.elements[2].shape,
      case .line(let first?, _) = layout.elements[3].shape
    else {
      Issue.record("Series connected across an invalid sample")
      return
    }
    #expect(first == SIMD2(10, 80))
  }
}
