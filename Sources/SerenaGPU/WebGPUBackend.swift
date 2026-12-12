package import SerenaCore
internal import SerenaRef
package import SerenaRender

/// GPU-backed `RenderBackend` orchestrating native Apple Metal or `wgpu-native` hardware
/// rendering alongside `LayerPlanner`, `DamagePlanner`, and `ShaderVariantMachine`,
/// with seamless deterministic fallback to `SerenaRefBackend` on GPU-less hosts.
package final class SerenaGPUBackend: RenderBackend, RenderPipelineBackend {
  package typealias BackendError = SerenaGPUError

  /// Registers `SerenaGPUBackend` as the default `RenderBackendRegistry` factory for
  /// `RenderPipeline`.
  package static func registerAsDefaultPipelineBackend() {
    RenderBackendRegistry.register { request in
      if let backend = try? SerenaGPUBackend(
        width: request.width,
        height: request.height,
        clearColor: request.clearColor,
        executionMode: request.executionMode,
        backendPreference: request.backendPreference
      ) {
        return backend
      }
      return SerenaGPUBackend(
        width: request.width,
        height: request.height,
        clearColor: request.clearColor,
        preferNativeWebGPU: request.preferNativeGPU,
        backendPreference: request.backendPreference
      )
    }
  }

  package let executionMode: GPUExecutionMode
  package let adapterInfo: WebGPUAdapterInfo
  internal private(set) var hardwareRenderer: GPURenderer?
  internal var referenceBackend: SerenaRefBackend
  internal var currentFramebuffer: RGBA8Framebuffer
  internal var layerPlanner: LayerPlanner
  internal var damagePlanner: DamagePlanner
  internal var variants = StateMachineRunner<ShaderVariantMachine>(initialState: .classic)
  internal var frameCounter: UInt64
  internal var pinnedPipelinesEnabled: Bool
  private var hasPackedOutlineTexels: Bool
  private var lastSplitTime: SIMD2<Float>
  internal var offscreenReadbackPending: Bool
  internal var hasCurrentFramebuffer: Bool
  internal var lastViewportWidth: Int
  internal var lastViewportHeight: Int

  package private(set) var lastFramePlan: GPUFramePlan
  package internal(set) var lastSubmitTimings: GPUSubmitTimings = .zero
  package internal(set) var presentsWithTransaction: Bool = false

  /// Convenience initializer: `preferNativeWebGPU: true` uses `.automatic`; `false` uses
  /// `.referenceOnly`.
  package convenience init(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    preferNativeWebGPU: Bool = true,
    searchPaths: [String] = [],
    pinnedPipelinesEnabled: Bool = true,
    backendPreference: GPUBackendPreference? = nil
  ) {
    let mode: GPUExecutionMode = preferNativeWebGPU ? .automatic : .referenceOnly
    let renderer: GPURenderer?
    if mode == .automatic {
      let preference = backendPreference ?? GPUBackendPreference.envBackendPreference()
      renderer = try? GPURenderer.initialize(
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
  package convenience init(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    executionMode: GPUExecutionMode,
    searchPaths: [String] = [],
    pinnedPipelinesEnabled: Bool = true,
    backendPreference: GPUBackendPreference? = nil
  ) throws(SerenaGPUError) {
    let renderer: GPURenderer?
    switch executionMode {
    case .referenceOnly:
      renderer = nil
    case .automatic:
      let preference = backendPreference ?? GPUBackendPreference.envBackendPreference()
      renderer = try? GPURenderer.initialize(
        searchPaths: searchPaths, preference: preference)
    case .hardwareOnly:
      let preference = backendPreference ?? GPUBackendPreference.envBackendPreference()
      renderer = try GPURenderer.initialize(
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
    renderer: GPURenderer?,
    pinnedPipelinesEnabled: Bool
  ) {
    let safeW = max(width, 0)
    let safeH = max(height, 0)
    self.executionMode = executionMode
    self.hardwareRenderer = renderer
    self.adapterInfo = renderer?.controls.adapterInfo ?? .softwareReference
    self.referenceBackend = SerenaRefBackend(
      width: renderer == nil ? safeW : 0,
      height: renderer == nil ? safeH : 0,
      clearColor: clearColor
    )
    self.currentFramebuffer = RGBA8Framebuffer(width: 0, height: 0)
    self.layerPlanner = LayerPlanner(maxTargetDimension: adapterInfo.maxTextureDimension2D)
    self.damagePlanner = DamagePlanner()
    self.frameCounter = 0
    self.pinnedPipelinesEnabled = pinnedPipelinesEnabled
    self.hasPackedOutlineTexels = false
    self.lastSplitTime = .zero
    self.offscreenReadbackPending = false
    self.hasCurrentFramebuffer = false
    self.lastViewportWidth = safeW
    self.lastViewportHeight = safeH
    self.lastFramePlan = .empty
    self.lastSubmitTimings = .zero
  }

  package func closeGPUResources() {
    trimGPUResources(hidden: true)
    hardwareRenderer = nil
  }

  /// `true` when backed by a live hardware GPU device (native Apple Metal or WebGPU).
  package var isUsingHardwareGPU: Bool {
    hardwareRenderer != nil
  }

  /// Identity and limits of the active hardware adapter, or `nil` when running on `SerenaRef`.
  package var activeAdapterInfo: WebGPUAdapterInfo? {
    isUsingHardwareGPU ? adapterInfo : nil
  }

  /// Current rendered RGBA8 framebuffer (populated via GPU readback or `SerenaRef` fallback).
  package var framebuffer: RGBA8Framebuffer {
    guard isUsingHardwareGPU else {
      return referenceBackend.framebuffer
    }
    if offscreenReadbackPending,
      let readback = try? hardwareRenderer?.readbackLastOffscreenTarget()
    {
      currentFramebuffer = readback
      hasCurrentFramebuffer = true
      offscreenReadbackPending = false
    }
    if hasCurrentFramebuffer {
      return currentFramebuffer
    }
    return RGBA8Framebuffer(width: lastViewportWidth, height: lastViewportHeight)
  }

  package var clearColor: SIMD4<Float> {
    get { referenceBackend.clearColor }
    set { referenceBackend.clearColor = newValue }
  }

  package var shaderVariantState: ShaderVariantMachine.State { variants.state }
  package var failedCustomEffectCount: Int {
    hardwareRenderer?.controls.failedCustomEffectCount ?? 0
  }

  /// When `true`, live swapchain frames push/pop a blocking validation scope (default `false` for
  /// non-blocking 120 Hz presentation; uncaptured device errors are always recorded).
  package var validateSwapchainFrames: Bool {
    get { hardwareRenderer?.controls.validateSwapchainFrames ?? false }
    set { hardwareRenderer?.controls.validateSwapchainFrames = newValue }
  }

  package var outlineStore: WindfoilOutlineStore? {
    get { referenceBackend.outlineStore }
    set {
      referenceBackend.outlineStore = newValue
      if !hasPackedOutlineTexels, let renderer = hardwareRenderer?.controls {
        try? renderer.uploadOutlineStore(newValue)
      }
      invalidateDamage()
    }
  }

  package var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)? {
    get { referenceBackend.outlineEvaluator }
    set {
      referenceBackend.outlineEvaluator = newValue
      invalidateDamage()
    }
  }

  /// Optional custom `EffectRegistry` override used for `EffectKind.custom` shader lookups
  /// (falls back to `EffectRegistry.shared` when `nil`).
  package var effectRegistry: EffectRegistry? {
    get { referenceBackend.effectRegistry }
    set {
      referenceBackend.effectRegistry = newValue
      hardwareRenderer?.controls.effectRegistry = newValue
      invalidateDamage()
    }
  }

  /// Uploads raw packed Windfoil outline texel words (4 `UInt32` words = 1 `RGBA32Uint` texel,
  /// 1024 texels per row) directly to the GPU outline texture.
  package func setPackedOutlineTexels(_ texels: [UInt32]) {
    hasPackedOutlineTexels = !texels.isEmpty
    if let renderer = hardwareRenderer?.controls {
      if texels.isEmpty {
        try? renderer.uploadOutlineStore(referenceBackend.outlineStore)
      } else {
        try? renderer.uploadPackedOutlineWords(texels)
      }
    }
    invalidateDamage()
  }

  /// Convenience overload accepting `[SIMD4<UInt32>]` directly from `WindfoilPackedStore.texels`.
  package func setPackedOutlineTexels(_ texels: [SIMD4<UInt32>]) {
    hasPackedOutlineTexels = !texels.isEmpty
    if let renderer = hardwareRenderer?.controls {
      if texels.isEmpty {
        try? renderer.uploadOutlineStore(referenceBackend.outlineStore)
      } else {
        try? renderer.uploadPackedOutlineSIMD4(texels)
      }
    }
    invalidateDamage()
  }

  /// Compiles and validates every shader pipeline variant on the active hardware GPU.
  package func validateAllWGSLShaders() throws(SerenaGPUError) -> [String] {
    guard let renderer = hardwareRenderer?.controls else {
      throw .hardwareUnavailable("Real GPU device is required to validate GPU shaders")
    }
    return try renderer.validateAllWGSLShaders()
  }

  /// Creates an owned `GPUSurfaceTarget` attached to a native OS window/layer handle.
  package func createSurfaceTarget(
    descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false
  ) throws(SerenaGPUError) -> GPUSurfaceTarget {
    guard let renderer = hardwareRenderer?.controls else {
      throw .hardwareUnavailable("Real GPU device is required to create a GPUSurfaceTarget")
    }
    return try renderer.createSurfaceTarget(
      descriptor: descriptor,
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: transparent
    )
  }

  @discardableResult
  package func registerImage(_ image: RGBA8Framebuffer) -> Int {
    damagePlanner.invalidate()
    if let renderer = hardwareRenderer?.controls {
      renderer.invalidateRetainedState()
      do {
        try renderer.uploadImage(image)
      } catch {
        renderer.appendDummyImage()
      }
    }
    return referenceBackend.registerImage(image)
  }

  @discardableResult
  package func registerGlyphPage(_ page: GlyphPage) -> Int {
    damagePlanner.invalidate()
    if let renderer = hardwareRenderer?.controls {
      renderer.invalidateRetainedState()
      do {
        try renderer.uploadGlyphPage(page)
      } catch {
        renderer.appendDummyGlyphPage()
      }
    }
    return referenceBackend.registerGlyphPage(page)
  }

  /// Invalidates retained partial-damage state so the next frame redraws whole.
  package func invalidateDamage() {
    damagePlanner.invalidate()
    hardwareRenderer?.controls.invalidateRetainedState()
  }
}

extension SerenaGPUBackend {
  /// Submits one frame: steps `ShaderVariantMachine`, plans layers & damage, stages uploads,
  /// encodes `GPUFramePlan`, and executes real GPU rendering with RGBA8 readback (or CPU fallback).
  package func submit(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) {
    try submitInternal(globals: globals, instances: instances, effectPayloads: [], readback: true)
  }

  /// Submits one frame with optional `GPUEffectPayload` slots for `PrimitiveKind.effect`.
  package func submit(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload]
  ) throws(SerenaGPUError) {
    try submitInternal(
      globals: globals, instances: instances, effectPayloads: effectPayloads, readback: true
    )
  }

  /// Submits one frame to the GPU-resident offscreen target and waits for GPU completion,
  /// skipping CPU RGBA8 readback allocation and copy (reads back lazily if `.framebuffer` is read).
  package func submitWithoutReadback(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload] = []
  ) throws(SerenaGPUError) {
    try submitInternal(
      globals: globals, instances: instances, effectPayloads: effectPayloads, readback: false
    )
  }

  private func submitInternal(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload],
    readback: Bool
  ) throws(SerenaGPUError) {
    switch hardwareRenderer {
    case .webGPU(let renderer):
      try submitFrame(
        renderer, globals: globals, instances: instances, effectPayloads: effectPayloads,
        readback: readback)
    #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
      case .metal(let renderer):
        try submitFrame(
          renderer, globals: globals, instances: instances, effectPayloads: effectPayloads,
          readback: readback)
    #endif
    case nil:
      try submitFrame(
        WebGPURenderer?.none, globals: globals, instances: instances,
        effectPayloads: effectPayloads,
        readback: readback)
    }
  }

  private func submitFrame(
    _ renderer: (some GPUHardwareRenderer)?,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload],
    readback: Bool
  ) throws(SerenaGPUError) {
    lastSubmitTimings = .zero
    let planStart = GPUClock.now()
    let (vpWidth, vpHeight, zeroArea, skipped, plan) = try prepareFrame(
      renderer, globals: globals, instances: instances)
    let planEncodeMs = GPUClock.elapsedMs(since: planStart)

    if zeroArea {
      currentFramebuffer = RGBA8Framebuffer(width: vpWidth, height: vpHeight)
      hasCurrentFramebuffer = true
      offscreenReadbackPending = false
      lastSubmitTimings = GPUSubmitTimings(wasSkipped: false)
      return
    }
    if skipped {
      lastSubmitTimings = GPUSubmitTimings(wasSkipped: true)
      return
    }
    let needsCPUOracle = referenceBackend.outlineEvaluator != nil && !hasPackedOutlineTexels
    if let renderer, !needsCPUOracle {
      do {
        if readback {
          currentFramebuffer = try renderer.renderOffscreen(
            width: vpWidth, height: vpHeight, clearColor: referenceBackend.clearColor,
            globals: globals, instances: instances, layerPlan: plan.layerPlan,
            retainedLayerIDs: layerPlanner.residentIDs, keptDraw: plan.keptDraw,
            variant: shaderVariantState.activeVariant, pinnedEnabled: pinnedPipelinesEnabled,
            effectPayloads: effectPayloads
          )
          hasCurrentFramebuffer = true
          offscreenReadbackPending = false
        } else {
          try renderer.renderOffscreenGPUOnly(
            width: vpWidth, height: vpHeight, clearColor: referenceBackend.clearColor,
            globals: globals, instances: instances, layerPlan: plan.layerPlan,
            retainedLayerIDs: layerPlanner.residentIDs, keptDraw: plan.keptDraw,
            variant: shaderVariantState.activeVariant, pinnedEnabled: pinnedPipelinesEnabled,
            effectPayloads: effectPayloads
          )
          hasCurrentFramebuffer = false
          offscreenReadbackPending = true
        }
        recordHardwareSubmission(renderer.lastSubmitTimings)
      } catch {
        trimGPUResources(hidden: true)
        offscreenReadbackPending = false
        throw error
      }
    } else {
      if renderer != nil { trimGPUResources(hidden: true) }
      lastSubmitTimings = executeSoftwareReference(
        width: vpWidth,
        height: vpHeight,
        globals: globals,
        instances: instances,
        effectPayloads: effectPayloads,
        plan: plan,
        planEncodeMs: planEncodeMs
      )
    }
  }
}

extension SerenaGPUBackend {
  internal func recordHardwareSubmission(_ timings: GPUSubmitTimings) {
    lastSubmitTimings = timings
    lastFramePlan.stagedBytes = MemoryLayout<GlobalsUniform>.stride + timings.instanceBytesUploaded
  }

  internal func prepareFrame(
    _ renderer: (some GPUHardwareRenderer)?,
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
    if lastViewportWidth != vpWidth || lastViewportHeight != vpHeight {
      renderer?.invalidateRetainedState()
      lastViewportWidth = vpWidth
      lastViewportHeight = vpHeight
    }
    if renderer == nil,
      referenceBackend.framebuffer.width != vpWidth
        || referenceBackend.framebuffer.height != vpHeight
    {
      referenceBackend.framebuffer = RGBA8Framebuffer(width: vpWidth, height: vpHeight)
    }

    let splitTimeChanged = frameCounter > 1 && globals.splitTime != lastSplitTime
    lastSplitTime = globals.splitTime
    if frameCounter > 1 && splitTimeChanged {
      damagePlanner.invalidate()
    }

    stepShaderVariantIfNeeded(renderer, instances: instances)

    let zeroArea = vpWidth == 0 || vpHeight == 0
    if zeroArea { trimGPUResources(hidden: true) }
    let keptDraw = damagePlanner.plan(
      viewport: globals.viewport,
      clearColor: referenceBackend.clearColor,
      globalsFlags: globals.flags,
      instances: instances
    )
    let skipped = !zeroArea && keptDraw.isNoOpSkip && frameCounter > 1 && !splitTimeChanged
    // A no-op submits no passes. Do not claim content or allocate IDs without backing storage.
    let layerPlan: LayerFramePlan
    if zeroArea || skipped {
      if skipped && layerPlanner.active.contains(where: { $0 != nil && $0?.cacheKey == nil }) {
        trimGPUResources(hidden: false)
      }
      layerPlan = .empty
    } else {
      layerPlan = layerPlanner.plan(instances: instances, viewport: globals.viewport) { id, size in
        renderer?.isLayerTargetRendered(id, size: size) ?? true
      }
    }
    let stagedBytes =
      MemoryLayout<GlobalsUniform>.stride
      + ((skipped || zeroArea) ? 0 : instances.count * MemoryLayout<GPUInstance>.stride)

    let plan = GPUFramePlan(
      frameIndex: frameCounter,
      backendKind: adapterInfo.backendKind,
      activeShaderVariant: shaderVariantState.activeVariant,
      layerPlan: layerPlan,
      keptDraw: keptDraw,
      stagedBytes: stagedBytes,
      skippedRedraw: skipped
    )
    lastFramePlan = plan
    return (vpWidth, vpHeight, zeroArea, skipped, plan)
  }
}
