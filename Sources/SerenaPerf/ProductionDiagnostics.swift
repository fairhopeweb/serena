public import SerenaCore
private import Synchronization

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Bounded O(1) log-linear frame-time histogram with zero heap allocations.
///
/// Covers `0...4 ms` in `0.25 ms` steps, `4...12 ms` in `0.5 ms` steps, `12...28 ms` in `1.0 ms`
/// steps, and `>= 28 ms` in exponential doubling buckets up to tens of seconds.
public struct RollingFrameHistogram: Sendable, Equatable {
  public static let bucketCount = 64

  private var buckets: InlineArray<64, UInt64>
  public private(set) var count: UInt64
  public private(set) var minMs: Double
  public private(set) var maxMs: Double
  public private(set) var sumMs: Double

  public init() {
    self.buckets = InlineArray(repeating: 0)
    self.count = 0
    self.minMs = 0.0
    self.maxMs = 0.0
    self.sumMs = 0.0
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.count == rhs.count, lhs.minMs == rhs.minMs, lhs.maxMs == rhs.maxMs,
      lhs.sumMs == rhs.sumMs
    else { return false }
    for i in 0..<Self.bucketCount where lhs.buckets[i] != rhs.buckets[i] { return false }
    return true
  }

  /// Records a single frame duration in milliseconds in O(1) time with zero heap allocations.
  public mutating func record(_ frameMs: Double) {
    let ms = (frameMs.isFinite && frameMs >= 0.0) ? frameMs : 0.0
    buckets[Self.bucketIndex(for: ms)] &+= 1
    if count == 0 {
      minMs = ms
      maxMs = ms
    } else {
      minMs = min(minMs, ms)
      maxMs = max(maxMs, ms)
    }
    count &+= 1
    sumMs += ms
  }

  /// Resets all counters and bucket tallies without allocating.
  public mutating func reset() {
    for i in 0..<Self.bucketCount { buckets[i] = 0 }
    count = 0
    minMs = 0.0
    maxMs = 0.0
    sumMs = 0.0
  }

  /// Returns the estimated percentile in `0.0...1.0` (e.g., `0.50`, `0.95`, `0.99`) in ms.
  public func percentile(_ quantile: Double) -> Double {
    guard count > 0 else { return 0.0 }
    let q = quantile.isFinite ? min(max(quantile, 0.0), 1.0) : 0.0
    if q <= 0.0 { return minMs }
    if q >= 1.0 { return maxMs }
    let rawTarget = (Double(count) * q).rounded(.up)
    let clampedTarget = min(rawTarget, Double(UInt64.max / 2))
    let target = max(UInt64(1), min(count, UInt64(clampedTarget)))
    var cumulative: UInt64 = 0
    for i in 0..<Self.bucketCount {
      let bucketTotal = buckets[i]
      if bucketTotal == 0 { continue }
      let prev = cumulative
      cumulative &+= bucketTotal
      if cumulative >= target {
        let bounds = Self.bucketBounds(for: i, overflowMax: maxMs)
        let frac = Double(target - prev) / Double(bucketTotal)
        let estimate = bounds.low + (bounds.high - bounds.low) * frac
        return min(max(estimate, minMs), maxMs)
      }
    }
    return maxMs
  }

  public var p50Ms: Double { percentile(0.50) }
  public var p95Ms: Double { percentile(0.95) }
  public var p99Ms: Double { percentile(0.99) }
  public var meanMs: Double { count > 0 ? (sumMs / Double(count)) : 0.0 }

  /// Returns the sample count stored in bucket `index` (`0..<64`).
  public func bucketCount(at index: Int) -> UInt64 {
    guard index >= 0 && index < Self.bucketCount else { return 0 }
    return buckets[index]
  }

  private static func bucketIndex(for ms: Double) -> Int {
    if ms < 4.0 { return min(max(Int(ms * 4.0), 0), 15) }
    if ms < 12.0 { return 16 + min(max(Int((ms - 4.0) * 2.0), 0), 15) }
    if ms < 28.0 { return 32 + min(max(Int(ms - 12.0), 0), 15) }
    var low = 28.0
    var width = 4.0
    for idx in 48..<63 {
      if ms < low + width { return idx }
      low += width
      width *= 2.0
    }
    return 63
  }

  private static func bucketBounds(for index: Int, overflowMax: Double) -> (
    low: Double, high: Double
  ) {
    if index < 16 {
      let low = Double(index) * 0.25
      return (low, low + 0.25)
    }
    if index < 32 {
      let low = 4.0 + Double(index - 16) * 0.5
      return (low, low + 0.5)
    }
    if index < 48 {
      let low = 12.0 + Double(index - 32)
      return (low, low + 1.0)
    }
    var low = 28.0
    var width = 4.0
    var i = 48
    while i < index && i < 63 {
      low += width
      width *= 2.0
      i += 1
    }
    return index >= 63 ? (low, max(overflowMax, low)) : (low, low + width)
  }
}

/// Classification for production diagnostic incidents captured at runtime.
public enum DiagnosticIncidentKind: String, Sendable, Equatable, Hashable, Codable {
  case slowFrame
  case largeAllocation
  case memorySpike
}

/// JSON-serializable runtime anomaly record captured by `ProductionDiagnosticsRecorder`.
public struct DiagnosticIncident: Sendable, Equatable, Codable {
  public let kind: DiagnosticIncidentKind
  public let timestampSeconds: Double
  public let frameMs: Double
  public let cpuMs: Double
  public let gpuMs: Double
  public let physFootprintBytes: UInt64
  public let unaccountedBytes: UInt64
  public let details: String

  public init(
    kind: DiagnosticIncidentKind,
    timestampSeconds: Double,
    frameMs: Double,
    cpuMs: Double,
    gpuMs: Double,
    physFootprintBytes: UInt64,
    unaccountedBytes: UInt64,
    details: String
  ) {
    self.kind = kind
    self.timestampSeconds = timestampSeconds.isFinite ? timestampSeconds : 0.0
    self.frameMs = (frameMs.isFinite && frameMs >= 0.0) ? frameMs : 0.0
    self.cpuMs = (cpuMs.isFinite && cpuMs >= 0.0) ? cpuMs : 0.0
    self.gpuMs = (gpuMs.isFinite && gpuMs >= 0.0) ? gpuMs : 0.0
    self.physFootprintBytes = physFootprintBytes
    self.unaccountedBytes = unaccountedBytes
    self.details = details
  }
}

/// Threshold and capacity tuning for `ProductionDiagnosticsRecorder`.
public struct ProductionDiagnosticsConfig: Sendable, Equatable {
  public static let maxIncidentRingCapacity = 32

  public var slowFrameThresholdMs: Double
  public var largeAllocThresholdBytes: UInt64
  public var idleThresholdMs: Double
  public var idleConsecutiveFrames: Int
  public var maxIncidents: Int

  public init(
    slowFrameThresholdMs: Double = 16.67,
    largeAllocThresholdBytes: UInt64 = 16 * 1_048_576,
    idleThresholdMs: Double = 4.0,
    idleConsecutiveFrames: Int = 3,
    maxIncidents: Int = 32
  ) {
    self.slowFrameThresholdMs =
      (slowFrameThresholdMs.isFinite && slowFrameThresholdMs > 0.0) ? slowFrameThresholdMs : 16.67
    self.largeAllocThresholdBytes = largeAllocThresholdBytes
    self.idleThresholdMs =
      (idleThresholdMs.isFinite && idleThresholdMs >= 0.0) ? idleThresholdMs : 4.0
    self.idleConsecutiveFrames = max(idleConsecutiveFrames, 1)
    self.maxIncidents = min(max(maxIncidents, 1), Self.maxIncidentRingCapacity)
  }
}

/// Thread-safe, zero-allocation steady-state production telemetry recorder.
///
/// Tracks rolling p50/p95/p99 frame percentiles, detects slow frames and memory spikes into a
/// bounded ring buffer (max 32 incidents), invokes `onIdle` hooks when frames settle, and exports
/// compact RFC 8259 JSON diagnostic reports.
public final class ProductionDiagnosticsRecorder: Sendable {
  public static let recentSampleCapacity = 60

  private struct State: Sendable {
    var histogram = RollingFrameHistogram()
    var recentFrameMs: InlineArray<60, Double> = InlineArray(repeating: 0.0)
    var recentWriteIndex = 0
    var recentCount = 0
    var lastCpuMs = 0.0
    var lastGpuMs = 0.0
    var hasFootprintBaseline = false
    var lastFootprintBytes: UInt64 = 0
    var incidentRing: [DiagnosticIncident?]
    var incidentWriteIndex = 0
    var incidentCount = 0
    var totalIncidents: UInt64 = 0
    var consecutiveIdleFrames = 0
    var idleHookArmed = true
    var idleHooks: [@Sendable () -> Void] = []

    init(maxIncidents: Int) {
      self.incidentRing = Array(repeating: nil, count: maxIncidents)
    }

    mutating func appendIncident(_ incident: DiagnosticIncident) {
      let capacity = incidentRing.count
      guard capacity > 0 else { return }
      incidentRing[incidentWriteIndex] = incident
      incidentWriteIndex = (incidentWriteIndex + 1) % capacity
      if incidentCount < capacity {
        incidentCount += 1
      }
      totalIncidents &+= 1
    }

    func orderedIncidents() -> [DiagnosticIncident] {
      guard incidentCount > 0 else { return [] }
      let capacity = incidentRing.count
      var result: [DiagnosticIncident] = []
      result.reserveCapacity(incidentCount)
      let start = incidentCount == capacity ? incidentWriteIndex : 0
      for offset in 0..<incidentCount {
        if let item = incidentRing[(start + offset) % capacity] {
          result.append(item)
        }
      }
      return result
    }

    func orderedRecentFrames() -> [Double] {
      guard recentCount > 0 else { return [] }
      var result: [Double] = []
      result.reserveCapacity(recentCount)
      let start =
        recentCount == ProductionDiagnosticsRecorder.recentSampleCapacity
        ? recentWriteIndex : 0
      for offset in 0..<recentCount {
        result.append(
          recentFrameMs[(start + offset) % ProductionDiagnosticsRecorder.recentSampleCapacity])
      }
      return result
    }
  }

  public let config: ProductionDiagnosticsConfig
  private let memoryRegistry: MemoryRegistry
  private let state: Mutex<State>

  public init(
    config: ProductionDiagnosticsConfig = ProductionDiagnosticsConfig(),
    memoryRegistry: MemoryRegistry = .shared
  ) {
    self.config = config
    self.memoryRegistry = memoryRegistry
    self.state = Mutex(State(maxIncidents: config.maxIncidents))
  }

  /// Registers a callback invoked once whenever consecutive frames settle at or below
  /// `config.idleThresholdMs`.
  public func registerIdleHook(_ hook: @escaping @Sendable () -> Void) {
    state.withLock { current in
      current.idleHooks.append(hook)
    }
  }

  /// Removes all registered `onIdle` callbacks.
  public func clearIdleHooks() {
    state.withLock { current in
      current.idleHooks.removeAll(keepingCapacity: false)
    }
  }

  /// Records one frame sample. Normal steady-state frames execute with zero heap allocations.
  public func recordFrame(
    frameMs: Double,
    cpuMs: Double = 0.0,
    gpuMs: Double = 0.0,
    timestampSeconds: Double = 0.0,
    physFootprintBytes: UInt64? = nil,
    allocationBytes: UInt64 = 0
  ) {
    let safeFrame = (frameMs.isFinite && frameMs >= 0.0) ? frameMs : 0.0
    let safeCpu = (cpuMs.isFinite && cpuMs >= 0.0) ? cpuMs : 0.0
    let safeGpu = (gpuMs.isFinite && gpuMs >= 0.0) ? gpuMs : 0.0
    let safeTime = timestampSeconds.isFinite ? timestampSeconds : 0.0
    let footprint = physFootprintBytes ?? ProcessMetrics.physFootprintBytes()

    var pendingIncidentKind: DiagnosticIncidentKind?
    var footprintDelta: UInt64 = 0
    var hooksToRun: [@Sendable () -> Void]?

    state.withLock { current in
      current.histogram.record(safeFrame)
      current.recentFrameMs[current.recentWriteIndex] = safeFrame
      current.recentWriteIndex = (current.recentWriteIndex + 1) % Self.recentSampleCapacity
      if current.recentCount < Self.recentSampleCapacity {
        current.recentCount += 1
      }
      current.lastCpuMs = safeCpu
      current.lastGpuMs = safeGpu

      if current.hasFootprintBaseline {
        if footprint > current.lastFootprintBytes {
          footprintDelta = footprint - current.lastFootprintBytes
        }
      } else {
        current.hasFootprintBaseline = true
      }
      current.lastFootprintBytes = footprint

      if safeFrame > config.slowFrameThresholdMs {
        pendingIncidentKind = .slowFrame
      } else if allocationBytes > config.largeAllocThresholdBytes {
        pendingIncidentKind = .largeAllocation
      } else if footprintDelta > config.largeAllocThresholdBytes {
        pendingIncidentKind = .memorySpike
      }

      if safeFrame <= config.idleThresholdMs {
        current.consecutiveIdleFrames += 1
        if current.idleHookArmed && current.consecutiveIdleFrames >= config.idleConsecutiveFrames {
          current.idleHookArmed = false
          if !current.idleHooks.isEmpty {
            hooksToRun = current.idleHooks
          }
        }
      } else {
        current.consecutiveIdleFrames = 0
        current.idleHookArmed = true
      }
    }

    if let kind = pendingIncidentKind {
      recordIncident(
        kind: kind,
        timestampSeconds: safeTime,
        frameMs: safeFrame,
        cpuMs: safeCpu,
        gpuMs: safeGpu,
        observedFootprint: footprint,
        footprintDelta: footprintDelta,
        allocationBytes: allocationBytes
      )
    }

    if let hooks = hooksToRun {
      for hook in hooks {
        hook()
      }
    }
  }

  /// Returns a value copy of the current `RollingFrameHistogram`.
  public func histogramSnapshot() -> RollingFrameHistogram {
    state.withLock { $0.histogram }
  }

  /// Returns up to 60 recent frame times in milliseconds ordered oldest-to-newest.
  public func recentFrameTimesMs() -> [Double] {
    state.withLock { $0.orderedRecentFrames() }
  }

  /// Returns all retained incidents ordered oldest-to-newest (bounded by `config.maxIncidents`).
  public func incidents() -> [DiagnosticIncident] {
    state.withLock { $0.orderedIncidents() }
  }

  /// Returns the total number of incidents detected since creation or last `reset()`.
  public func totalIncidentCount() -> UInt64 {
    state.withLock { $0.totalIncidents }
  }

  /// Resets histogram buckets, recent samples, footprint baseline, and captured incidents.
  public func reset() {
    state.withLock { current in
      current.histogram.reset()
      for i in 0..<Self.recentSampleCapacity {
        current.recentFrameMs[i] = 0.0
      }
      current.recentWriteIndex = 0
      current.recentCount = 0
      current.lastCpuMs = 0.0
      current.lastGpuMs = 0.0
      current.hasFootprintBaseline = false
      current.lastFootprintBytes = 0
      for i in 0..<current.incidentRing.count {
        current.incidentRing[i] = nil
      }
      current.incidentWriteIndex = 0
      current.incidentCount = 0
      current.totalIncidents = 0
      current.consecutiveIdleFrames = 0
      current.idleHookArmed = true
    }
  }

  /// Builds a live `PerfHUDSnapshot` combining histogram percentiles, recent samples, and
  /// `MemoryRegistry` gauges.
  public func hudSnapshot(
    targetHz: Double = 60.0,
    layoutCacheHitRate: Double = 0.0,
    glyphCacheHitRate: Double = 0.0,
    imageCacheHitRate: Double = 0.0
  ) -> PerfHUDSnapshot {
    let mem = memoryRegistry.snapshot()
    let captured = state.withLock { current in
      (
        histogram: current.histogram,
        recent: current.orderedRecentFrames(),
        cpuMs: current.lastCpuMs,
        gpuMs: current.lastGpuMs,
        incidents: current.incidentCount
      )
    }
    return PerfHUDSnapshot(
      histogram: captured.histogram,
      recentFrameMs: captured.recent,
      cpuMs: captured.cpuMs,
      gpuMs: captured.gpuMs,
      memory: mem,
      targetHz: targetHz,
      layoutCacheHitRate: layoutCacheHitRate,
      glyphCacheHitRate: glyphCacheHitRate,
      imageCacheHitRate: imageCacheHitRate,
      incidentCount: captured.incidents
    )
  }

  /// Exports a compact deterministic RFC 8259 JSON report of histogram percentiles, memory gauges,
  /// and captured diagnostic incidents.
  public func exportJSONReport() -> String {
    let mem = memoryRegistry.snapshot()
    let captured = state.withLock { current in
      (
        histogram: current.histogram,
        incidents: current.orderedIncidents(),
        totalIncidents: current.totalIncidents
      )
    }
    let payload = DiagnosticJSONReport(
      frameCount: captured.histogram.count,
      p50FrameMs: BenchmarkRunner.roundJSONNumber(captured.histogram.p50Ms, places: 3),
      p95FrameMs: BenchmarkRunner.roundJSONNumber(captured.histogram.p95Ms, places: 3),
      p99FrameMs: BenchmarkRunner.roundJSONNumber(captured.histogram.p99Ms, places: 3),
      maxFrameMs: BenchmarkRunner.roundJSONNumber(captured.histogram.maxMs, places: 3),
      physFootprintBytes: mem.physFootprintBytes,
      accountedBytes: mem.totalAccountedBytes,
      unaccountedBytes: mem.unaccountedBytes(),
      totalIncidents: captured.totalIncidents,
      incidents: captured.incidents
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(payload) else { return "{}" }
    return String(decoding: data, as: UTF8.self)
  }

  private func recordIncident(
    kind: DiagnosticIncidentKind,
    timestampSeconds: Double,
    frameMs: Double,
    cpuMs: Double,
    gpuMs: Double,
    observedFootprint: UInt64,
    footprintDelta: UInt64,
    allocationBytes: UInt64
  ) {
    let snap = memoryRegistry.snapshot()
    let effectiveFootprint = observedFootprint > 0 ? observedFootprint : snap.physFootprintBytes
    let accounted = snap.totalAccountedBytes
    let unaccounted = effectiveFootprint > accounted ? (effectiveFootprint - accounted) : 0
    let details: String
    switch kind {
    case .slowFrame:
      let msStr = BenchmarkRunner.formatDecimal(frameMs, places: 2)
      let limitStr = BenchmarkRunner.formatDecimal(config.slowFrameThresholdMs, places: 2)
      details = "Frame \(msStr)ms exceeded slow-frame threshold \(limitStr)ms"
    case .largeAllocation:
      details = "Frame allocated \(BenchmarkRunner.formatMiB(allocationBytes)) MiB"
    case .memorySpike:
      details = "Physical footprint jumped by \(BenchmarkRunner.formatMiB(footprintDelta)) MiB"
    }
    let incident = DiagnosticIncident(
      kind: kind,
      timestampSeconds: timestampSeconds,
      frameMs: frameMs,
      cpuMs: cpuMs,
      gpuMs: gpuMs,
      physFootprintBytes: effectiveFootprint,
      unaccountedBytes: unaccounted,
      details: details
    )
    state.withLock { current in
      current.appendIncident(incident)
    }
  }
}

private struct DiagnosticJSONReport: Encodable {
  let frameCount: UInt64
  let p50FrameMs: Double
  let p95FrameMs: Double
  let p99FrameMs: Double
  let maxFrameMs: Double
  let physFootprintBytes: UInt64
  let accountedBytes: UInt64
  let unaccountedBytes: UInt64
  let totalIncidents: UInt64
  let incidents: [DiagnosticIncident]
}
