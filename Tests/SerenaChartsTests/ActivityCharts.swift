import Observation
import SerenaCharts
import SerenaCore
import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@AppActor
@Observable
final class ActivityProbe {
  var selection = ChartSelection<Date>()

  var binding: Binding<ChartSelection<Date>> {
    Binding(get: { self.selection }, set: { self.selection = $0 })
  }
}

func hour(_ value: Double) -> Date {
  Date(timeIntervalSince1970: value * 3_600)
}

/// Four 256 × 80 plots with a 44-point Y axis and a 16-point X axis.
struct ActivityCharts: View {
  let probe: ActivityProbe

  private let time = ChartAxis.time(hour(0)...hour(4), extent: 16, grid: false) {
    "\(Int($0.timeIntervalSince1970 / 3_600))h"
  }

  private let count = ChartAxis.linear(0...8, extent: 44, grid: false) { "\(Int($0)) units" }

  var body: some View {
    VStack(spacing: 0) {
      Chart("Hourly spend", x: time, y: count) {
        BarMark(x: hour(0.25), y: 2, unit: .hour, series: "Build", color: .red)
        BarMark(x: hour(0.75), y: 3, unit: .hour, series: "Test", color: .green)
        BarMark(x: hour(2), y: 1, unit: .hour, series: "Build", color: .red)
      }
      .chartXSelection(probe.binding)
      .frame(width: 300, height: 96)

      let lanes = ChartAxis.categories(["Test", "Idle", "Build"], extent: 44) { $0 }
      Chart("Runs", x: time, y: lanes) {
        BarMark(xStart: hour(0), xEnd: hour(2), y: "Test", height: 10, color: .green)
        BarMark(xStart: hour(2), xEnd: hour(4), y: "Build", height: 10, color: .red)
      }
      .chartXSelection(probe.binding)
      .frame(width: 300, height: 96)

      Chart("Context", x: time, y: count) {
        for t in [hour(0), hour(2), hour(4)] {
          AreaMark(x: t, y: 4, series: "Build", color: .green.opacity(0.3))
          LineMark(x: t, y: 4, series: "Build", color: .green)
          AreaMark(x: t, y: 2, series: "Test", color: .red.opacity(0.3))
          LineMark(x: t, y: 2, series: "Test", color: .red)
        }
        RuleMark(
          y: 6, color: .black, style: StrokeStyle(lineWidth: 2, dash: [6, 6]),
          annotation: "Limit")
      }
      .chartXSelection(probe.binding)
      .frame(width: 300, height: 96)

      Chart("Scatter", x: .linear(0...4, extent: 16, grid: false) { "\(Int($0))s" }, y: count) {
        RectangleMark(xStart: 0, xEnd: 1, yStart: 0, yEnd: 2, color: .orange)
        PointMark(x: 1, y: 5, series: "Test", color: .green, radius: 5)
        PointMark(x: 3, y: 2, series: "Build", color: .red, radius: 5)
      }
      .frame(width: 300, height: 96)
    }
  }
}
