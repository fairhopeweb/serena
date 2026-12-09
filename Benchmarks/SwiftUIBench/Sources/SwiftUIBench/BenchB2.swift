import Observation
import SwiftUI

private struct B2SidebarConversation: Identifiable {
  let id: Int
  let title: String
  let preview: String
  let unread: Int
}

@MainActor
@Observable
private final class B2ChatRowModel: Identifiable {
  let id: Int
  let author: String
  let baseText: String
  let isAssistant: Bool
  var revision: Int = 0

  init(id: Int, author: String, baseText: String, isAssistant: Bool) {
    self.id = id
    self.author = author
    self.baseText = baseText
    self.isAssistant = isAssistant
  }
}

@MainActor
private final class B2ScrollBox {
  var proxy: ScrollViewProxy?
}

private struct B2SidebarRowView: View {
  let item: B2SidebarConversation
  let isSelected: Bool

  var body: some View {
    HStack(spacing: 8) {
      Circle()
        .fill(isSelected ? Color.blue : Color(white: 0.35))
        .frame(width: 8, height: 8)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.title)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.white)
          .lineLimit(1)
        Text(item.preview)
          .font(.system(size: 10))
          .foregroundStyle(Color(white: 0.62))
          .lineLimit(1)
      }
      Spacer(minLength: 4)
      if item.unread > 0 {
        Text("\(item.unread)")
          .font(.system(size: 10, weight: .bold, design: .monospaced))
          .foregroundStyle(.white)
          .padding(.horizontal, 5)
          .padding(.vertical, 2)
          .background(Capsule().fill(Color.blue.opacity(0.85)))
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(isSelected ? Color(red: 0.18, green: 0.22, blue: 0.30) : Color.clear)
    )
  }
}

private struct B2ChatRowView: View {
  let row: B2ChatRowModel
  let tracker: EvalTracker

  var body: some View {
    let _ = tracker.recordBodyEval(id: row.id)
    let barWidth = CGFloat(60 + ((row.revision * 17 + row.id * 7) % 380))
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(row.author)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(row.isAssistant ? Color.cyan : Color.green)
        Spacer()
        Text("rev \(row.revision)")
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(Color(white: 0.6))
      }
      Text("[\(row.id)] \(row.baseText) — token stream #\(row.revision)")
        .font(.system(size: 12))
        .foregroundStyle(.white)
        .lineLimit(1)
      RoundedRectangle(cornerRadius: 3, style: .continuous)
        .fill(row.isAssistant ? Color.cyan.opacity(0.65) : Color.blue.opacity(0.55))
        .frame(width: barWidth, height: 6)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, minHeight: 72, maxHeight: 72, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(Color(red: 0.13, green: 0.14, blue: 0.18))
    )
    .onAppear {
      tracker.recordAppear(id: row.id)
    }
    .onDisappear {
      tracker.recordDisappear(id: row.id)
    }
  }
}

private struct B2RootView: View {
  let sidebar: [B2SidebarConversation]
  let rows: [B2ChatRowModel]
  let scrollBox: B2ScrollBox
  let tracker: EvalTracker

  var body: some View {
    HStack(spacing: 0) {
      ScrollView(.vertical) {
        LazyVStack(spacing: 3) {
          ForEach(sidebar) { item in
            B2SidebarRowView(item: item, isSelected: item.id == 0)
          }
        }
        .padding(8)
      }
      .frame(width: 220)
      .background(Color(red: 0.09, green: 0.10, blue: 0.13))

      Rectangle()
        .fill(Color(white: 0.2))
        .frame(width: 1)

      ScrollViewReader { proxy in
        let _ = { scrollBox.proxy = proxy }()
        ScrollView(.vertical) {
          LazyVStack(spacing: 6) {
            ForEach(rows) { row in
              B2ChatRowView(row: row, tracker: tracker)
                .id(row.id)
            }
          }
          .padding(12)
        }
        .background(Color(red: 0.07, green: 0.08, blue: 0.10))
      }
    }
    .frame(width: 1440, height: 900)
  }
}

@MainActor
func runBenchB2() -> BenchResult {
  let sidebarCount = 40
  let rowCount = 3_000
  let warmupFrames = 30
  let measuredFrames = 240

  let sidebar = (0..<sidebarCount).map { idx in
    B2SidebarConversation(
      id: idx,
      title: "Thread #\(idx + 1)",
      preview: "Latest update on workspace task \(idx)",
      unread: idx % 4 == 0 ? (idx % 9) + 1 : 0
    )
  }

  let rows = (0..<rowCount).map { idx in
    B2ChatRowModel(
      id: idx,
      author: idx % 2 == 0 ? "Assistant" : "Engineer",
      baseText: "Streaming response payload for message \(idx)",
      isAssistant: idx % 2 == 0
    )
  }

  let scrollBox = B2ScrollBox()
  let tracker = EvalTracker()
  let host = HeadlessSwiftUIHost(
    width: 1440,
    height: 900,
    rootView: B2RootView(
      sidebar: sidebar,
      rows: rows,
      scrollBox: scrollBox,
      tracker: tracker
    )
  )
  defer { host.close() }

  // Mount and scroll timeline to tail row 2999.
  host.flushFrame(forceInitialLayout: true)
  scrollBox.proxy?.scrollTo(rowCount - 1, anchor: .bottom)
  host.flushFrame()
  // Extra settle pass for lazy layout stabilization after scrollTo.
  host.flushFrame()

  let tailRow = rows[rowCount - 1]
  for _ in 0..<warmupFrames {
    tailRow.revision += 1
    host.flushFrame()
  }

  let clock = ContinuousClock()
  var samples: [Double] = []
  samples.reserveCapacity(measuredFrames)
  tracker.measuring = true

  for _ in 0..<measuredFrames {
    let start = clock.now
    tailRow.revision += 1
    host.flushFrame()
    samples.append(durationMs(clock.now - start))
  }

  tracker.measuring = false

  let stats = SampleStats(samplesMs: samples)
  let fps = stats.meanMs > 0.0 ? 1_000.0 / stats.meanMs : 0.0
  let rss = currentPhysFootprintMiB()
  let maxRSS = currentRuMaxRSSMiB()
  let realized = max(tracker.activeNodes.count, 1)
  let notes =
    "container=LazyVStack,sidebar=\(sidebarCount),timeline_rows=\(rowCount),"
    + "active_rows=\(tracker.activeNodes.count),peak_rows=\(tracker.peakActiveNodes),"
    + "body_evals=\(tracker.measuredBodyEvals),ru_maxrss_mib=\(formatDouble(maxRSS))"

  return BenchResult(
    bench: "b2",
    p50Ms: stats.p50Ms,
    p95Ms: stats.p95Ms,
    p99Ms: stats.p99Ms,
    meanMs: stats.meanMs,
    minMs: stats.minMs,
    maxMs: stats.maxMs,
    fps: fps,
    droppedFrames: 0,
    totalFrames: measuredFrames,
    realizedNodes: realized,
    rssMiB: rss,
    notes: notes
  )
}
