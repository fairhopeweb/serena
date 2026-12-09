internal import Serena

// MARK: - B6 Dashboard View (64 Styled Cards)

private struct B6DashboardView: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 12) {
        Box()
          .frame(width: 10, height: 10)
          .background(Color.srgb(red: 0.25, green: 0.82, blue: 0.56))
          .cornerRadius(5)
        Text("Serena Cold Start Dashboard")
          .fontSize(18)
          .foregroundStyle(Color.srgb(red: 0.95, green: 0.97, blue: 1.0))
        Spacer()
        Text("64 Cards · 1280x800 @ 2x")
          .fontSize(12)
          .foregroundStyle(Color.srgb(red: 0.62, green: 0.70, blue: 0.82))
      }
      .padding(horizontal: 14, vertical: 10)
      .background(Color.srgb(red: 0.11, green: 0.13, blue: 0.18))
      .cornerRadius(10)

      VStack(alignment: .leading, spacing: 8) {
        ForEach(0..<8, id: \.self) { row in
          HStack(alignment: .center, spacing: 8) {
            ForEach(0..<8, id: \.self) { col in
              let idx = row * 8 + col
              let accent = Color.srgb(
                red: 0.22 + 0.08 * Float(col),
                green: 0.36 + 0.06 * Float(row),
                blue: 0.88 - 0.06 * Float(col)
              )
              VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 6) {
                  Box()
                    .frame(width: 8, height: 8)
                    .background(accent)
                    .cornerRadius(4)
                  Text("Card \(idx)")
                    .fontSize(11)
                    .foregroundStyle(Color.srgb(red: 0.90, green: 0.93, blue: 0.98))
                }
                Text("\(idx * 17 + 100) ops")
                  .fontSize(10)
                  .foregroundStyle(Color.srgb(red: 0.60, green: 0.68, blue: 0.80))
              }
              .padding(8)
              .frame(width: 146, height: 78)
              .background(Color.srgb(red: 0.13, green: 0.15, blue: 0.20))
              .cornerRadius(8)
              .border(Color.srgb(red: 0.24, green: 0.28, blue: 0.36), width: 1)
              .id("b6-card-\(idx)")
            }
          }
        }
      }
    }
    .padding(14)
    .frame(width: 1_280, height: 800)
    .background(Color.srgb(red: 0.06, green: 0.07, blue: 0.10))
    .id("b6-root")
  }
}

// MARK: - B5 Concurrency Results

private struct B5RenderResult: Sendable {
  let totalFrames: Int
  let intervalsMs: [Double]
  let renderThreadID: UInt64
  let elapsedSeconds: Double
  let checksum: UInt64
}

private struct B5AppResult: Sendable {
  let stallCount: Int
  let appThreadID: UInt64
  let checksum: UInt64
}

// MARK: - GPU Workloads (B4, B5, B6)

internal enum GPUWorkloads {
  private static let viewport = SIMD2<Float>(1_280, 800)
  private static let scale: Float = 2.0
  private static let clearColor = Color.srgb(red: 0.06, green: 0.07, blue: 0.10)

  @AppActor
  static func runB4() async throws -> BenchReport {
    let cardCount = 1_000
    let session = await startMetalSession()
    let dt = 1.0 / 120.0
    var simTime = 0.0
    var phase = 0

    _ = await commitSpringCards(
      session: session, count: cardCount, columns: 40, cardW: 32, cardH: 20,
      phase: phase, curve: .spring(.snappy), at: simTime
    )
    phase = 1
    _ = await commitSpringCards(
      session: session, count: cardCount, columns: 40, cardW: 32, cardH: 20,
      phase: phase, curve: .spring(.snappy), at: simTime
    )
    for _ in 0..<20 {
      simTime += dt
      _ = try await session.pipeline.renderFrame(at: simTime, readback: false)
    }

    let measuredFrames = 120
    let clock = ContinuousClock()
    var samplesMs: [Double] = []
    samplesMs.reserveCapacity(measuredFrames)
    var checksum: UInt64 = 0

    for frameIdx in 0..<measuredFrames {
      if frameIdx % 40 == 0 {
        phase = 1 - phase
        _ = await commitSpringCards(
          session: session, count: cardCount, columns: 40, cardW: 32, cardH: 20,
          phase: phase, curve: .spring(.snappy), at: simTime
        )
      }
      simTime += dt
      let t0 = clock.now
      let frameStats = try await session.pipeline.renderFrame(at: simTime, readback: false)
      samplesMs.append(durationMs(t0.duration(to: clock.now)))
      precondition(
        frameStats.activeAnimations >= cardCount,
        "Expected >= \(cardCount) active springs on frame \(frameIdx), "
          + "got \(frameStats.activeAnimations)"
      )
      checksum ^= UInt64(frameStats.instanceCount) ^ frameStats.frameIndex
    }
    consumeChecksum(checksum)

    return BenchReport.fromStats(
      bench: "b4",
      stats: LatencyStats.compute(from: samplesMs),
      totalFrames: measuredFrames,
      realizedNodes: cardCount,
      rssMiB: MemoryMetrics.physFootprintMiB(),
      notes: "backend=metal"
    )
  }

  @AppActor
  static func runB5() async throws -> BenchReport {
    let cardCount = 250
    let session = await startMetalSession()
    _ = await commitSpringCards(
      session: session, count: cardCount, columns: 25, cardW: 40, cardH: 48,
      phase: 0, curve: .spring(.smooth), at: 0.0
    )
    _ = await commitSpringCards(
      session: session, count: cardCount, columns: 25, cardW: 40, cardH: 48,
      phase: 1, curve: .spring(.smooth), at: 0.0
    )
    for w in 1...10 {
      _ = try await session.pipeline.renderFrame(at: Double(w) * (1.0 / 120.0), readback: false)
    }

    let baseSimTime = 1.0
    let windowStart = ContinuousClock.now
    let windowEnd = windowStart.advanced(by: .seconds(1))
    _ = await commitSpringCards(
      session: session, count: cardCount, columns: 25, cardW: 40, cardH: 48,
      phase: 0, curve: .spring(.smooth), at: baseSimTime
    )

    let pipeline = session.pipeline
    async let renderTask = runB5RenderLoop(
      pipeline: pipeline, baseSimTime: baseSimTime, windowStart: windowStart, windowEnd: windowEnd
    )
    async let appTask = runB5AppLoop(
      session: session, cardCount: cardCount, baseSimTime: baseSimTime,
      windowStart: windowStart, windowEnd: windowEnd
    )
    let renderResult = try await renderTask
    let appResult = await appTask
    consumeChecksum(renderResult.checksum ^ appResult.checksum)

    precondition(
      appResult.stallCount >= 10,
      "Expected >= 10 @AppActor 25ms stalls, got \(appResult.stallCount)"
    )
    precondition(
      renderResult.renderThreadID != appResult.appThreadID,
      "Expected distinct OS threads for @RenderActor and @AppActor"
    )

    let droppedFrames = renderResult.intervalsMs.reduce(0) { $0 + ($1 > 12.0 ? 1 : 0) }
    let fps =
      renderResult.elapsedSeconds > 0
      ? Double(renderResult.totalFrames) / renderResult.elapsedSeconds
      : 0.0
    return BenchReport.fromStats(
      bench: "b5",
      stats: LatencyStats.compute(from: renderResult.intervalsMs),
      fps: fps,
      droppedFrames: droppedFrames,
      totalFrames: renderResult.totalFrames,
      realizedNodes: cardCount,
      rssMiB: MemoryMetrics.physFootprintMiB(),
      notes: "app_stalls=\(appResult.stallCount),backend=metal"
    )
  }

  @AppActor
  private static func startMetalSession() async -> AppSession {
    let session = await AppSession.start(
      width: 1_280,
      height: 800,
      clearColor: clearColor,
      preferNativeWebGPU: true
    )
    await assertMetalGPU(session: session)
    return session
  }

  @AppActor
  private static func commitSpringCards(
    session: AppSession,
    count: Int,
    columns: Int,
    cardW: Float,
    cardH: Float,
    phase: Int,
    curve: MotionCurve,
    at timestamp: Double
  ) async -> UInt64 {
    await session.commit(
      root: buildSpringCardTree(
        count: count, columns: columns, cardW: cardW, cardH: cardH, phase: phase, curve: curve
      ),
      viewport: viewport,
      scale: scale,
      at: timestamp,
      animateInsertions: false
    )
  }

  @AppActor
  static func runB6(processStart: ContinuousClock.Instant) async throws -> BenchReport {
    let host = await SerenaAppHost.start(
      root: B6DashboardView(),
      width: 1_280,
      height: 800,
      scale: scale,
      theme: .dark,
      preferNativeWebGPU: true
    )
    let stats = try await host.commitAndRender(at: 0.0, readback: false)
    let elapsedMs = durationMs(processStart.duration(to: .now))

    await assertMetalGPU(session: host.session)
    let physMiB = MemoryMetrics.physFootprintMiB()
    let maxRssMiB = MemoryMetrics.maxRSSMiB()
    consumeChecksum(UInt64(stats.instanceCount))

    let fps = elapsedMs > 0 ? 1_000.0 / elapsedMs : 0.0
    return BenchReport(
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
      realizedNodes: host.session.liveLayoutNodeCount,
      rssMiB: physMiB,
      notes: "ru_maxrss_mib=\(formatFixed(maxRssMiB, decimals: 3)),backend=metal"
    )
  }

  @RenderActor
  private static func runB5RenderLoop(
    pipeline: RenderPipeline,
    baseSimTime: Double,
    windowStart: ContinuousClock.Instant,
    windowEnd: ContinuousClock.Instant
  ) async throws -> B5RenderResult {
    let renderTID = DedicatedThreadExecutor.currentThreadNumericID()
    let framePeriod = Duration.nanoseconds(8_333_333)
    var nextDeadline = windowStart
    var prevFrameEnd: ContinuousClock.Instant?
    var intervalsMs: [Double] = []
    intervalsMs.reserveCapacity(160)
    var totalFrames = 0
    var checksum: UInt64 = 0

    while ContinuousClock.now < windowEnd {
      if ContinuousClock.now < nextDeadline {
        try? await Task.sleep(until: nextDeadline, tolerance: .zero, clock: .continuous)
      }
      let renderNow = ContinuousClock.now
      if renderNow >= windowEnd {
        break
      }
      let tSec = baseSimTime + durationSeconds(windowStart.duration(to: renderNow))
      let frameStats = try pipeline.renderFrame(at: tSec, readback: false)
      let frameEnd = ContinuousClock.now
      totalFrames += 1
      if let prev = prevFrameEnd {
        intervalsMs.append(durationMs(prev.duration(to: frameEnd)))
      }
      prevFrameEnd = frameEnd
      checksum ^= UInt64(frameStats.instanceCount) ^ frameStats.frameIndex

      nextDeadline = nextDeadline.advanced(by: framePeriod)
      if nextDeadline < frameEnd {
        nextDeadline = frameEnd
      }
    }

    let elapsedSeconds = durationSeconds(windowStart.duration(to: ContinuousClock.now))
    return B5RenderResult(
      totalFrames: totalFrames,
      intervalsMs: intervalsMs,
      renderThreadID: renderTID,
      elapsedSeconds: elapsedSeconds,
      checksum: checksum
    )
  }

  @AppActor
  private static func runB5AppLoop(
    session: AppSession,
    cardCount: Int,
    baseSimTime: Double,
    windowStart: ContinuousClock.Instant,
    windowEnd: ContinuousClock.Instant
  ) async -> B5AppResult {
    let appTID = DedicatedThreadExecutor.currentThreadNumericID()
    var nextStallStart = windowStart.advanced(by: .milliseconds(25))
    var stallCount = 0
    var checksum: UInt64 = 0

    while ContinuousClock.now < windowEnd {
      if ContinuousClock.now < nextStallStart {
        try? await Task.sleep(
          until: nextStallStart,
          tolerance: .milliseconds(1),
          clock: .continuous
        )
      }
      if ContinuousClock.now >= windowEnd {
        break
      }
      checksum ^= burnCPU(milliseconds: 25, seed: UInt64(stallCount))
      stallCount += 1

      let tSec = baseSimTime + durationSeconds(windowStart.duration(to: ContinuousClock.now))
      let commitID = await session.commit(
        root: buildSpringCardTree(
          count: cardCount,
          columns: 25,
          cardW: 40,
          cardH: 48,
          phase: stallCount % 2,
          curve: .spring(.smooth)
        ),
        viewport: viewport,
        scale: scale,
        at: tSec,
        animateInsertions: false
      )
      checksum ^= commitID
      nextStallStart = nextStallStart.advanced(by: .milliseconds(50))
    }

    return B5AppResult(stallCount: stallCount, appThreadID: appTID, checksum: checksum)
  }

  private static func burnCPU(milliseconds: Int, seed: UInt64) -> UInt64 {
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(milliseconds))
    var hash: UInt64 = 14_695_981_039_346_656_037 ^ seed
    while ContinuousClock.now < deadline {
      for i in 0..<4_096 {
        hash ^= UInt64(i) &+ (hash &>> 13)
        hash &*= 1_099_511_628_211
      }
    }
    return hash
  }

  private static func buildSpringCardTree(
    count: Int,
    columns: Int,
    cardW: Float,
    cardH: Float,
    phase: Int,
    curve: MotionCurve
  ) -> NodeDescriptor {
    let rows = max(1, (count + columns - 1) / columns)
    let stepX = (viewport.x - 160.0) / Float(max(columns, 1))
    let stepY = (viewport.y - 120.0) / Float(max(rows, 1))
    let shiftX: Float = phase == 0 ? 0.0 : 96.0
    let shiftY: Float = phase == 0 ? 0.0 : 56.0
    let borderColor = Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14)

    var children: [NodeDescriptor] = []
    children.reserveCapacity(count)

    for idx in 0..<count {
      let col = idx % columns
      let row = idx / columns
      let x = 16.0 + Float(col) * stepX + shiftX
      let y = 16.0 + Float(row) * stepY + shiftY
      let r = 0.20 + 0.65 * Float(col) / Float(max(columns - 1, 1))
      let g = 0.28 + 0.55 * Float(row) / Float(max(rows - 1, 1))
      let b = 0.85 - 0.45 * Float((idx % 16)) / 15.0
      let fill = Color.srgb(red: r, green: g, blue: b)

      children.append(
        NodeDescriptor(
          id: NodeID(UInt64(idx + 10)),
          key: "card-\(idx)",
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: y, left: x),
            width: .points(cardW),
            height: .points(cardH)
          ),
          visual: NodeVisual(
            background: fill,
            borderColor: borderColor,
            borderWidth: 1.0,
            cornerRadii: SIMD4(repeating: 6.0)
          ),
          motion: curve
        )
      )
    }

    return NodeDescriptor(
      id: NodeID(1),
      key: "spring-root",
      style: CompactStyle(
        width: .points(viewport.x),
        height: .points(viewport.y)
      ),
      visual: NodeVisual(background: clearColor),
      children: children
    )
  }
}
