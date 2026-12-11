import SerenaRef
import SerenaRender

/// Zero-allocation monotonic duration helper backed by Swift's `ContinuousClock`.
internal enum GPUClock {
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

/// Per-submission GPU stage timings and command counters captured with zero heap allocations.
@frozen
public struct GPUSubmitTimings: BitwiseCopyable, Sendable, Equatable {
  public var uploadMs: Double
  public var encodeMs: Double
  public var submitMs: Double
  public var readbackMs: Double
  public var totalGpuMs: Double
  public var commandBufferCount: Int
  public var drawCallCount: Int
  public var layerPassCount: Int
  public var instanceCount: Int
  public var wasSkipped: Bool

  public static let zero = Self(
    uploadMs: 0.0,
    encodeMs: 0.0,
    submitMs: 0.0,
    readbackMs: 0.0,
    totalGpuMs: 0.0,
    commandBufferCount: 0,
    drawCallCount: 0,
    layerPassCount: 0,
    instanceCount: 0,
    wasSkipped: false
  )

  @inlinable
  public init(
    uploadMs: Double = 0.0,
    encodeMs: Double = 0.0,
    submitMs: Double = 0.0,
    readbackMs: Double = 0.0,
    totalGpuMs: Double = 0.0,
    commandBufferCount: Int = 0,
    drawCallCount: Int = 0,
    layerPassCount: Int = 0,
    instanceCount: Int = 0,
    wasSkipped: Bool = false
  ) {
    self.uploadMs = Self.sanitizeDuration(uploadMs)
    self.encodeMs = Self.sanitizeDuration(encodeMs)
    self.submitMs = Self.sanitizeDuration(submitMs)
    self.readbackMs = Self.sanitizeDuration(readbackMs)
    self.totalGpuMs = Self.sanitizeDuration(totalGpuMs)
    self.commandBufferCount = max(commandBufferCount, 0)
    self.drawCallCount = max(drawCallCount, 0)
    self.layerPassCount = max(layerPassCount, 0)
    self.instanceCount = max(instanceCount, 0)
    self.wasSkipped = wasSkipped
  }

  @inlinable
  internal static func sanitizeDuration(_ value: Double) -> Double {
    value.isFinite ? max(value, 0.0) : 0.0
  }
}

extension SerenaGPUBackend {
  internal var retainedLayerTargetIDs: Set<UInt64> {
    var ids: Set<UInt64> = []
    for target in layerPlanner.active {
      if let t = target { ids.insert(t.id) }
    }
    for target in layerPlanner.retained {
      ids.insert(target.id)
    }
    return ids
  }

  internal mutating func executeSoftwareReference(
    width: Int,
    height: Int,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload] = [],
    plan: GPUFramePlan,
    planEncodeMs: Double
  ) -> GPUSubmitTimings {
    let submitStart = GPUClock.now()
    if referenceBackend.framebuffer.width != width
      || referenceBackend.framebuffer.height != height
    {
      referenceBackend.framebuffer = RGBA8Framebuffer(width: width, height: height)
    }
    referenceBackend.submit(
      globals: globals, instances: instances, effectPayloads: effectPayloads
    )
    currentFramebuffer = referenceBackend.framebuffer
    hasCurrentFramebuffer = true
    offscreenReadbackPending = false
    let submitMs = GPUClock.elapsedMs(since: submitStart)
    var renderedLayerCount = 0
    for scope in plan.layerPlan.scopes where scope.disposition.isRender {
      renderedLayerCount += 1
    }
    let drawCallCount = instances.isEmpty ? 0 : (1 + renderedLayerCount)
    return GPUSubmitTimings(
      uploadMs: 0.0,
      encodeMs: planEncodeMs,
      submitMs: submitMs,
      readbackMs: 0.0,
      totalGpuMs: planEncodeMs + submitMs,
      commandBufferCount: 0,
      drawCallCount: drawCallCount,
      layerPassCount: renderedLayerCount,
      instanceCount: instances.count,
      wasSkipped: false
    )
  }
}
