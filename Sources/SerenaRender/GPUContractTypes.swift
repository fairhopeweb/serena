internal import SerenaCore

/// Swapchain presentation pacing mode.
@frozen
public enum SurfacePresentMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case fifo = 0
  case fifoRelaxed = 1
  case immediate = 2
  case mailbox = 3

  /// Whether this presentation mode synchronizes drawable swaps with display v-sync.
  @inlinable
  public var displaySyncEnabled: Bool {
    self == .fifo || self == .fifoRelaxed
  }
}

/// Portable swapchain alpha compositing mode negotiated with the OS compositor.
@frozen
public enum SurfaceCompositeAlphaMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case auto = 0
  case opaque = 1
  case preMultiplied = 2
  case postMultiplied = 3
  case inherit = 4
}

/// Complete swapchain configuration applied when creating or reconfiguring a `GPUSurfaceTarget`.
@frozen
public struct SurfaceConfiguration: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var width: Int
  public var height: Int
  public var presentMode: SurfacePresentMode
  public var transparent: Bool

  @inlinable
  public init(
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false
  ) {
    self.width = width
    self.height = height
    self.presentMode = presentMode
    self.transparent = transparent
  }
}

/// Result of attempting to render and present one frame onto a live `GPUSurfaceTarget`.
@frozen
public enum SurfaceFrameStatus: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case presented = 0
  case suboptimalPresented = 1
  case skippedOccluded = 2
  case needsReconfigure = 3
}

/// Active execution backend powering GPU submission.
@frozen
public enum WebGPUBackendKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Google Dawn (`libwebgpu_dawn`) dynamically loaded via `webgpu.h` C ABI.
  case dawn = 0
  /// `wgpu-native` (statically bundled or dynamically loaded) via `webgpu.h` C ABI.
  case wgpuNative = 1
  /// Deterministic pure-Swift `SerenaRefBackend` software fallback on GPU-less hosts.
  case softwareReference = 2
  /// Native Apple Metal backend (zero wgpu-native / Naga overhead).
  case metalNative = 3
}

/// Execution mode selecting hardware GPU vs deterministic pure-Swift `SerenaRef` rendering.
@frozen
public enum GPUExecutionMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Use native Apple Metal or `wgpu-native` hardware when available; fall back to `SerenaRef`.
  case automatic = 0
  /// Require real hardware GPU initialization; throw if unavailable.
  case hardwareOnly = 1
  /// Force pure-Swift `SerenaRefBackend` execution without loading GPU drivers.
  case referenceOnly = 2
}

/// GPU backend selection preference controlled by `SERENA_GPU_BACKEND` or caller override.
@frozen
public enum GPUBackendPreference: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Prefer native Apple Metal on supported Apple hosts, then WebGPU, then `SerenaRef`.
  case automatic = 0
  /// Restrict hardware initialization to native Apple Metal (`SerenaMetal`).
  case metal = 1
  /// Restrict hardware initialization to `wgpu-native` / Dawn WebGPU.
  case wgpu = 2
  /// Disable hardware GPU initialization and use `SerenaRef`.
  case reference = 3

  package static func parse(_ raw: String?) -> Self {
    guard let raw else { return .automatic }
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return .automatic }
    return parseNormalized(trimmed.lowercasedASCII()) ?? .automatic
  }

  private static func parseNormalized(_ lowercased: String) -> Self? {
    switch lowercased {
    case "auto", "automatic":
      return .automatic
    case "metal":
      return .metal
    case "wgpu", "webgpu":
      return .wgpu
    case "ref", "reference", "software":
      return .reference
    default:
      return nil
    }
  }

  package static func envBackendPreference() -> Self {
    guard let raw = SerenaConfiguration.trimmedString(forKey: "serena.gpu.backend") else {
      return .automatic
    }
    if let parsed = parseNormalized(raw.lowercasedASCII()) {
      return parsed
    }
    SerenaLogging.logWarning(
      component: "gpu",
      "Unrecognized SERENA_GPU_BACKEND value; falling back to automatic",
      metadata: ["value": raw]
    )
    return .automatic
  }
}

/// Capabilities and identity reported for the active GPU or software fallback adapter.
public struct WebGPUAdapterInfo: Sendable, Equatable {
  public let backendKind: WebGPUBackendKind
  public let name: String
  public let libraryPath: String?
  public let supportsDualSourceBlending: Bool
  public let supportsUnifiedMemoryDirectWrite: Bool
  public let maxTextureDimension2D: Int
  public let supportsTimestampQueries: Bool

  public init(
    backendKind: WebGPUBackendKind,
    name: String,
    libraryPath: String? = nil,
    supportsDualSourceBlending: Bool = true,
    supportsUnifiedMemoryDirectWrite: Bool = false,
    maxTextureDimension2D: Int = 8_192,
    supportsTimestampQueries: Bool = false
  ) {
    self.backendKind = backendKind
    self.name = name
    self.libraryPath = libraryPath
    self.supportsDualSourceBlending = supportsDualSourceBlending
    self.supportsUnifiedMemoryDirectWrite = supportsUnifiedMemoryDirectWrite
    self.maxTextureDimension2D = maxTextureDimension2D
    self.supportsTimestampQueries = supportsTimestampQueries
  }

  public static let softwareReference = Self(
    backendKind: .softwareReference,
    name: "SerenaRef Deterministic Software Adapter",
    libraryPath: nil,
    supportsDualSourceBlending: true,
    supportsUnifiedMemoryDirectWrite: true,
    maxTextureDimension2D: 8_192,
    supportsTimestampQueries: false
  )
}

/// Errors thrown when submitted frame parameters or GPU operations fail.
public enum SerenaGPUError: Error, Sendable, Equatable {
  case invalidViewport(width: Float, height: Float)
  case shaderABIMismatch([String])
  case hardwareUnavailable(String)
  case shaderCompilationFailed(shader: String, message: String)
  case deviceError(String)
  case surfaceError(String)
}

/// Active uber-shader variant currently bound for the main frame pass.
package enum ActiveUberVariant: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case classic = 0
  case windfoil = 1
  case lcdDualSource = 2
}

/// Zero-allocation monotonic duration helper backed by Swift's `ContinuousClock`.
package enum GPUClock {
  @inlinable
  package static func now() -> ContinuousClock.Instant {
    ContinuousClock.now
  }

  @inlinable
  package static func elapsedMs(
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
  package static func sanitizeDuration(_ value: Double) -> Double {
    value.isFinite ? max(value, 0.0) : 0.0
  }
}

/// Complete typed execution plan produced on every GPU frame submission.
public struct GPUFramePlan: Sendable, Equatable {
  public let frameIndex: UInt64
  public let backendKind: WebGPUBackendKind
  package let activeShaderVariant: ActiveUberVariant
  package let layerPlan: LayerFramePlan
  package let keptDraw: KeptDraw
  public let stagedBytes: Int
  public let skippedRedraw: Bool

  package init(
    frameIndex: UInt64,
    backendKind: WebGPUBackendKind,
    activeShaderVariant: ActiveUberVariant,
    layerPlan: LayerFramePlan,
    keptDraw: KeptDraw,
    stagedBytes: Int,
    skippedRedraw: Bool
  ) {
    self.frameIndex = frameIndex
    self.backendKind = backendKind
    self.activeShaderVariant = activeShaderVariant
    self.layerPlan = layerPlan
    self.keptDraw = keptDraw
    self.stagedBytes = stagedBytes
    self.skippedRedraw = skippedRedraw
  }

  public static let empty = Self(
    frameIndex: 0,
    backendKind: .softwareReference,
    activeShaderVariant: .classic,
    layerPlan: .empty,
    keptDraw: .whole(reason: .firstFrame),
    stagedBytes: 0,
    skippedRedraw: false
  )
}
