import AppKit
import Darwin
import Foundation
import Observation
import SwiftUI
import Synchronization

@MainActor
@Observable
private final class B3ScrollCommand {
  var targetRow: Int = 0
  var jumpSeq: Int = 0
}

private struct B3ListRowView: View {
  let index: Int
  let tracker: EvalTracker

  var body: some View {
    let height = 32.0 + CGFloat(index % 5) * 12.0
    let _ = tracker.recordBodyEval(id: index)
    HStack(spacing: 10) {
      Text("#\(index)")
        .font(.system(size: 11, weight: .semibold, design: .monospaced))
        .foregroundStyle(Color.cyan)
        .frame(width: 72, alignment: .leading)
      Text("Variable-height virtualized row \(index) — payload band \(index % 5)")
        .font(.system(size: 12))
        .foregroundStyle(.white)
        .lineLimit(1)
      Spacer(minLength: 8)
      Text("\(Int(height))px")
        .font(.system(size: 10, design: .monospaced))
        .foregroundStyle(Color(white: 0.65))
    }
    .padding(.horizontal, 12)
    .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
    .background(
      index % 2 == 0
        ? Color(red: 0.11, green: 0.12, blue: 0.15)
        : Color(red: 0.13, green: 0.14, blue: 0.18)
    )
    .listRowInsets(EdgeInsets())
    .listRowSeparator(.hidden)
    .onAppear {
      tracker.recordAppear(id: index)
    }
    .onDisappear {
      tracker.recordDisappear(id: index)
    }
  }
}

private struct B3JumpTriggerView: View {
  let command: B3ScrollCommand
  let proxy: ScrollViewProxy

  var body: some View {
    Color.clear
      .frame(width: 0, height: 0)
      .onChange(of: command.jumpSeq) { _, _ in
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
          proxy.scrollTo(command.targetRow, anchor: .top)
        }
      }
  }
}

private struct B3RootView: View {
  let rowCount: Int
  let command: B3ScrollCommand
  let tracker: EvalTracker

  var body: some View {
    ScrollViewReader { proxy in
      List(0..<rowCount, id: \.self) { index in
        B3ListRowView(index: index, tracker: tracker)
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(Color(red: 0.08, green: 0.09, blue: 0.11))
      .background(B3JumpTriggerView(command: command, proxy: proxy))
    }
    .frame(width: 1280, height: 800)
  }
}

/// Hard wall-clock watchdog so eager SwiftUI List materialization on 1M rows
/// cannot hang past the 20s limit, emitting valid JSON cleanly on timeout.
private final class BenchWatchdog: Sendable {
  private let finished = Atomic<Bool>(false)
  private let benchID: String
  private let rowCount: Int
  private let startTime: ContinuousClock.Instant

  init(benchID: String, rowCount: Int, startTime: ContinuousClock.Instant, timeoutSeconds: Double) {
    self.benchID = benchID
    self.rowCount = rowCount
    self.startTime = startTime

    let sleepMicroseconds = UInt32(max(timeoutSeconds, 1.0) * 1_000_000.0)
    Thread.detachNewThread { [self] in
      usleep(sleepMicroseconds)
      let wasFinished = self.finished.exchange(true, ordering: .acquiringAndReleasing)
      if !wasFinished {
        let elapsedMs = durationMs(ContinuousClock.now - self.startTime)
        let rss = currentPhysFootprintMiB()
        let maxRSS = currentRuMaxRSSMiB()
        let result = BenchResult(
          bench: self.benchID,
          p50Ms: elapsedMs,
          p95Ms: elapsedMs,
          p99Ms: elapsedMs,
          meanMs: elapsedMs,
          minMs: elapsedMs,
          maxMs: elapsedMs,
          fps: 0.0,
          droppedFrames: 0,
          totalFrames: 0,
          realizedNodes: 0,
          rssMiB: rss,
          notes: "timeout_or_eager_materialization,rows=\(self.rowCount),"
            + "timeout_ms=\(formatDouble(elapsedMs)),ru_maxrss_mib=\(formatDouble(maxRSS))"
        )
        let line = result.toSingleLineJSON() + "\n"
        line.withCString { ptr in
          _ = write(STDOUT_FILENO, ptr, strlen(ptr))
        }
        _exit(0)
      }
    }
  }

  func disarm() -> Bool {
    !finished.exchange(true, ordering: .acquiringAndReleasing)
  }
}

@MainActor
func runBenchB3(benchID: String, rowCount: Int) -> BenchResult {
  let warmupJumps = 5
  let measuredJumps = 40
  let timeoutSeconds = 20.0

  let clock = ContinuousClock()
  let overallStart = clock.now
  let watchdog = BenchWatchdog(
    benchID: benchID,
    rowCount: rowCount,
    startTime: overallStart,
    timeoutSeconds: timeoutSeconds
  )

  let command = B3ScrollCommand()
  let tracker = EvalTracker()

  let host = HeadlessSwiftUIHost(
    width: 1280,
    height: 800,
    rootView: B3RootView(
      rowCount: rowCount,
      command: command,
      tracker: tracker
    )
  )
  defer { host.close() }

  var peakRSS = currentPhysFootprintMiB()
  host.flushFrame(forceInitialLayout: true)
  peakRSS = max(peakRSS, currentPhysFootprintMiB())

  let mountElapsedMs = durationMs(clock.now - overallStart)
  let tableView = host.findEmbeddedTableView()

  let jumpTargets: [Int] = [
    0,
    rowCount / 2,
    (3 * rowCount) / 4,
    rowCount / 4,
    (9 * rowCount) / 10,
    rowCount / 8,
    (5 * rowCount) / 8,
    (7 * rowCount) / 8,
    (7 * rowCount) / 20,
    max(rowCount - 20, 0),
  ]
  var timedOut = false

  for i in 0..<warmupJumps {
    if durationMs(clock.now - overallStart) / 1_000.0 > timeoutSeconds {
      timedOut = true
      break
    }
    command.targetRow = jumpTargets[i % jumpTargets.count]
    command.jumpSeq += 1
    host.flushFrame()
    peakRSS = max(peakRSS, currentPhysFootprintMiB())
  }

  var samples: [Double] = []
  samples.reserveCapacity(measuredJumps)
  var verifiedJumps = 0
  var maxVisibleRows = 0
  tracker.measuring = true

  if !timedOut {
    for i in 0..<measuredJumps {
      if durationMs(clock.now - overallStart) / 1_000.0 > timeoutSeconds {
        timedOut = true
        break
      }
      let target = jumpTargets[i % jumpTargets.count]

      let start = clock.now
      command.targetRow = target
      command.jumpSeq += 1
      host.flushFrame()
      samples.append(durationMs(clock.now - start))
      peakRSS = max(peakRSS, currentPhysFootprintMiB())

      if let tv = tableView {
        let visibleRange = tv.rows(in: tv.visibleRect)
        if visibleRange.length > maxVisibleRows {
          maxVisibleRows = visibleRange.length
        }
        if target >= visibleRange.location - 20
          && target <= visibleRange.location + visibleRange.length + 20
        {
          verifiedJumps += 1
        }
      }
    }
  }

  tracker.measuring = false
  _ = watchdog.disarm()

  let stats = SampleStats(samplesMs: samples)
  let fps = stats.meanMs > 0.0 ? 1_000.0 / stats.meanMs : 0.0
  let maxRSS = currentRuMaxRSSMiB()
  let realized = max(maxVisibleRows, max(tracker.activeNodes.count, tracker.peakActiveNodes))
  let statusPrefix = timedOut ? "timeout_or_eager_materialization," : ""
  let notes =
    "\(statusPrefix)rows=\(rowCount),mount_ms=\(formatDouble(mountElapsedMs)),"
    + "completed_jumps=\(samples.count),verified_jumps=\(verifiedJumps),"
    + "active_rows=\(tracker.activeNodes.count),peak_rows=\(tracker.peakActiveNodes),"
    + "visible_rows=\(maxVisibleRows),body_evals=\(tracker.measuredBodyEvals),"
    + "ru_maxrss_mib=\(formatDouble(maxRSS))"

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
    totalFrames: samples.count,
    realizedNodes: realized,
    rssMiB: peakRSS,
    notes: notes
  )
}
