public import SerenaCore
public import SerenaRef
public import SerenaRender

/// Errors thrown by `SerenaGPUBackend` when submitted frame parameters are invalid.
public enum SerenaGPUError: Error, Sendable, Equatable {
  case invalidViewport(width: Float, height: Float)
  case shaderABIMismatch([String])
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

/// WebGPU-backed `RenderBackend` orchestrating `LayerPlanner`, `DamagePlanner`, `StagingPool`,
/// and `ShaderVariantMachine`, with seamless deterministic fallback to `SerenaRefBackend` on
/// GPU-less hosts.
public struct SerenaGPUBackend: RenderBackend, ~Copyable {
  public typealias BackendError = SerenaGPUError

  public static let globalsBufferID: UInt64 = 1
  public static let instanceBufferID: UInt64 = 2
  public static let springNodesBufferID: UInt64 = 3

  public let adapterInfo: WebGPUAdapterInfo
  private var loadedLibrary: WebGPULoadedLibrary?
  private var referenceBackend: SerenaRefBackend
  private var layerPlanner: LayerPlanner
  private var damagePlanner: DamagePlanner
  private var stagingPool: StagingPool
  internal var variantState: ShaderVariantMachine.State
  private var variantSequence: AttemptSequence
  private var frameCounter: UInt64
  internal var pinnedPipelinesEnabled: Bool
  internal var hasActiveSprings: Bool
  private var lastSplitTime: SIMD2<Float>

  public private(set) var lastFramePlan: GPUFramePlan

  public init(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    preferNativeWebGPU: Bool = true,
    searchPaths: [String] = [],
    pinnedPipelinesEnabled: Bool = true
  ) {
    if preferNativeWebGPU, let loaded = WebGPUDynamicLoader.open(searchPaths: searchPaths) {
      self.adapterInfo = loaded.adapterInfo
      self.loadedLibrary = consume loaded
    } else {
      self.adapterInfo = .softwareReference
      self.loadedLibrary = nil
    }
    self.referenceBackend = SerenaRefBackend(width: width, height: height, clearColor: clearColor)
    self.layerPlanner = LayerPlanner(maxTargetDimension: adapterInfo.maxTextureDimension2D)
    self.damagePlanner = DamagePlanner()
    self.stagingPool = StagingPool()
    self.variantState = .classic
    self.variantSequence = AttemptSequence()
    self.frameCounter = 0
    self.pinnedPipelinesEnabled = pinnedPipelinesEnabled
    self.hasActiveSprings = false
    self.lastSplitTime = .zero
    self.lastFramePlan = .empty
  }

  /// Current rendered RGBA8 framebuffer (pixel-exact with `SerenaRefBackend` on software hosts).
  public var framebuffer: RGBA8Framebuffer {
    referenceBackend.framebuffer
  }

  public var clearColor: SIMD4<Float> {
    get { referenceBackend.clearColor }
    set { referenceBackend.clearColor = newValue }
  }

  public var shaderVariantState: ShaderVariantMachine.State {
    variantState
  }

  public var stagingStats: StagingStats {
    stagingPool.stats
  }

  public var outlineStore: WindfoilOutlineStore? {
    get { referenceBackend.outlineStore }
    set {
      referenceBackend.outlineStore = newValue
      damagePlanner.invalidate()
    }
  }

  public var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)? {
    get { referenceBackend.outlineEvaluator }
    set {
      referenceBackend.outlineEvaluator = newValue
      damagePlanner.invalidate()
    }
  }

  @discardableResult
  public mutating func registerImage(_ image: RGBA8Framebuffer) -> Int {
    damagePlanner.invalidate()
    return referenceBackend.registerImage(image)
  }

  @discardableResult
  public mutating func registerGlyphPage(_ page: GlyphPage) -> Int {
    damagePlanner.invalidate()
    return referenceBackend.registerGlyphPage(page)
  }

  /// Configures whether GPU spring storage buffers (`@group(1)`) are bound for submitted frames.
  public mutating func setSpringsActive(_ active: Bool) {
    hasActiveSprings = active
  }

  /// Invalidates retained partial-damage state so the next frame redraws whole.
  public mutating func invalidateDamage() {
    damagePlanner.invalidate()
  }

  /// Submits one frame: steps `ShaderVariantMachine`, plans layers & damage, stages uploads,
  /// encodes `GPUFramePlan`, and executes pixel rendering.
  public mutating func submit(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) {
    guard globals.viewport.x.isFinite && globals.viewport.y.isFinite,
      globals.viewport.x >= 0.0 && globals.viewport.y >= 0.0
    else {
      throw .invalidViewport(width: globals.viewport.x, height: globals.viewport.y)
    }

    frameCounter &+= 1
    let maxDim = adapterInfo.maxTextureDimension2D
    let vpWidth = clampedInt(globals.viewport.x.rounded(.down), min: 0, max: maxDim)
    let vpHeight = clampedInt(globals.viewport.y.rounded(.down), min: 0, max: maxDim)
    if referenceBackend.framebuffer.width != vpWidth
      || referenceBackend.framebuffer.height != vpHeight
    {
      referenceBackend.framebuffer = RGBA8Framebuffer(width: vpWidth, height: vpHeight)
    }

    let splitTimeChanged = frameCounter > 1 && globals.splitTime != lastSplitTime
    lastSplitTime = globals.splitTime
    if frameCounter > 1 && (hasActiveSprings || splitTimeChanged) {
      damagePlanner.invalidate()
    }

    stepShaderVariantIfNeeded(instances: instances)

    let layerPlan = layerPlanner.plan(instances: instances, viewport: globals.viewport)
    let keptDraw = damagePlanner.plan(
      viewport: globals.viewport,
      clearColor: referenceBackend.clearColor,
      globalsFlags: globals.flags,
      instances: instances
    )
    let zeroArea = vpWidth == 0 || vpHeight == 0
    let skipped =
      !zeroArea && keptDraw.isNoOpSkip && frameCounter > 1 && !hasActiveSprings && !splitTimeChanged

    let (stagedCopies, stagedBytes) = stageFrameData(
      globals: globals, instances: instances, skipInstances: skipped || zeroArea
    )
    let bindGroups = buildBindGroups(layerPlan: layerPlan)
    let layerPasses = (zeroArea || skipped) ? [] : buildLayerPasses(layerPlan: layerPlan)
    let drawCalls =
      (zeroArea || skipped)
      ? []
      : buildDrawCalls(
        instances: instances,
        viewportWidth: vpWidth,
        viewportHeight: vpHeight,
        viewport: globals.viewport,
        layerPlan: layerPlan,
        keptDraw: keptDraw,
        layerPasses: layerPasses
      )

    lastFramePlan = GPUFramePlan(
      frameIndex: frameCounter,
      backendKind: adapterInfo.backendKind,
      activeShaderVariant: variantState.activeVariant,
      layerPlan: layerPlan,
      keptDraw: keptDraw,
      layerPasses: layerPasses,
      drawCalls: drawCalls,
      bindGroups: bindGroups,
      stagedCopies: stagedCopies,
      stagedBytes: stagedBytes,
      skippedRedraw: skipped
    )

    if !skipped && !zeroArea {
      referenceBackend.submit(globals: globals, instances: instances)
    }
    stagingPool.retire(completedFence: frameCounter)
  }

  /// Compares this backend's current `framebuffer` against a `SerenaRefBackend` oracle.
  public func verifyParity(
    against reference: inout SerenaRefBackend,
    channelTolerance: UInt8 = 0
  ) -> PixelDiff {
    PixelDiff.compare(framebuffer, reference.framebuffer, channelTolerance: channelTolerance)
  }

  /// Submits the exact same frame to both `self` and `reference`, returning their `PixelDiff`.
  public mutating func submitAndVerifyParity(
    against reference: inout SerenaRefBackend,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    channelTolerance: UInt8 = 0
  ) throws(SerenaGPUError) -> PixelDiff {
    try submit(globals: globals, instances: instances)
    reference.submit(globals: globals, instances: instances)
    return PixelDiff.compare(framebuffer, reference.framebuffer, channelTolerance: channelTolerance)
  }
}

extension SerenaGPUBackend {
  private mutating func stepShaderVariantIfNeeded(instances: Span<GPUInstance>) {
    var wantsOutlines = false
    var wantsLCD = false
    for idx in 0..<instances.count {
      let inst = instances[idx]
      guard PinnedSpanPlanner.decodeKind(inst) == .glyph else { continue }
      if inst.radii.w > 0.0 {
        wantsOutlines = true
        if inst.border.w >= 1.5 && inst.border.w < 2.5 {
          wantsLCD = true
        }
      } else if inst.radii.x > 0.5 {
        wantsOutlines = true
        wantsLCD = true
      }
    }
    if wantsLCD {
      driveVariantMachine(event: .lcdRequested)
    } else if wantsOutlines {
      driveVariantMachine(event: .outlinesRequested)
    }
  }

  private mutating func driveVariantMachine(event: ShaderVariantMachine.Event) {
    var queue: [ShaderVariantMachine.Event] = [event]
    while !queue.isEmpty {
      let nextEvent = queue.removeFirst()
      let effects = ShaderVariantMachine.step(
        state: &variantState, sequence: &variantSequence, event: nextEvent
      )
      effects.forEachEffect { effect in
        switch effect {
        case .compileWindfoil(let attempt):
          let wgsl = ShaderComposer.windfoilWGSL()
          if !wgsl.isEmpty {
            queue.append(.windfoilBuilt(attempt: attempt, source: .compiledWGSL))
          } else {
            queue.append(.windfoilFailed(attempt: attempt, reason: "empty windfoil WGSL"))
          }
        case .compileLCD(let attempt):
          if adapterInfo.supportsDualSourceBlending {
            queue.append(.lcdBuilt(attempt: attempt))
          } else {
            queue.append(.lcdFailed(attempt: attempt, reason: "dual-source blending unsupported"))
          }
        case .adoptWindfoil, .adoptLCD, .fallbackToClassic,
          .fallbackToGrayscaleWindfoil, .resetPipelines:
          break
        }
      }
    }
  }

  private mutating func stageFrameData(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    skipInstances: Bool
  ) -> ([StagedCopy], Int) {
    _ = stagingPool.writeUniform(bufferID: Self.globalsBufferID, offset: 0, value: globals)
    if !skipInstances && !instances.isEmpty {
      _ = stagingPool.writeInstances(
        bufferID: Self.instanceBufferID, offset: 0, instances: instances)
    }
    let copies = stagingPool.flush(fence: frameCounter)
    let totalBytes = copies.reduce(0) { $0 + $1.byteCount }
    return (copies, totalBytes)
  }
}
