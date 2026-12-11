public import SerenaCore
private import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Immutable render snapshot feeding `PerfHUDOverlay`.
public struct PerfHUDSnapshot: Sendable, Equatable {
  public let fps: Double
  public let targetHz: Double
  public let p50FrameMs: Double
  public let p95FrameMs: Double
  public let p99FrameMs: Double
  public let cpuMs: Double
  public let gpuMs: Double
  public let recentFrameMs: [Double]
  public let physFootprintMiB: Double
  public let accountedMiB: Double
  public let unaccountedMiB: Double
  public let gpuBuffersMiB: Double
  public let gpuTexturesMiB: Double
  public let glyphAtlasMiB: Double
  public let imageAtlasMiB: Double
  public let retainedTreesMiB: Double
  public let layoutCacheHitRate: Double
  public let glyphCacheHitRate: Double
  public let imageCacheHitRate: Double
  public let incidentCount: Int

  public static let empty = PerfHUDSnapshot()

  public init(
    fps: Double = 0.0,
    targetHz: Double = 60.0,
    p50FrameMs: Double = 0.0,
    p95FrameMs: Double = 0.0,
    p99FrameMs: Double = 0.0,
    cpuMs: Double = 0.0,
    gpuMs: Double = 0.0,
    recentFrameMs: [Double] = [],
    physFootprintMiB: Double = 0.0,
    accountedMiB: Double = 0.0,
    unaccountedMiB: Double = 0.0,
    gpuBuffersMiB: Double = 0.0,
    gpuTexturesMiB: Double = 0.0,
    glyphAtlasMiB: Double = 0.0,
    imageAtlasMiB: Double = 0.0,
    retainedTreesMiB: Double = 0.0,
    layoutCacheHitRate: Double = 0.0,
    glyphCacheHitRate: Double = 0.0,
    imageCacheHitRate: Double = 0.0,
    incidentCount: Int = 0
  ) {
    self.fps = Self.nonNegativeFinite(fps)
    self.targetHz = (targetHz.isFinite && targetHz > 0.0) ? targetHz : 60.0
    self.p50FrameMs = Self.nonNegativeFinite(p50FrameMs)
    self.p95FrameMs = Self.nonNegativeFinite(p95FrameMs)
    self.p99FrameMs = Self.nonNegativeFinite(p99FrameMs)
    self.cpuMs = Self.nonNegativeFinite(cpuMs)
    self.gpuMs = Self.nonNegativeFinite(gpuMs)
    self.recentFrameMs = Array(recentFrameMs.suffix(60)).map(Self.nonNegativeFinite)
    self.physFootprintMiB = Self.nonNegativeFinite(physFootprintMiB)
    self.accountedMiB = Self.nonNegativeFinite(accountedMiB)
    self.unaccountedMiB = Self.nonNegativeFinite(unaccountedMiB)
    self.gpuBuffersMiB = Self.nonNegativeFinite(gpuBuffersMiB)
    self.gpuTexturesMiB = Self.nonNegativeFinite(gpuTexturesMiB)
    self.glyphAtlasMiB = Self.nonNegativeFinite(glyphAtlasMiB)
    self.imageAtlasMiB = Self.nonNegativeFinite(imageAtlasMiB)
    self.retainedTreesMiB = Self.nonNegativeFinite(retainedTreesMiB)
    self.layoutCacheHitRate = Self.clampedUnit(layoutCacheHitRate)
    self.glyphCacheHitRate = Self.clampedUnit(glyphCacheHitRate)
    self.imageCacheHitRate = Self.clampedUnit(imageCacheHitRate)
    self.incidentCount = max(incidentCount, 0)
  }

  public init(
    histogram: RollingFrameHistogram,
    recentFrameMs: [Double],
    cpuMs: Double = 0.0,
    gpuMs: Double = 0.0,
    memory: MemorySnapshot,
    targetHz: Double = 60.0,
    layoutCacheHitRate: Double = 0.0,
    glyphCacheHitRate: Double = 0.0,
    imageCacheHitRate: Double = 0.0,
    incidentCount: Int = 0
  ) {
    let p50 = histogram.p50Ms
    let mean = histogram.meanMs
    let effectiveMs = mean > 0.0 ? mean : p50
    let computedFPS = effectiveMs > 0.0 ? min(1_000.0 / effectiveMs, 1_000.0) : 0.0
    let toMiB: (UInt64) -> Double = { Double($0) / 1_048_576.0 }
    self.init(
      fps: computedFPS,
      targetHz: targetHz,
      p50FrameMs: p50,
      p95FrameMs: histogram.p95Ms,
      p99FrameMs: histogram.p99Ms,
      cpuMs: cpuMs,
      gpuMs: gpuMs,
      recentFrameMs: recentFrameMs,
      physFootprintMiB: toMiB(memory.physFootprintBytes),
      accountedMiB: toMiB(memory.totalAccountedBytes),
      unaccountedMiB: toMiB(memory.unaccountedBytes()),
      gpuBuffersMiB: toMiB(memory.gpuBuffersBytes),
      gpuTexturesMiB: toMiB(memory.gpuTexturesBytes),
      glyphAtlasMiB: toMiB(memory.glyphAtlasBytes),
      imageAtlasMiB: toMiB(memory.imageAtlasBytes),
      retainedTreesMiB: toMiB(memory.retainedTreesBytes),
      layoutCacheHitRate: layoutCacheHitRate,
      glyphCacheHitRate: glyphCacheHitRate,
      imageCacheHitRate: imageCacheHitRate,
      incidentCount: incidentCount
    )
  }

  /// Target frame budget in milliseconds (`1000 / targetHz`).
  public var targetBudgetMs: Double {
    1_000.0 / max(targetHz, 1.0)
  }

  /// Combined GPU buffer and texture footprint in MiB.
  public var gpuTotalMiB: Double {
    gpuBuffersMiB + gpuTexturesMiB
  }

  /// Combined glyph and image atlas footprint in MiB.
  public var atlasTotalMiB: Double {
    glyphAtlasMiB + imageAtlasMiB
  }

  private static func nonNegativeFinite(_ value: Double) -> Double {
    (value.isFinite && value >= 0.0) ? value : 0.0
  }

  private static func clampedUnit(_ value: Double) -> Double {
    value.isFinite ? min(max(value, 0.0), 1.0) : 0.0
  }
}

/// Compact semi-transparent monospace developer performance HUD overlay.
///
/// Emits `EmptyView()` with zero lowered nodes when `enabled == false`.
public struct PerfHUDOverlay: View {
  public let snapshot: PerfHUDSnapshot
  public let enabled: Bool
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    snapshot: PerfHUDSnapshot,
    enabled: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.snapshot = snapshot
    self.enabled = enabled
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    if enabled {
      hudCard
    } else {
      EmptyView()
    }
  }

  @AppActor
  private var hudCard: some View {
    let monoSmall = TextStyle(
      fontFamily: "SerenaMono",
      fontSize: 10.5,
      weight: .regular,
      color: theme.palette.foreground
    )
    let monoMuted = TextStyle(
      fontFamily: "SerenaMono",
      fontSize: 10.0,
      weight: .regular,
      color: theme.palette.foregroundMuted
    )
    let badgeColor = fpsBadgeColor

    return VStack(alignment: .leading, spacing: theme.spacing.xs) {
      headerRow(badgeColor: badgeColor)
      timingRow(style: monoSmall, muted: monoMuted)
      sparklineView
      memorySection(style: monoSmall, muted: monoMuted)
      cacheAndIncidentRow(muted: monoMuted)
    }
    .padding(theme.spacing.sm)
    .frame(width: 272)
    .background(theme.palette.surfaceElevated.opacity(0.90))
    .border(theme.palette.borderStrong, width: 1)
    .cornerRadius(theme.radii.md)
    .accessibilityLabel("Performance HUD")
    .id("perf-hud.root")
  }

  @AppActor
  private func headerRow(badgeColor: Color) -> some View {
    let fpsText = "\(BenchmarkRunner.formatDecimal(snapshot.fps, places: 1)) FPS"
    let targetText = "/ \(Int(min(snapshot.targetHz, 10_000.0).rounded()))Hz"
    return HStack(alignment: .center, spacing: theme.spacing.xs) {
      Text("PERF HUD")
        .font(
          TextStyle(
            fontFamily: "SerenaMono", fontSize: 11, weight: .bold, color: theme.palette.foreground))
      Spacer()
      Text(targetText)
        .font(
          TextStyle(
            fontFamily: "SerenaMono", fontSize: 10, weight: .regular,
            color: theme.palette.foregroundMuted))
      Text(fpsText)
        .font(
          TextStyle(
            fontFamily: "SerenaMono", fontSize: 10.5, weight: .bold,
            color: theme.palette.foregroundOnAccent)
        )
        .padding(horizontal: 6, vertical: 2)
        .background(badgeColor)
        .cornerRadius(theme.radii.xs)
        .id("perf-hud.fps-badge")
    }
  }

  @AppActor
  private func timingRow(style: TextStyle, muted: TextStyle) -> some View {
    let p50 = BenchmarkRunner.formatDecimal(snapshot.p50FrameMs, places: 2)
    let p95 = BenchmarkRunner.formatDecimal(snapshot.p95FrameMs, places: 2)
    let p99 = BenchmarkRunner.formatDecimal(snapshot.p99FrameMs, places: 2)
    let cpu = BenchmarkRunner.formatDecimal(snapshot.cpuMs, places: 2)
    let gpu = BenchmarkRunner.formatDecimal(snapshot.gpuMs, places: 2)
    return VStack(alignment: .leading, spacing: 2) {
      Text("p50 \(p50)  p95 \(p95)  p99 \(p99) ms")
        .font(style)
        .id("perf-hud.percentiles")
      Text("CPU \(cpu) ms  |  GPU \(gpu) ms")
        .font(muted)
        .id("perf-hud.cpu-gpu")
    }
  }

  @AppActor
  private var sparklineView: some View {
    let samples = snapshot.recentFrameMs
    let budgetMs = snapshot.targetBudgetMs
    let okColor = theme.palette.success
    let warnColor = theme.palette.warning
    let badColor = theme.palette.danger
    let trackBg = theme.palette.surfaceSubtle
    let guideColor = theme.palette.borderStrong

    return Canvas { ctx, size in
      ctx.fillRect(.zero, size: size, color: trackBg, cornerRadius: 4)
      let maxScale = max(budgetMs * 2.0, samples.max() ?? budgetMs)
      let budgetRatio = Float(min(budgetMs / max(maxScale, 0.001), 1.0))
      let guideY = size.y * (1.0 - budgetRatio)
      ctx.strokeLine(
        from: SIMD2(2, guideY),
        to: SIMD2(size.x - 2, guideY),
        width: 1.0,
        color: guideColor
      )
      guard !samples.isEmpty else { return }
      let slotCount = max(samples.count, 1)
      let barW = max((size.x - 4) / Float(slotCount), 1.5)
      for (idx, ms) in samples.enumerated() {
        let ratio = Float(min(ms / max(maxScale, 0.001), 1.0))
        let barH = max(ratio * (size.y - 4), 1.0)
        let x = 2 + Float(idx) * barW
        let y = size.y - 2 - barH
        let color: Color =
          ms <= budgetMs ? okColor : (ms <= budgetMs * 1.5 ? warnColor : badColor)
        ctx.fillRect(
          SIMD2(x, y),
          size: SIMD2(max(barW - 1, 1), barH),
          color: color,
          cornerRadius: 1
        )
      }
    }
    .frame(width: 248, height: 42)
    .id("perf-hud.sparkline")
  }

  @AppActor
  private func memorySection(style: TextStyle, muted: TextStyle) -> some View {
    let phys = BenchmarkRunner.formatDecimal(snapshot.physFootprintMiB, places: 1)
    let gpu = BenchmarkRunner.formatDecimal(snapshot.gpuTotalMiB, places: 1)
    let atlas = BenchmarkRunner.formatDecimal(snapshot.atlasTotalMiB, places: 1)
    let tree = BenchmarkRunner.formatDecimal(snapshot.retainedTreesMiB, places: 1)
    let unacc = BenchmarkRunner.formatDecimal(snapshot.unaccountedMiB, places: 1)
    let leakColor =
      snapshot.unaccountedMiB > 32.0 ? theme.palette.danger : theme.palette.warning
    let unaccStyle = TextStyle(
      fontFamily: "SerenaMono",
      fontSize: 10.0,
      weight: snapshot.unaccountedMiB > 16.0 ? .semiBold : .regular,
      color: snapshot.unaccountedMiB > 16.0 ? leakColor : theme.palette.foregroundMuted
    )

    let acct = BenchmarkRunner.formatDecimal(snapshot.accountedMiB, places: 1)
    return VStack(alignment: .leading, spacing: 2) {
      Text("phys \(phys) MiB  |  acct \(acct) MiB")
        .font(style)
        .id("perf-hud.memory-summary")
      Text("GPU \(gpu)  Atlas \(atlas)  Tree \(tree) MiB")
        .font(muted)
        .id("perf-hud.memory-gauges")
      Text("unaccounted \(unacc) MiB")
        .font(unaccStyle)
        .id("perf-hud.unaccounted")
    }
  }

  @AppActor
  private func cacheAndIncidentRow(muted: TextStyle) -> some View {
    let lPct = Int((snapshot.layoutCacheHitRate * 100.0).rounded())
    let gPct = Int((snapshot.glyphCacheHitRate * 100.0).rounded())
    let iPct = Int((snapshot.imageCacheHitRate * 100.0).rounded())
    let incidentStyle = TextStyle(
      fontFamily: "SerenaMono",
      fontSize: 10.0,
      weight: snapshot.incidentCount > 0 ? .bold : .regular,
      color: snapshot.incidentCount > 0 ? theme.palette.danger : theme.palette.foregroundMuted
    )
    return HStack(alignment: .center, spacing: theme.spacing.xs) {
      Text("Hit L:\(lPct)% G:\(gPct)% I:\(iPct)%")
        .font(muted)
      Spacer()
      Text("Inc:\(snapshot.incidentCount)")
        .font(incidentStyle)
        .id("perf-hud.incidents")
    }
  }

  @AppActor
  private var fpsBadgeColor: Color {
    if snapshot.fps >= snapshot.targetHz * 0.90 {
      return theme.palette.success
    }
    if snapshot.fps >= snapshot.targetHz * 0.60 {
      return theme.palette.warning
    }
    return theme.palette.danger
  }
}
