internal import Logging
internal import SerenaCore
package import SerenaRef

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

  internal static func parse(_ raw: String?) -> Self {
    guard let raw else { return .automatic }
    var slice = raw[...]
    while let first = slice.first, first.isWhitespace {
      slice.removeFirst()
    }
    while let last = slice.last, last.isWhitespace {
      slice.removeLast()
    }
    guard !slice.isEmpty else { return .automatic }
    return parseNormalized(slice.lowercased()) ?? .automatic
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

  internal static func envBackendPreference() -> Self {
    guard let raw = SerenaConfiguration.trimmedString(forKey: "serena.gpu.backend") else {
      return .automatic
    }
    if let parsed = parseNormalized(raw.lowercased()) {
      return parsed
    }
    Logger.current.warning(
      "Unrecognized SERENA_GPU_BACKEND value; falling back to automatic",
      metadata: ["serena.component": "gpu", "value": "\(raw)"]
    )
    return .automatic
  }
}

/// Errors thrown by `SerenaGPUBackend` when submitted frame parameters or GPU operations fail.
public enum SerenaGPUError: Error, Sendable, Equatable {
  case invalidViewport(width: Float, height: Float)
  case shaderABIMismatch([String])
  case hardwareUnavailable(String)
  case shaderCompilationFailed(shader: String, message: String)
  case deviceError(String)
  case surfaceError(String)
}

/// Bind group slot encoded in a `GPUFramePlan`.
package struct GPUBindGroupDescriptor: Sendable, Equatable {
  package let groupIndex: Int
  package let label: String
  package let bindingCount: Int

  package init(groupIndex: Int, label: String, bindingCount: Int) {
    self.groupIndex = groupIndex
    self.label = label
    self.bindingCount = bindingCount
  }
}

/// Single instanced draw call encoded inside a `GPUFramePlan`.
package struct GPUDrawCall: Sendable, Equatable {
  package let pipeline: PipelineChoice
  package let shaderVariant: ActiveUberVariant
  package let bindGroupIndex: Int
  package let instanceRange: Range<Int>
  package let scissorRect: PixelRect
  package let targetID: UInt64?

  package init(
    pipeline: PipelineChoice,
    shaderVariant: ActiveUberVariant,
    bindGroupIndex: Int,
    instanceRange: Range<Int>,
    scissorRect: PixelRect,
    targetID: UInt64?
  ) {
    self.pipeline = pipeline
    self.shaderVariant = shaderVariant
    self.bindGroupIndex = bindGroupIndex
    self.instanceRange = instanceRange
    self.scissorRect = scissorRect
    self.targetID = targetID
  }
}

/// Isolated `Rgba16Float` layer render pass recorded in a `GPUFramePlan`.
package struct GPULayerPass: Sendable, Equatable {
  package let scopeIndex: Int
  package let targetID: UInt64
  package let rect: SIMD4<Float>
  package let instanceRange: Range<Int>
  package let blurSigma: Float
  package let isAdditive: Bool
  package let cacheKey: LayerCacheKey?

  package init(
    scopeIndex: Int,
    targetID: UInt64,
    rect: SIMD4<Float>,
    instanceRange: Range<Int>,
    blurSigma: Float,
    isAdditive: Bool,
    cacheKey: LayerCacheKey?
  ) {
    self.scopeIndex = scopeIndex
    self.targetID = targetID
    self.rect = rect
    self.instanceRange = instanceRange
    self.blurSigma = blurSigma
    self.isAdditive = isAdditive
    self.cacheKey = cacheKey
  }
}

/// Complete typed execution plan produced on every `SerenaGPUBackend.submit` call.
public struct GPUFramePlan: Sendable, Equatable {
  public let frameIndex: UInt64
  public let backendKind: WebGPUBackendKind
  package let activeShaderVariant: ActiveUberVariant
  package let layerPlan: LayerFramePlan
  package let keptDraw: KeptDraw
  package let layerPasses: [GPULayerPass]
  package let drawCalls: [GPUDrawCall]
  package let bindGroups: [GPUBindGroupDescriptor]
  package let stagedCopies: [StagedCopy]
  public let stagedBytes: Int
  public let skippedRedraw: Bool

  public static let empty = Self(
    frameIndex: 0,
    backendKind: .softwareReference,
    activeShaderVariant: .classic,
    layerPlan: .empty,
    keptDraw: .whole(reason: .firstFrame),
    layerPasses: [],
    drawCalls: [],
    bindGroups: [],
    stagedCopies: [],
    stagedBytes: 0,
    skippedRedraw: false
  )
}
