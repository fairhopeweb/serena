public import SerenaCore
public import SerenaRef
public import SerenaRender

/// GPU-backed `RenderBackend` orchestrating native Apple Metal or `wgpu-native` hardware
/// rendering alongside `LayerPlanner`, `DamagePlanner`, `StagingPool`, and `ShaderVariantMachine`,
/// with seamless deterministic fallback to `SerenaRefBackend` on GPU-less hosts.
public struct SerenaGPUBackend: RenderBackend, ~Copyable {
  public typealias BackendError = SerenaGPUError

  package static let globalsBufferID: UInt64 = 1
  package static let instanceBufferID: UInt64 = 2
  package static let springNodesBufferID: UInt64 = 3

  public let executionMode: GPUExecutionMode
  public let adapterInfo: WebGPUAdapterInfo
  internal let hardwareRenderer: (any GPUHardwareRenderer)?
  internal var referenceBackend: SerenaRefBackend
  internal var currentFramebuffer: RGBA8Framebuffer
  internal var layerPlanner: LayerPlanner
  internal var damagePlanner: DamagePlanner
  private var stagingPool: StagingPool
  internal var variantState: ShaderVariantMachine.State
  internal var variantSequence: AttemptSequence
  private var frameCounter: UInt64
  internal var pinnedPipelinesEnabled: Bool
  internal var hasActiveSprings: Bool
  private var hasPackedOutlineTexels: Bool
  private var lastSplitTime: SIMD2<Float>
  internal var offscreenReadbackPending: Bool
  internal var hasCurrentFramebuffer: Bool
  internal var lastViewportWidth: Int
  internal var lastViewportHeight: Int

  public private(set) var lastFramePlan: GPUFramePlan
  public private(set) var lastSubmitTimings: GPUSubmitTimings = .zero
  public internal(set) var presentsWithTransaction: Bool = false

  /// Convenience initializer: `preferNativeWebGPU: true` uses `.automatic`; `false` uses
  /// `.referenceOnly`.
  public init(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    preferNativeWebGPU: Bool = true,
    searchPaths: [String] = [],
    pinnedPipelinesEnabled: Bool = true,
    backendPreference: GPUBackendPreference? = nil
  ) {
    let mode: GPUExecutionMode = preferNativeWebGPU ? .automatic : .referenceOnly
    let renderer: (any GPUHardwareRenderer)?
    if mode == .automatic {
      let preference = backendPreference ?? GPUBackendPreference.envBackendPreference()
      renderer = GPURendererFactory.tryInitialize(
        searchPaths: searchPaths, preference: preference)
    } else {
      renderer = nil
    }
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
  /// cannot initialize a hardware GPU device.
  public init(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    executionMode: GPUExecutionMode,
    searchPaths: [String] = [],
    pinnedPipelinesEnabled: Bool = true,
    backendPreference: GPUBackendPreference? = nil
  ) throws(SerenaGPUError) {
    let renderer: (any GPUHardwareRenderer)?
    switch executionMode {
    case .referenceOnly:
      renderer = nil
    case .automatic:
      let preference = backendPreference ?? GPUBackendPreference.envBackendPreference()
      renderer = GPURendererFactory.tryInitialize(
        searchPaths: searchPaths, preference: preference)
    case .hardwareOnly:
      let preference = backendPreference ?? GPUBackendPreference.envBackendPreference()
      renderer = try GPURendererFactory.initializeRequired(
        searchPaths: searchPaths, preference: preference)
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
    renderer: (any GPUHardwareRenderer)?,
    pinnedPipelinesEnabled: Bool
  ) {
    let safeW = max(width, 0)
    let safeH = max(height, 0)
    self.executionMode = executionMode
    self.hardwareRenderer = renderer
    self.adapterInfo = renderer?.adapterInfo ?? .softwareReference
    self.referenceBackend = SerenaRefBackend(
      width: renderer == nil ? safeW : 0,
      height: renderer == nil ? safeH : 0,
      clearColor: clearColor
    )
    self.currentFramebuffer = RGBA8Framebuffer(width: 0, height: 0)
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
    self.offscreenReadbackPending = false
    self.hasCurrentFramebuffer = false
    self.lastViewportWidth = safeW
    self.lastViewportHeight = safeH
    self.lastFramePlan = .empty
    self.lastSubmitTimings = .zero
  }

  /// `true` when backed by a live hardware GPU device (native Apple Metal or WebGPU).
  public var isUsingHardwareGPU: Bool {
    hardwareRenderer != nil
  }

  /// Identity and limits of the active hardware adapter, or `nil` when running on `SerenaRef`.
  public var activeAdapterInfo: WebGPUAdapterInfo? {
    hardwareRenderer?.adapterInfo
  }

  /// Current rendered RGBA8 framebuffer (populated via GPU readback or `SerenaRef` fallback).
  public var framebuffer: RGBA8Framebuffer {
    guard isUsingHardwareGPU else {
      return referenceBackend.framebuffer
    }
    if offscreenReadbackPending, let renderer = hardwareRenderer,
      let readback = try? renderer.readbackLastOffscreenTarget()
    {
      return readback
    }
    if hasCurrentFramebuffer {
      return currentFramebuffer
    }
    return RGBA8Framebuffer(width: lastViewportWidth, height: lastViewportHeight)
  }

  public var clearColor: SIMD4<Float> {
    get { referenceBackend.clearColor }
    set { referenceBackend.clearColor = newValue }
  }

  package var shaderVariantState: ShaderVariantMachine.State { variantState }
  package var stagingStats: StagingStats { stagingPool.stats }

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
        try? renderer.uploadOutlineStore(newValue)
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
        try? renderer.uploadOutlineStore(referenceBackend.outlineStore)
      } else {
        try? renderer.uploadPackedOutlineWords(texels)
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
        try? renderer.uploadOutlineStore(referenceBackend.outlineStore)
      } else {
        try? renderer.uploadPackedOutlineSIMD4(texels)
      }
    }
    damagePlanner.invalidate()
    hardwareRenderer?.invalidateRetainedState()
  }

  /// Compiles and validates every shader pipeline variant on the active hardware GPU.
  public func validateAllWGSLShaders() throws(SerenaGPUError) -> [String] {
    guard let renderer = hardwareRenderer else {
      throw .hardwareUnavailable("Real GPU device is required to validate GPU shaders")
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
      throw .hardwareUnavailable("Real GPU device is required to create a GPUSurfaceTarget")
    }
    return try renderer.createSurfaceTarget(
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
        try renderer.uploadImage(image)
      } catch {
        renderer.appendDummyImage()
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
        try renderer.uploadGlyphPage(page)
      } catch {
        renderer.appendDummyGlyphPage()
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
  /// encodes `GPUFramePlan`, and executes real GPU rendering with RGBA8 readback (or CPU fallback).
  public mutating func submit(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) {
    try submitInternal(globals: globals, instances: instances, readback: true)
  }

  /// Submits one frame to the GPU-resident offscreen target and waits for GPU completion,
  /// skipping CPU RGBA8 readback allocation and copy (reads back lazily if `.framebuffer` is read).
  public mutating func submitWithoutReadback(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) {
    try submitInternal(globals: globals, instances: instances, readback: false)
  }

  private mutating func submitInternal(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    readback: Bool
  ) throws(SerenaGPUError) {
    lastSubmitTimings = .zero
    let planStart = GPUClock.now()
    let (vpWidth, vpHeight, zeroArea, skipped, plan) = try prepareFrame(
      globals: globals, instances: instances)
    let planEncodeMs = GPUClock.elapsedMs(since: planStart)

    if zeroArea {
      currentFramebuffer = RGBA8Framebuffer(width: vpWidth, height: vpHeight)
      hasCurrentFramebuffer = true
      offscreenReadbackPending = false
      lastSubmitTimings = GPUSubmitTimings(wasSkipped: false)
      stagingPool.retire(completedFence: frameCounter)
      return
    }
    if skipped {
      lastSubmitTimings = GPUSubmitTimings(wasSkipped: true)
      stagingPool.retire(completedFence: frameCounter)
      return
    }
    let needsCPUOracle = referenceBackend.outlineEvaluator != nil && !hasPackedOutlineTexels
    if let renderer = hardwareRenderer, !needsCPUOracle {
      do {
        if readback {
          currentFramebuffer = try renderer.renderOffscreen(
            width: vpWidth, height: vpHeight, clearColor: referenceBackend.clearColor,
            globals: globals, instances: instances, layerPlan: plan.layerPlan,
            retainedLayerIDs: retainedLayerTargetIDs, keptDraw: plan.keptDraw,
            variant: variantState.activeVariant, pinnedEnabled: pinnedPipelinesEnabled
          )
          hasCurrentFramebuffer = true
          offscreenReadbackPending = false
        } else {
          try renderer.renderOffscreenGPUOnly(
            width: vpWidth, height: vpHeight, clearColor: referenceBackend.clearColor,
            globals: globals, instances: instances, layerPlan: plan.layerPlan,
            retainedLayerIDs: retainedLayerTargetIDs, keptDraw: plan.keptDraw,
            variant: variantState.activeVariant, pinnedEnabled: pinnedPipelinesEnabled
          )
          hasCurrentFramebuffer = false
          offscreenReadbackPending = true
        }
        lastSubmitTimings = renderer.lastSubmitTimings
      } catch {
        damagePlanner.invalidate()
        renderer.invalidateRetainedState()
        offscreenReadbackPending = false
        stagingPool.retire(completedFence: frameCounter)
        throw error
      }
    } else {
      lastSubmitTimings = executeSoftwareReference(
        width: vpWidth,
        height: vpHeight,
        globals: globals,
        instances: instances,
        plan: plan,
        planEncodeMs: planEncodeMs
      )
    }
    stagingPool.retire(completedFence: frameCounter)
  }

  internal mutating func presentToSurface(
    _ storage: GPUSurfaceTarget.Storage,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    lastSubmitTimings = .zero
    guard let renderer = hardwareRenderer else {
      throw .hardwareUnavailable("Real GPU device is required for surface presentation")
    }
    guard renderer.acceptsSurface(storage) else {
      throw .surfaceError("GPUSurfaceTarget does not match the active SerenaGPUBackend")
    }
    guard storage.isConfigured && storage.width > 0 && storage.height > 0 else {
      storage.needsFreshPresent = true
      damagePlanner.invalidate()
      renderer.invalidateRetainedState()
      lastSubmitTimings = GPUSubmitTimings(wasSkipped: true)
      return .needsReconfigure
    }
    var surfaceGlobals = globals
    surfaceGlobals.viewport = SIMD2(Float(storage.width), Float(storage.height))
    if storage.needsFreshPresent {
      damagePlanner.invalidate()
    }
    let (_, _, zeroArea, skipped, plan) = try prepareFrame(
      globals: surfaceGlobals, instances: instances)
    defer { stagingPool.retire(completedFence: frameCounter) }
    if zeroArea || (skipped && !storage.needsFreshPresent) {
      lastSubmitTimings = GPUSubmitTimings(wasSkipped: skipped && !zeroArea)
      return .presented
    }
    do {
      let status = try renderer.presentSurface(
        storage,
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
      case .presented:
        storage.needsFreshPresent = false
        lastSubmitTimings = renderer.lastSubmitTimings
      case .suboptimalPresented:
        storage.needsFreshPresent = true
        lastSubmitTimings = renderer.lastSubmitTimings
      case .skippedOccluded, .needsReconfigure:
        storage.needsFreshPresent = true
        lastSubmitTimings = GPUSubmitTimings(wasSkipped: true)
        damagePlanner.invalidate()
        renderer.invalidateRetainedState()
      }
      return status
    } catch {
      storage.needsFreshPresent = true
      damagePlanner.invalidate()
      renderer.invalidateRetainedState()
      throw error
    }
  }
}

extension SerenaGPUBackend {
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
    lastViewportWidth = vpWidth
    lastViewportHeight = vpHeight
    if !isUsingHardwareGPU,
      referenceBackend.framebuffer.width != vpWidth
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
