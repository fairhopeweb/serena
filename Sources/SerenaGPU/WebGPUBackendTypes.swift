public import SerenaRef

/// Execution mode selecting hardware WebGPU vs deterministic pure-Swift `SerenaRef` rendering.
@frozen
public enum GPUExecutionMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Use real `wgpu-native` hardware when available; fall back seamlessly to `SerenaRef`.
  case automatic = 0
  /// Require real `wgpu-native` hardware initialization; throw if unavailable.
  case hardwareOnly = 1
  /// Force pure-Swift `SerenaRefBackend` execution without loading GPU drivers.
  case referenceOnly = 2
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
public struct GPUBindGroupDescriptor: Sendable, Equatable {
  public let groupIndex: Int
  public let label: String
  public let bindingCount: Int

  public init(groupIndex: Int, label: String, bindingCount: Int) {
    self.groupIndex = groupIndex
    self.label = label
    self.bindingCount = bindingCount
  }
}

/// Single instanced draw call encoded inside a `GPUFramePlan`.
public struct GPUDrawCall: Sendable, Equatable {
  public let pipeline: PipelineChoice
  public let shaderVariant: ActiveUberVariant
  public let bindGroupIndex: Int
  public let instanceRange: Range<Int>
  public let scissorRect: PixelRect
  public let targetID: UInt64?

  public init(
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
public struct GPULayerPass: Sendable, Equatable {
  public let scopeIndex: Int
  public let targetID: UInt64
  public let rect: SIMD4<Float>
  public let instanceRange: Range<Int>
  public let blurSigma: Float
  public let isAdditive: Bool
  public let cacheKey: LayerCacheKey?

  public init(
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
  public let activeShaderVariant: ActiveUberVariant
  public let layerPlan: LayerFramePlan
  public let keptDraw: KeptDraw
  public let layerPasses: [GPULayerPass]
  public let drawCalls: [GPUDrawCall]
  public let bindGroups: [GPUBindGroupDescriptor]
  public let stagedCopies: [StagedCopy]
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
