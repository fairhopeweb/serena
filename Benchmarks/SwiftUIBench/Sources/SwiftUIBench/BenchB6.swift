import AppKit
import SwiftUI

private struct B6DashboardCardData: Identifiable {
  let id: Int
  let title: String
  let value: String
  let accent: Color
}

private struct B6DashboardCardView: View {
  let card: B6DashboardCardData
  let tracker: EvalTracker

  var body: some View {
    let _ = tracker.recordBodyEval(id: card.id)
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Circle()
          .fill(card.accent)
          .frame(width: 8, height: 8)
        Text(card.title)
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(Color(white: 0.78))
          .lineLimit(1)
        Spacer(minLength: 2)
      }
      Text(card.value)
        .font(.system(size: 15, weight: .bold, design: .monospaced))
        .foregroundStyle(.white)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(Color(red: 0.12, green: 0.13, blue: 0.17))
        .overlay(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(Color(white: 0.22), lineWidth: 1)
        )
    )
  }
}

private struct B6DashboardView: View {
  let rows: [[B6DashboardCardData]]
  let tracker: EvalTracker

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Serena Cross-Framework Cold-Start Dashboard")
          .font(.system(size: 15, weight: .bold))
          .foregroundStyle(.white)
        Spacer()
        Text("64 Metrics • 1280x800")
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(Color.cyan)
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .background(Capsule().fill(Color.cyan.opacity(0.16)))
      }
      VStack(spacing: 8) {
        ForEach(rows.indices, id: \.self) { rowIdx in
          HStack(spacing: 8) {
            ForEach(rows[rowIdx]) { card in
              B6DashboardCardView(card: card, tracker: tracker)
            }
          }
        }
      }
      Spacer(minLength: 0)
    }
    .padding(16)
    .frame(width: 1280, height: 800)
    .background(Color(red: 0.07, green: 0.08, blue: 0.10))
  }
}

@MainActor
func runBenchB6(processStartTime: ContinuousClock.Instant) -> BenchResult {
  let palette: [Color] = [
    Color(red: 0.24, green: 0.62, blue: 0.98),
    Color(red: 0.20, green: 0.78, blue: 0.56),
    Color(red: 0.96, green: 0.66, blue: 0.22),
    Color(red: 0.92, green: 0.34, blue: 0.44),
    Color(red: 0.68, green: 0.46, blue: 0.96),
    Color(red: 0.24, green: 0.80, blue: 0.84),
  ]

  let rowCount = 8
  let colCount = 8
  let cardCount = rowCount * colCount
  var rows: [[B6DashboardCardData]] = []
  rows.reserveCapacity(rowCount)
  for r in 0..<rowCount {
    var row: [B6DashboardCardData] = []
    row.reserveCapacity(colCount)
    for c in 0..<colCount {
      let idx = r * colCount + c
      row.append(
        B6DashboardCardData(
          id: idx,
          title: "Metric \(idx + 1)",
          value: "\(120 + idx * 17)",
          accent: palette[idx % palette.count]
        )
      )
    }
    rows.append(row)
  }

  let tracker = EvalTracker()
  let host = HeadlessSwiftUIHost(
    width: 1280,
    height: 800,
    scaleFactor: 2.0,
    enableOffscreenMetal: false,
    rootView: B6DashboardView(rows: rows, tracker: tracker)
  )
  defer { host.close() }

  // Complete the first full SwiftUI evaluation + layout + CoreAnimation/AppKit display pass,
  // including synchronous rasterization into the 2x display backing so real pixels are drawn.
  host.flushFrame(forceInitialLayout: true)
  let backingRep = host.cacheDisplayBacking()

  let elapsedMs = durationMs(ContinuousClock.now - processStartTime)
  let rss = currentPhysFootprintMiB()
  let maxRSS = currentRuMaxRSSMiB()
  let pixels = host.sampleBitmapPixels(backingRep)
  let fps = elapsedMs > 0.0 ? 1_000.0 / elapsedMs : 0.0
  let notes =
    "cold_first_frame=true,cards=\(cardCount),initial_mounts=\(tracker.initialMounts),"
    + "nonzero_pixels=\(pixels.nonZero)/\(pixels.totalSampled),"
    + "distinct_colors=\(pixels.distinctColors),ru_maxrss_mib=\(formatDouble(maxRSS))"

  return BenchResult(
    bench: "b6",
    p50Ms: elapsedMs,
    p95Ms: elapsedMs,
    p99Ms: elapsedMs,
    meanMs: elapsedMs,
    minMs: elapsedMs,
    maxMs: elapsedMs,
    fps: fps,
    droppedFrames: 0,
    totalFrames: 1,
    realizedNodes: cardCount,
    rssMiB: rss,
    notes: notes
  )
}
