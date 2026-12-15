import Serena
import SerenaCharts

/// A twelve-hour example with a common time scale for all three plots.
struct ActivityHistory: View {
  @State private var selection = ChartSelection<Double>()
  @Environment(\.theme) private var theme
  private let runs = [2, 1, 4, 2, 6, 5, 1, 2, 4, 5, 4, 2]
  private let usage = [10, 12, 17, 20, 23, 30, 33, 39, 46, 50, 58, 62]

  private func runLabel(_ count: Int) -> String {
    count == 1 ? "1 run" : "\(count) runs"
  }

  @AppActor private var readout: String {
    if let range = selection.range {
      let total = runs.indices.reduce(into: 0) { total, index in
        if range.contains(Double(index) + 0.5) { total += runs[index] }
      }
      return "\(runLabel(total)) selected"
    }
    if let x = selection.hover, x.isFinite, (0...12).contains(x) {
      let index = min(Int(x), runs.count - 1)
      return "\(index + 8)h   \(runLabel(runs[index]))   \(usage[index])%"
    }
    return "Today"
  }

  private var hours: ChartAxis {
    .linear(0...12, tickCount: 4, extent: 0, grid: false) { "\(Int($0) + 8)h" }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Activity").font(ReferenceFonts.shared.font(13, weight: 600))
        Spacer()
        Text(readout).font(ReferenceFonts.shared.font(11).monospacedDigit())
          .foregroundStyle(theme.palette.foregroundMuted)
      }

      .fillCrossAxis()
      let counts = ChartAxis.linear(0...8, tickCount: 2, extent: 36) { "\(Int($0))" }
      Chart("Agent runs by hour", x: hours, y: counts) {
        for index in runs.indices {
          BarMark(
            x: Double(index) + 0.5, y: Double(runs[index]),
            color: theme.palette.accent, cornerRadius: 2)
        }
      }
      .chartXSelection($selection, color: theme.palette.foreground)
      .fillCrossAxis()
      .frame(height: 52)

      let lanes = ChartAxis.categories(["Test", "Edit"], extent: 36) { $0 }
      Chart("Workspace activity", x: hours, y: lanes) {
        BarMark(xStart: 0.0, xEnd: 2.8, y: "Edit", height: 8, color: .teal, cornerRadius: 4)
        BarMark(xStart: 3.1, xEnd: 6.0, y: "Test", height: 8, color: .orange, cornerRadius: 4)
        BarMark(xStart: 5.7, xEnd: 9.2, y: "Edit", height: 8, color: .teal, cornerRadius: 4)
        BarMark(xStart: 9.5, xEnd: 12.0, y: "Test", height: 8, color: .orange, cornerRadius: 4)
      }
      .chartXSelection($selection, color: theme.palette.foreground)
      .fillCrossAxis()
      .frame(height: 40)

      let time = ChartAxis.linear(0...12, tickCount: 4, extent: 18, grid: false) {
        "\(Int($0) + 8)h"
      }
      let percent = ChartAxis.linear(0...100, tickCount: 2, extent: 36) { "\(Int($0))%" }
      Chart("Context used", x: time, y: percent) {
        for index in usage.indices {
          let x = Double(index) + 0.5
          AreaMark(x: x, y: Double(usage[index]), color: theme.palette.accent.opacity(0.15))
          LineMark(x: x, y: Double(usage[index]), color: theme.palette.accent)
        }
        RuleMark(
          y: 80, color: theme.palette.foregroundSubtle,
          style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
      }
      .chartXSelection($selection, color: theme.palette.foreground)
      .fillCrossAxis()
      .frame(height: 78)
    }
    .fillCrossAxis()
  }
}
