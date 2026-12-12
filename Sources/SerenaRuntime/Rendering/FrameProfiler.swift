package import SerenaRender

/// Zero-allocation monotonic duration helper backed by Swift's `ContinuousClock`.
internal enum FrameProfilerClock {
  @inlinable
  static func now() -> ContinuousClock.Instant {
    ContinuousClock.now
  }

  @inlinable
  static func elapsedMs(
    since start: ContinuousClock.Instant,
    to end: ContinuousClock.Instant = ContinuousClock.now
  ) -> Double {
    let duration = start.duration(to: end)
    let (seconds, attoseconds) = duration.components
    let ms = Double(seconds) * 1_000.0 + Double(attoseconds) / 1_000_000_000_000_000.0
    return ms.isFinite ? max(ms, 0.0) : 0.0
  }
}

/// Single frame's end-to-end stage timings and GPU submission counters.
@frozen
package struct FrameProfileSample: BitwiseCopyable, Sendable, Equatable {
  package var frameIndex: UInt64
  package var lowerMs: Double
  package var layoutMs: Double
  package var encodeMs: Double
  package var uploadMs: Double
  package var gpuSubmitMs: Double
  package var readbackMs: Double
  package var totalFrameMs: Double
  package var instanceCount: Int
  package var layerPassCount: Int
  package var commandBufferCount: Int
  package var drawCallCount: Int
  package var wasSkipped: Bool

  package static let zero = Self()

  @inlinable
  package init(
    frameIndex: UInt64 = 0,
    lowerMs: Double = 0.0,
    layoutMs: Double = 0.0,
    encodeMs: Double = 0.0,
    uploadMs: Double = 0.0,
    gpuSubmitMs: Double = 0.0,
    readbackMs: Double = 0.0,
    totalFrameMs: Double = 0.0,
    instanceCount: Int = 0,
    layerPassCount: Int = 0,
    commandBufferCount: Int = 0,
    drawCallCount: Int = 0,
    wasSkipped: Bool = false
  ) {
    self.frameIndex = frameIndex
    self.lowerMs = Self.sanitizeDuration(lowerMs)
    self.layoutMs = Self.sanitizeDuration(layoutMs)
    self.encodeMs = Self.sanitizeDuration(encodeMs)
    self.uploadMs = Self.sanitizeDuration(uploadMs)
    self.gpuSubmitMs = Self.sanitizeDuration(gpuSubmitMs)
    self.readbackMs = Self.sanitizeDuration(readbackMs)
    self.totalFrameMs = Self.sanitizeDuration(totalFrameMs)
    self.instanceCount = max(instanceCount, 0)
    self.layerPassCount = max(layerPassCount, 0)
    self.commandBufferCount = max(commandBufferCount, 0)
    self.drawCallCount = max(drawCallCount, 0)
    self.wasSkipped = wasSkipped
  }

  @inlinable
  internal static func sanitizeDuration(_ value: Double) -> Double {
    value.isFinite ? max(value, 0.0) : 0.0
  }

  @inlinable
  internal func sanitized() -> Self {
    Self(
      frameIndex: frameIndex,
      lowerMs: lowerMs,
      layoutMs: layoutMs,
      encodeMs: encodeMs,
      uploadMs: uploadMs,
      gpuSubmitMs: gpuSubmitMs,
      readbackMs: readbackMs,
      totalFrameMs: totalFrameMs,
      instanceCount: instanceCount,
      layerPassCount: layerPassCount,
      commandBufferCount: commandBufferCount,
      drawCallCount: drawCallCount,
      wasSkipped: wasSkipped
    )
  }
}

/// Aggregated percentile and throughput telemetry computed over a rolling `FrameProfilerRing`.
package struct FrameProfileSummary: Sendable, Equatable {
  package let sampleCount: Int
  package let totalFramesRecorded: UInt64
  package let p50TotalMs: Double
  package let p95TotalMs: Double
  package let p50LowerMs: Double
  package let p50LayoutMs: Double
  package let p50EncodeMs: Double
  package let p50UploadMs: Double
  package let p50GpuSubmitMs: Double
  package let p50ReadbackMs: Double
  package let avgInstances: Double
  package let avgLayerPasses: Double
  package let avgCommandBuffers: Double
  package let avgDrawCalls: Double
  package let skippedFrames: Int
  package let adapterName: String
  package let backendKind: String
  package let supportsTimestampQueries: Bool
  package let isUsingHardwareGPU: Bool

  package init(
    sampleCount: Int = 0,
    totalFramesRecorded: UInt64 = 0,
    p50TotalMs: Double = 0.0,
    p95TotalMs: Double = 0.0,
    p50LowerMs: Double = 0.0,
    p50LayoutMs: Double = 0.0,
    p50EncodeMs: Double = 0.0,
    p50UploadMs: Double = 0.0,
    p50GpuSubmitMs: Double = 0.0,
    p50ReadbackMs: Double = 0.0,
    avgInstances: Double = 0.0,
    avgLayerPasses: Double = 0.0,
    avgCommandBuffers: Double = 0.0,
    avgDrawCalls: Double = 0.0,
    skippedFrames: Int = 0,
    adapterName: String = "",
    backendKind: String = "",
    supportsTimestampQueries: Bool = false,
    isUsingHardwareGPU: Bool = false
  ) {
    self.sampleCount = sampleCount
    self.totalFramesRecorded = totalFramesRecorded
    self.p50TotalMs = p50TotalMs
    self.p95TotalMs = p95TotalMs
    self.p50LowerMs = p50LowerMs
    self.p50LayoutMs = p50LayoutMs
    self.p50EncodeMs = p50EncodeMs
    self.p50UploadMs = p50UploadMs
    self.p50GpuSubmitMs = p50GpuSubmitMs
    self.p50ReadbackMs = p50ReadbackMs
    self.avgInstances = avgInstances
    self.avgLayerPasses = avgLayerPasses
    self.avgCommandBuffers = avgCommandBuffers
    self.avgDrawCalls = avgDrawCalls
    self.skippedFrames = skippedFrames
    self.adapterName = adapterName
    self.backendKind = backendKind
    self.supportsTimestampQueries = supportsTimestampQueries
    self.isUsingHardwareGPU = isUsingHardwareGPU
  }
}

private struct ProfileStageColumns {
  var totals: [Double] = []
  var lowers: [Double] = []
  var layouts: [Double] = []
  var encodes: [Double] = []
  var uploads: [Double] = []
  var submits: [Double] = []
  var readbacks: [Double] = []
  var sumInstances = 0.0
  var sumLayerPasses = 0.0
  var sumCommandBuffers = 0.0
  var sumDrawCalls = 0.0
  var skippedFrames = 0

  init(capacity: Int) {
    totals.reserveCapacity(capacity)
    lowers.reserveCapacity(capacity)
    layouts.reserveCapacity(capacity)
    encodes.reserveCapacity(capacity)
    uploads.reserveCapacity(capacity)
    submits.reserveCapacity(capacity)
    readbacks.reserveCapacity(capacity)
  }

  mutating func append(_ sample: FrameProfileSample) {
    totals.append(sample.totalFrameMs)
    lowers.append(sample.lowerMs)
    layouts.append(sample.layoutMs)
    encodes.append(sample.encodeMs)
    uploads.append(sample.uploadMs)
    submits.append(sample.gpuSubmitMs)
    readbacks.append(sample.readbackMs)
    sumInstances += Double(sample.instanceCount)
    sumLayerPasses += Double(sample.layerPassCount)
    sumCommandBuffers += Double(sample.commandBufferCount)
    sumDrawCalls += Double(sample.drawCallCount)
    if sample.wasSkipped {
      skippedFrames += 1
    }
  }

  mutating func sortAll() {
    totals.sort()
    lowers.sort()
    layouts.sort()
    encodes.sort()
    uploads.sort()
    submits.sort()
    readbacks.sort()
  }
}

/// Fixed-capacity circular profiler ring backed by `UniqueArray<FrameProfileSample>`.
///
/// Pre-allocates its storage once on `init` and overwrites slots in place so `record(_:)` incurs
/// zero heap allocations, zero ARC traffic, and zero copy-on-write checks on steady frames.
package struct FrameProfilerRing: ~Copyable {
  package let capacity: Int
  package private(set) var totalFramesRecorded: UInt64
  private var storage: UniqueArray<FrameProfileSample>
  private var writeIndex: Int
  private var storedCount: Int

  package init(capacity: Int = 120) {
    let safeCapacity = max(capacity, 1)
    self.capacity = safeCapacity
    self.totalFramesRecorded = 0
    self.storage = UniqueArray<FrameProfileSample>(repeating: .zero, count: safeCapacity)
    self.writeIndex = 0
    self.storedCount = 0
  }

  package var count: Int { storedCount }
  package var isEmpty: Bool { storedCount == 0 }

  /// Most recently recorded sample, or `nil` when empty.
  package var last: FrameProfileSample? {
    guard storedCount > 0 else {
      return nil
    }
    let idx = writeIndex == 0 ? (capacity - 1) : (writeIndex - 1)
    return storage[idx]
  }

  /// Appends `sample` into the circular ring in place with zero heap allocations.
  package mutating func record(_ sample: FrameProfileSample) {
    storage[writeIndex] = sample.sanitized()
    writeIndex += 1
    if writeIndex >= capacity {
      writeIndex = 0
    }
    if storedCount < capacity {
      storedCount += 1
    }
    totalFramesRecorded &+= 1
  }

  /// Clears recorded sample cursors and counters while keeping the pre-allocated ring storage.
  package mutating func reset() {
    writeIndex = 0
    storedCount = 0
    totalFramesRecorded = 0
  }

  /// Returns up to `limit` most recent samples in chronological (oldest-to-newest) order.
  package func recent(limit: Int = 120) -> [FrameProfileSample] {
    let take = min(max(limit, 0), storedCount)
    guard take > 0 else {
      return []
    }
    var result: [FrameProfileSample] = []
    result.reserveCapacity(take)
    let oldest = storedCount < capacity ? 0 : writeIndex
    var idx = (oldest + (storedCount - take)) % capacity
    for _ in 0..<take {
      result.append(storage[idx])
      idx += 1
      if idx >= capacity {
        idx = 0
      }
    }
    return result
  }

  /// Computes rolling p50/p95 latencies and average throughput metrics over stored samples.
  package func summary(
    adapterName: String = "",
    backendKind: String = "",
    supportsTimestampQueries: Bool = false,
    isUsingHardwareGPU: Bool = false
  ) -> FrameProfileSummary {
    guard storedCount > 0 else {
      return FrameProfileSummary(
        totalFramesRecorded: totalFramesRecorded,
        adapterName: adapterName,
        backendKind: backendKind,
        supportsTimestampQueries: supportsTimestampQueries,
        isUsingHardwareGPU: isUsingHardwareGPU
      )
    }

    var columns = ProfileStageColumns(capacity: storedCount)
    let oldest = storedCount < capacity ? 0 : writeIndex
    var idx = oldest
    for _ in 0..<storedCount {
      columns.append(storage[idx])
      idx += 1
      if idx >= capacity {
        idx = 0
      }
    }
    columns.sortAll()

    let denom = Double(storedCount)
    return FrameProfileSummary(
      sampleCount: storedCount,
      totalFramesRecorded: totalFramesRecorded,
      p50TotalMs: Self.percentile(columns.totals, fraction: 0.50),
      p95TotalMs: Self.percentile(columns.totals, fraction: 0.95),
      p50LowerMs: Self.percentile(columns.lowers, fraction: 0.50),
      p50LayoutMs: Self.percentile(columns.layouts, fraction: 0.50),
      p50EncodeMs: Self.percentile(columns.encodes, fraction: 0.50),
      p50UploadMs: Self.percentile(columns.uploads, fraction: 0.50),
      p50GpuSubmitMs: Self.percentile(columns.submits, fraction: 0.50),
      p50ReadbackMs: Self.percentile(columns.readbacks, fraction: 0.50),
      avgInstances: columns.sumInstances / denom,
      avgLayerPasses: columns.sumLayerPasses / denom,
      avgCommandBuffers: columns.sumCommandBuffers / denom,
      avgDrawCalls: columns.sumDrawCalls / denom,
      skippedFrames: columns.skippedFrames,
      adapterName: adapterName,
      backendKind: backendKind,
      supportsTimestampQueries: supportsTimestampQueries,
      isUsingHardwareGPU: isUsingHardwareGPU
    )
  }

  /// Convenience overload populating adapter metadata directly from `WebGPUAdapterInfo`.
  package func summary(
    adapterInfo: WebGPUAdapterInfo,
    isUsingHardwareGPU: Bool
  ) -> FrameProfileSummary {
    summary(
      adapterName: adapterInfo.name,
      backendKind: Self.backendKindLabel(adapterInfo.backendKind),
      supportsTimestampQueries: adapterInfo.supportsTimestampQueries,
      isUsingHardwareGPU: isUsingHardwareGPU
    )
  }

  /// Linearly interpolated percentile over a pre-sorted ascending array of non-negative values.
  package static func percentile(_ sortedSamples: [Double], fraction: Double) -> Double {
    guard !sortedSamples.isEmpty else {
      return 0.0
    }
    guard sortedSamples.count > 1 else {
      return FrameProfileSample.sanitizeDuration(sortedSamples[0])
    }
    let clamped = fraction.isNaN ? 0.0 : min(max(fraction, 0.0), 1.0)
    let position = clamped * Double(sortedSamples.count - 1)
    let lowerIndex = min(max(Int(position.rounded(.down)), 0), sortedSamples.count - 1)
    let upperIndex = min(lowerIndex + 1, sortedSamples.count - 1)
    let weight = position - Double(lowerIndex)
    let lower = FrameProfileSample.sanitizeDuration(sortedSamples[lowerIndex])
    if lowerIndex == upperIndex || weight == 0.0 {
      return lower
    }
    let upper = FrameProfileSample.sanitizeDuration(sortedSamples[upperIndex])
    let interpolated = lower + (upper - lower) * weight
    return FrameProfileSample.sanitizeDuration(interpolated)
  }

  internal static func backendKindLabel(_ kind: WebGPUBackendKind) -> String {
    switch kind {
    case .dawn: return "dawn"
    case .wgpuNative: return "wgpu-native"
    case .softwareReference: return "software-reference"
    case .metalNative: return "metal-native"
    }
  }
}

extension RenderPipeline {
  /// Most recently recorded frame profile sample, or `nil` before any frame is rendered.
  package var lastFrameProfile: FrameProfileSample? {
    profilerRing.last
  }

  /// Aggregated rolling frame-stage telemetry and active GPU adapter capability summary.
  package func profileSummary() -> FrameProfileSummary {
    profilerRing.summary(
      adapterInfo: backend.adapterInfo,
      isUsingHardwareGPU: backend.isUsingHardwareGPU
    )
  }

  /// Up to `limit` most recent frame profile samples in chronological order.
  package func recentFrameProfiles(limit: Int = 120) -> [FrameProfileSample] {
    profilerRing.recent(limit: limit)
  }

  /// Resets the rolling frame profiler ring and clears any unconsumed commit timings.
  package func resetProfile() {
    profilerRing.reset()
    pendingLowerMs = 0.0
    pendingLayoutMs = 0.0
  }

  internal func recordFrameProfile(prepared: PreparedRenderFrame) {
    let renderTotalMs = FrameProfilerClock.elapsedMs(since: prepared.frameStart)
    let lowerMs = pendingLowerMs
    let layoutMs = pendingLayoutMs
    pendingLowerMs = 0.0
    pendingLayoutMs = 0.0

    let gpu = backend.lastSubmitTimings
    let sample = FrameProfileSample(
      frameIndex: renderedFrameCount,
      lowerMs: lowerMs,
      layoutMs: layoutMs,
      encodeMs: prepared.sceneEncodeMs + gpu.encodeMs,
      uploadMs: gpu.uploadMs,
      gpuSubmitMs: gpu.submitMs,
      readbackMs: gpu.readbackMs,
      totalFrameMs: lowerMs + layoutMs + renderTotalMs,
      instanceCount: encoder.instanceBuffer.count,
      layerPassCount: gpu.layerPassCount,
      commandBufferCount: gpu.commandBufferCount,
      drawCallCount: gpu.drawCallCount,
      wasSkipped: gpu.wasSkipped
    )
    profilerRing.record(sample)
  }
}

extension AppSession {
  /// Records view-lowering duration (in milliseconds) to be attached to the next `SceneCommit`.
  package func recordLowerDurationMs(_ durationMs: Double) {
    pendingLowerMs = FrameProfileSample.sanitizeDuration(durationMs)
  }

  /// Returns the rolling frame-stage telemetry summary from `@RenderActor`.
  package func profileSummary() async -> FrameProfileSummary {
    await pipeline.profileSummary()
  }

  /// Returns the most recently recorded frame profile sample from `@RenderActor`.
  package func lastFrameProfile() async -> FrameProfileSample? {
    await pipeline.lastFrameProfile
  }

  /// Returns up to `limit` most recent frame profile samples from `@RenderActor`.
  package func recentFrameProfiles(limit: Int = 120) async -> [FrameProfileSample] {
    await pipeline.recentFrameProfiles(limit: limit)
  }

  /// Resets recorded lower timing on `@AppActor` and clears the rolling profiler on `@RenderActor`.
  package func resetProfile() async {
    pendingLowerMs = 0.0
    await pipeline.resetProfile()
  }
}
