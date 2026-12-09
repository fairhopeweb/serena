import Darwin
import Foundation
import SwiftUI

@MainActor
func runBenchB5() -> BenchResult {
  let width: CGFloat = 1280
  let height: CGFloat = 800
  let columns = 25
  let rows = 10
  let cardCount = columns * rows
  let targetPeriodMs = 1_000.0 / 120.0
  let runDurationMs = 1_000.0
  let stallEveryNFrames = 6
  let stallDurationMs = 25.0
  let dropThresholdMs = 12.0
  let dt = 1.0 / 120.0

  let model = SpringSceneModel(
    columns: columns,
    rows: rows,
    viewportWidth: Double(width),
    viewportHeight: Double(height)
  )
  let tracker = EvalTracker()

  let host = HeadlessSwiftUIHost(
    width: width,
    height: height,
    scaleFactor: 2.0,
    enableOffscreenMetal: true,
    rootView: SpringCanvasView(
      model: model,
      width: width,
      height: height,
      tracker: tracker
    )
  )
  defer { host.close() }

  // Warm up 10 frames before starting the 1.0s wall-clock measurement window.
  for _ in 0..<10 {
    model.step(dt: dt)
    host.flushAndRenderMetalFrame()
  }

  let clock = ContinuousClock()
  let runStart = clock.now
  var lastFrameEnd = runStart
  var frameIndex = 0
  var stallCount = 0
  var hashSink: UInt64 = 0
  var intervalsMs: [Double] = []
  intervalsMs.reserveCapacity(140)
  tracker.measuring = true

  while durationMs(clock.now - runStart) < runDurationMs {
    let frameStart = clock.now

    // Every 6th frame, run 25.0 ms of deterministic CPU busy-work on @MainActor.
    if frameIndex % stallEveryNFrames == 0 {
      stallCount += 1
      hashSink ^= burnFNV1aBusyWork(
        milliseconds: stallDurationMs,
        seed: UInt64(frameIndex + 1)
      )
    }

    model.step(dt: dt)
    host.flushAndRenderMetalFrame()

    // Pace to 120 Hz (8.333 ms period) without adding extra artificial delay after overruns.
    // Leave a 3.5 ms spin margin so macOS usleep timer coalescing does not inflate 8.33 ms frames.
    let workElapsedMs = durationMs(clock.now - frameStart)
    let remainingMs = targetPeriodMs - workElapsedMs
    if remainingMs > 3.5 {
      let sleepUs = UInt32((remainingMs - 3.2) * 1_000.0)
      if sleepUs > 0 {
        usleep(sleepUs)
      }
    }
    while durationMs(clock.now - frameStart) < targetPeriodMs {}

    let frameEnd = clock.now
    let dtMs = durationMs(frameEnd - lastFrameEnd)
    intervalsMs.append(dtMs)
    lastFrameEnd = frameEnd
    frameIndex += 1
  }

  let totalElapsedSec = max(durationMs(clock.now - runStart) / 1_000.0, 0.001)
  tracker.measuring = false

  let stats = SampleStats(samplesMs: intervalsMs)
  let totalFrames = intervalsMs.count
  let fps = Double(totalFrames) / totalElapsedSec
  let droppedFrames = intervalsMs.filter { $0 > dropThresholdMs }.count
  let rss = currentPhysFootprintMiB()
  let maxRSS = currentRuMaxRSSMiB()
  let notes =
    "app_stalls=\(stallCount),main_actor_coupled,body_evals=\(tracker.measuredBodyEvals),"
    + "hash=\(String(hashSink, radix: 16)),ru_maxrss_mib=\(formatDouble(maxRSS))"

  return BenchResult(
    bench: "b5",
    p50Ms: stats.p50Ms,
    p95Ms: stats.p95Ms,
    p99Ms: stats.p99Ms,
    meanMs: stats.meanMs,
    minMs: stats.minMs,
    maxMs: stats.maxMs,
    fps: fps,
    droppedFrames: droppedFrames,
    totalFrames: totalFrames,
    realizedNodes: cardCount,
    rssMiB: rss,
    notes: notes
  )
}
