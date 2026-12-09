import Observation
import SwiftUI

@MainActor
@Observable
private final class B1ItemModel: Identifiable {
  let id: Int
  let title: String
  let accentIndex: Int
  var count: Int = 0

  init(id: Int, title: String, accentIndex: Int) {
    self.id = id
    self.title = title
    self.accentIndex = accentIndex
  }
}

@MainActor
@Observable
private final class B1GroupModel: Identifiable {
  let id: Int
  let title: String
  let items: [B1ItemModel]

  init(id: Int, title: String, items: [B1ItemModel]) {
    self.id = id
    self.title = title
    self.items = items
  }
}

private let b1Palette: [Color] = [
  Color(red: 0.24, green: 0.62, blue: 0.98),
  Color(red: 0.20, green: 0.78, blue: 0.56),
  Color(red: 0.96, green: 0.66, blue: 0.22),
  Color(red: 0.92, green: 0.34, blue: 0.44),
  Color(red: 0.68, green: 0.46, blue: 0.96),
  Color(red: 0.24, green: 0.80, blue: 0.84),
]

private struct B1CardRowView: View {
  let item: B1ItemModel
  let tracker: EvalTracker

  var body: some View {
    let _ = tracker.recordBodyEval(id: item.id)
    HStack(spacing: 8) {
      Circle()
        .fill(b1Palette[item.accentIndex % b1Palette.count])
        .frame(width: 8, height: 8)
      Text(item.title)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.white)
        .lineLimit(1)
      Spacer(minLength: 4)
      Text("\(item.count)")
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(Color(white: 0.82))
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background(
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(Color(red: 0.14, green: 0.15, blue: 0.19))
    )
  }
}

private struct B1GroupView: View {
  let group: B1GroupModel
  let tracker: EvalTracker

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(group.title)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color(white: 0.65))
        .padding(.horizontal, 4)
      VStack(spacing: 3) {
        ForEach(group.items) { item in
          B1CardRowView(item: item, tracker: tracker)
        }
      }
    }
    .padding(8)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(Color(red: 0.10, green: 0.11, blue: 0.14))
    )
  }
}

private struct B1RootView: View {
  let groups: [B1GroupModel]
  let tracker: EvalTracker

  var body: some View {
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(groups) { group in
          B1GroupView(group: group, tracker: tracker)
        }
      }
      .padding(12)
    }
    .frame(width: 1440, height: 900)
    .background(Color(red: 0.07, green: 0.08, blue: 0.10))
  }
}

@MainActor
func runBenchB1(
  benchID: String,
  groupCount: Int,
  rowsPerGroup: Int,
  warmupFrames: Int,
  measuredFrames: Int
) -> BenchResult {
  let totalCards = groupCount * rowsPerGroup
  let tracker = EvalTracker()

  var groups: [B1GroupModel] = []
  groups.reserveCapacity(groupCount)
  for g in 0..<groupCount {
    var items: [B1ItemModel] = []
    items.reserveCapacity(rowsPerGroup)
    for r in 0..<rowsPerGroup {
      let id = g * rowsPerGroup + r
      items.append(
        B1ItemModel(
          id: id,
          title: "Group \(g) Card \(r)",
          accentIndex: (g + r) % b1Palette.count
        )
      )
    }
    groups.append(B1GroupModel(id: g, title: "Group \(g)", items: items))
  }

  let host = HeadlessSwiftUIHost(
    width: 1440,
    height: 900,
    rootView: B1RootView(groups: groups, tracker: tracker)
  )
  defer { host.close() }

  // Initial mount + layout + display pass.
  host.flushFrame(forceInitialLayout: true)

  // Warmup frames rotating 1 leaf mutation across groups.
  for i in 0..<warmupFrames {
    let g = i % groupCount
    let r = (i / groupCount) % rowsPerGroup
    groups[g].items[r].count += 1
    host.flushFrame()
  }

  let clock = ContinuousClock()
  var samples: [Double] = []
  samples.reserveCapacity(measuredFrames)
  tracker.measuring = true

  for i in 0..<measuredFrames {
    let idx = warmupFrames + i
    let g = idx % groupCount
    let r = (idx / groupCount) % rowsPerGroup

    let start = clock.now
    groups[g].items[r].count += 1
    host.flushFrame()
    let elapsed = durationMs(clock.now - start)
    samples.append(elapsed)
  }

  tracker.measuring = false

  let stats = SampleStats(samplesMs: samples)
  let fps = stats.meanMs > 0.0 ? 1_000.0 / stats.meanMs : 0.0
  let rss = currentPhysFootprintMiB()
  let maxRSS = currentRuMaxRSSMiB()
  let notes =
    "cards=\(totalCards),body_evals=\(tracker.measuredBodyEvals),"
    + "initial_mounts=\(tracker.initialMounts),ru_maxrss_mib=\(formatDouble(maxRSS))"

  return BenchResult(
    bench: benchID,
    p50Ms: stats.p50Ms,
    p95Ms: stats.p95Ms,
    p99Ms: stats.p99Ms,
    meanMs: stats.meanMs,
    minMs: stats.minMs,
    maxMs: stats.maxMs,
    fps: fps,
    droppedFrames: 0,
    totalFrames: measuredFrames,
    realizedNodes: totalCards,
    rssMiB: rss,
    notes: notes
  )
}
