public import SerenaCore
public import SerenaRef
public import SerenaRender

/// WebGPU-backed `RenderBackend` orchestrating real `wgpu-native` hardware rendering alongside
/// `LayerPlanner`, `DamagePlanner`, `StagingPool`, and `ShaderVariantMachine`, with seamless
/// deterministic fallback to `SerenaRefBackend` on GPU-less hosts.
public struct SerenaGPUBackend: RenderBackend, ~Copyable {
  public typealias BackendError = SerenaGPUError

  public static let globalsBufferID: UInt64 = 1
  public static let instanceBufferID: UInt64 = 2
  public static let springNodesBufferID: UInt64 = 3

  public let executionMode: GPUExecutionMode
  public let adapterInfo: WebGPUAdapterInfo
  internal let hardwareRenderer: WebGPURenderer?
  internal var referenceBackend: SerenaRefBackend
  private var currentFramebuffer: RGBA8Framebuffer
  private var layerPlanner: LayerPlanner
  internal var damagePlanner: DamagePlanner
  private var stagingPool: StagingPool
  internal var variantState: ShaderVariantMachine.State
  private var variantSequence: AttemptSequence
  private var frameCounter: UInt64
  internal var pinnedPipelinesEnabled: Bool
  internal var hasActiveSprings: Bool
  private var hasPackedOutlineTexels: Bool
  private var lastSplitTime: SIMD2<Float>

  public private(set) var lastFramePlan: GPUFramePlan

  /// Backwards-compatible initializer: `preferNativeWebGPU: true` uses `.automatic`; `false` uses
  /// `.referenceOnly`.
  public init(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    preferNativeWebGPU: Bool = true,
    searchPaths: [String] = [],
    pinnedPipelinesEnabled: Bool = true
  ) {
    let mode: GPUExecutionMode = preferNativeWebGPU ? .automatic : .referenceOnly
    let renderer = mode == .automatic ? Self.tryInitializeRenderer(searchPaths: searchPaths) : nil
    self.init(
      width: width,
      height: height,
      clearColor: clearColor,
      executionMode: mode,
      renderer: renderer,
      pinnedPipelinesEnabled: pinnedPipelinesEnabled
    )
  }

  /// Explicit execution-mode initializer; throws `.hardwareUnavailable` when `.hardwareOnly`
  /// cannot initialize a real WebGPU device.
  public init(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    executionMode: GPUExecutionMode,
    searchPaths: [String] = [],
    pinnedPipelinesEnabled: Bool = true
  ) throws(SerenaGPUError) {
    let renderer: WebGPURenderer?
    switch executionMode {
    case .referenceOnly:
      renderer = nil
    case .automatic:
      renderer = Self.tryInitializeRenderer(searchPaths: searchPaths)
    case .hardwareOnly:
      guard let loaded = WebGPUDynamicLoader.open(searchPaths: searchPaths) else {
        throw .hardwareUnavailable("No compatible libwgpu_native shared library found")
      }
      let ctx = try WebGPUContext(library: loaded)
      renderer = try WebGPURenderer(context: ctx)
    }
    self.init(
      width: width,
      height: height,
      clearColor: clearColor,
      executionMode: executionMode,
      renderer: renderer,
      pinnedPipelinesEnabled: pinnedPipelinesEnabled
    )
  }

  private init(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    executionMode: GPUExecutionMode,
    renderer: WebGPURenderer?,
    pinnedPipelinesEnabled: Bool
  ) {
    self.executionMode = executionMode
    self.hardwareRenderer = renderer
    self.adapterInfo = renderer?.context.adapterInfo ?? .softwareReference
    self.referenceBackend = SerenaRefBackend(width: width, height: height, clearColor: clearColor)
    self.currentFramebuffer = RGBA8Framebuffer(width: width, height: height)
    self.layerPlanner = LayerPlanner(maxTargetDimension: adapterInfo.maxTextureDimension2D)
    self.damagePlanner = DamagePlanner()
    self.stagingPool = StagingPool()
    self.variantState = .classic
    self.variantSequence = AttemptSequence()
    self.frameCounter = 0
    self.pinnedPipelinesEnabled = pinnedPipelinesEnabled
    self.hasActiveSprings = false
    self.hasPackedOutlineTexels = false
    self.lastSplitTime = .zero
    self.lastFramePlan = .empty
  }

  /// `true` when backed by a live `wgpu-native` hardware/software-Vulkan device.
  public var isUsingHardwareGPU: Bool {
    hardwareRenderer != nil
  }

  /// Identity and limits of the active hardware adapter, or `nil` when running on `SerenaRef`.
  public var activeAdapterInfo: WebGPUAdapterInfo? {
    hardwareRenderer?.context.adapterInfo
  }

  /// Current rendered RGBA8 framebuffer (populated via GPU readback or `SerenaRef` fallback).
  public var framebuffer: RGBA8Framebuffer {
    isUsingHardwareGPU ? currentFramebuffer : referenceBackend.framebuffer
  }

  public var clearColor: SIMD4<Float> {
    get { referenceBackend.clearColor }
    set { referenceBackend.clearColor = newValue }
  }

  public var shaderVariantState: ShaderVariantMachine.State { variantState }
  public var stagingStats: StagingStats { stagingPool.stats }

  /// When `true`, live swapchain frames push/pop a blocking validation scope (default `false` for
  /// non-blocking 120 Hz presentation; uncaptured device errors are always recorded).
  public var validateSwapchainFrames: Bool {
    get { hardwareRenderer?.validateSwapchainFrames ?? false }
    set { hardwareRenderer?.validateSwapchainFrames = newValue }
  }

  public var outlineStore: WindfoilOutlineStore? {
    get { referenceBackend.outlineStore }
    set {
      referenceBackend.outlineStore = newValue
      if !hasPackedOutlineTexels, let renderer = hardwareRenderer {
        try? renderer.resources.uploadOutlineStore(newValue)
      }
      damagePlanner.invalidate()
      hardwareRenderer?.invalidateRetainedState()
    }
  }

  public var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)? {
    get { referenceBackend.outlineEvaluator }
    set {
      referenceBackend.outlineEvaluator = newValue
      damagePlanner.invalidate()
      hardwareRenderer?.invalidateRetainedState()
    }
  }

  /// Uploads raw packed Windfoil outline texel words (4 `UInt32` words = 1 `RGBA32Uint` texel,
  /// 1024 texels per row) directly to the GPU outline texture.
  public mutating func setPackedOutlineTexels(_ texels: [UInt32]) {
    hasPackedOutlineTexels = !texels.isEmpty
    if let renderer = hardwareRenderer {
      if texels.isEmpty {
        try? renderer.resources.uploadOutlineStore(referenceBackend.outlineStore)
      } else {
        try? renderer.resources.uploadPackedOutlineWords(texels)
      }
    }
    damagePlanner.invalidate()
    hardwareRenderer?.invalidateRetainedState()
  }

  /// Convenience overload accepting `[SIMD4<UInt32>]` directly from `WindfoilPackedStore.texels`.
  public mutating func setPackedOutlineTexels(_ texels: [SIMD4<UInt32>]) {
    hasPackedOutlineTexels = !texels.isEmpty
    if let renderer = hardwareRenderer {
      if texels.isEmpty {
        try? renderer.resources.uploadOutlineStore(referenceBackend.outlineStore)
      } else {
        try? renderer.resources.uploadPackedOutlineSIMD4(texels)
      }
    }
    damagePlanner.invalidate()
    hardwareRenderer?.invalidateRetainedState()
  }

  /// Compiles every WGSL shader variant through real Naga inside validation error scopes.
  public func validateAllWGSLShaders() throws(SerenaGPUError) -> [String] {
    guard let renderer = hardwareRenderer else {
      throw .hardwareUnavailable("Real WebGPU device is required to validate WGSL via Naga")
    }
    return try renderer.validateAllWGSLShaders()
  }

  /// Creates an owned `GPUSurfaceTarget` attached to a native OS window/layer handle.
  public func createSurfaceTarget(
    descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo
  ) throws(SerenaGPUError) -> GPUSurfaceTarget {
    guard let renderer = hardwareRenderer else {
      throw .hardwareUnavailable("Real WebGPU device is required to create a GPUSurfaceTarget")
    }
    return try GPUSurfaceTarget(
      context: renderer.context,
      descriptor: descriptor,
      width: width,
      height: height,
      presentMode: presentMode
    )
  }

  @discardableResult
  public mutating func registerImage(_ image: RGBA8Framebuffer) -> Int {
    damagePlanner.invalidate()
    hardwareRenderer?.invalidateRetainedState()
    if let renderer = hardwareRenderer {
      do {
        try renderer.resources.uploadImage(image)
      } catch {
        renderer.resources.appendDummyImage()
      }
    }
    return referenceBackend.registerImage(image)
  }

  @discardableResult
  public mutating func registerGlyphPage(_ page: GlyphPage) -> Int {
    damagePlanner.invalidate()
    hardwareRenderer?.invalidateRetainedState()
    if let renderer = hardwareRenderer {
      do {
        try renderer.resources.uploadGlyphPage(page)
      } catch {
        renderer.resources.appendDummyGlyphPage()
      }
    }
    return referenceBackend.registerGlyphPage(page)
  }

  /// Configures whether GPU spring storage buffers (`@group(1)`) are bound for submitted frames.
  public mutating func setSpringsActive(_ active: Bool) {
    hasActiveSprings = active
  }

  /// Invalidates retained partial-damage state so the next frame redraws whole.
  public mutating func invalidateDamage() {
    damagePlanner.invalidate()
    hardwareRenderer?.invalidateRetainedState()
  }
}

extension SerenaGPUBackend {
  /// Submits one frame: steps `ShaderVariantMachine`, plans layers & damage, stages uploads,
  /// encodes `GPUFramePlan`, and executes real GPU rendering (or deterministic CPU fallback).
  public mutating func submit(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) {
    let (vpWidth, vpHeight, zeroArea, skipped, plan) = try prepareFrame(
      globals: globals, instances: instances)

    if !skipped && !zeroArea {
      let needsCPUOracle = referenceBackend.outlineEvaluator != nil && !hasPackedOutlineTexels
      if let renderer = hardwareRenderer, !needsCPUOracle {
        do {
          currentFramebuffer = try renderer.renderOffscreen(
            width: vpWidth,
            height: vpHeight,
            clearColor: referenceBackend.clearColor,
            globals: globals,
            instances: instances,
            layerPlan: plan.layerPlan,
            retainedLayerIDs: retainedLayerTargetIDs,
            keptDraw: plan.keptDraw,
            variant: variantState.activeVariant,
            pinnedEnabled: pinnedPipelinesEnabled
          )
        } catch {
          damagePlanner.invalidate()
          renderer.invalidateRetainedState()
          stagingPool.retire(completedFence: frameCounter)
          throw error
        }
      } else {
        referenceBackend.submit(globals: globals, instances: instances)
        currentFramebuffer = referenceBackend.framebuffer
      }
    }
    stagingPool.retire(completedFence: frameCounter)
  }

  internal mutating func presentToSurface(
    _ surface: OwnedWebGPUSurface,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    guard let renderer = hardwareRenderer else {
      throw .hardwareUnavailable("Real WebGPU device is required for surface presentation")
    }
    guard surface.isConfigured && surface.width > 0 && surface.height > 0 else {
      return .needsReconfigure
    }
    var surfaceGlobals = globals
    surfaceGlobals.viewport = SIMD2(Float(surface.width), Float(surface.height))
    if surface.needsFreshPresent {
      damagePlanner.invalidate()
    }
    let (_, _, zeroArea, skipped, plan) = try prepareFrame(
      globals: surfaceGlobals, instances: instances)
    defer { stagingPool.retire(completedFence: frameCounter) }
    if zeroArea || (skipped && !surface.needsFreshPresent) {
      return .presented
    }
    do {
      let status = try surface.presentFrame(
        renderer: renderer,
        clearColor: referenceBackend.clearColor,
        globals: surfaceGlobals,
        instances: instances,
        layerPlan: plan.layerPlan,
        retainedLayerIDs: retainedLayerTargetIDs,
        keptDraw: plan.keptDraw,
        variant: variantState.activeVariant,
        pinnedEnabled: pinnedPipelinesEnabled
      )
      switch status {
      case .presented, .suboptimalPresented:
        surface.needsFreshPresent = false
      case .skippedOccluded, .needsReconfigure:
        surface.needsFreshPresent = true
        damagePlanner.invalidate()
        renderer.invalidateRetainedState()
      }
      return status
    } catch {
      surface.needsFreshPresent = true
      damagePlanner.invalidate()
      renderer.invalidateRetainedState()
      throw error
    }
  }

  private var retainedLayerTargetIDs: Set<UInt64> {
    var ids: Set<UInt64> = []
    for target in layerPlanner.active {
      if let t = target { ids.insert(t.id) }
    }
    for target in layerPlanner.retained {
      ids.insert(target.id)
    }
    return ids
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
  private static func tryInitializeRenderer(searchPaths: [String]) -> WebGPURenderer? {
    guard let loaded = WebGPUDynamicLoader.open(searchPaths: searchPaths) else { return nil }
    guard let ctx = try? WebGPUContext(library: loaded) else { return nil }
    return try? WebGPURenderer(context: ctx)
  }

  private mutating func prepareFrame(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) -> (Int, Int, Bool, Bool, GPUFramePlan) {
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
    if currentFramebuffer.width != vpWidth || currentFramebuffer.height != vpHeight {
      currentFramebuffer = RGBA8Framebuffer(width: vpWidth, height: vpHeight)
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

    let plan = GPUFramePlan(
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
    lastFramePlan = plan
    return (vpWidth, vpHeight, zeroArea, skipped, plan)
  }

  private mutating func stepShaderVariantIfNeeded(instances: Span<GPUInstance>) {
    var wantsOutlines = false
    var wantsLCD = false
    for idx in 0..<instances.count {
      let inst = instances[idx]
      guard PinnedSpanPlanner.decodeKind(inst) == .glyph else { continue }
      if inst.radii.w > 0.0 {
        wantsOutlines = true
        if inst.border.w >= 1.5 && inst.border.w < 2.5 { wantsLCD = true }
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
          if let renderer = hardwareRenderer {
            do {
              try renderer.compileVariant(.windfoil)
              queue.append(.windfoilBuilt(attempt: attempt, source: .compiledWGSL))
            } catch {
              queue.append(.windfoilFailed(attempt: attempt, reason: "\(error)"))
            }
          } else {
            let wgsl = ShaderComposer.windfoilWGSL()
            queue.append(
              wgsl.isEmpty
                ? .windfoilFailed(attempt: attempt, reason: "empty windfoil WGSL")
                : .windfoilBuilt(attempt: attempt, source: .compiledWGSL)
            )
          }
        case .compileLCD(let attempt):
          if !adapterInfo.supportsDualSourceBlending {
            queue.append(.lcdFailed(attempt: attempt, reason: "dual-source blending unsupported"))
          } else if let renderer = hardwareRenderer {
            do {
              try renderer.compileVariant(.lcdDualSource)
              queue.append(.lcdBuilt(attempt: attempt))
            } catch {
              queue.append(.lcdFailed(attempt: attempt, reason: "\(error)"))
            }
          } else {
            queue.append(.lcdBuilt(attempt: attempt))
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
    return (copies, copies.reduce(0) { $0 + $1.byteCount })
  }
}
