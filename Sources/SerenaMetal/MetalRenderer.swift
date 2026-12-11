public import SerenaRender

internal struct MetalFrameContext {
  let globals: GlobalsUniform
  var instances: [GPUInstance]
  let effectPayloads: [GPUEffectPayload]
  let instanceBuffer: MetalOwnedBuffer
  let instanceSlot: Int
  let variant: ActiveUberVariant
  let pinnedEnabled: Bool
  let clearColor: SIMD4<Float>
  let layerPlan: LayerFramePlan
  let scopeByBegin: [Int: Int]
  let compositeIndices: [Int: Int]
  let layerRects: [Int: SIMD4<Float>]
  let layerTextures: [Int: MetalOwnedTexture]
  let freshLayerScopes: Set<Int>
}

/// Native single-command-buffer Apple Metal frame execution engine supporting `RGBA16Float`
/// linear rendering, isolated & cached layers, Gaussian layer blur, dual-filter backdrop blur,
/// partial-damage scissor culling, unified-memory readback, and 120 Hz `CAMetalLayer` presentation.
public final class MetalRenderer {
  public let context: MetalContext
  internal let resources: MetalResourcePool
  public var validateSwapchainFrames = false
  public var effectRegistry: EffectRegistry?
  package var failedCustomEffectKeys: Set<UInt64> = []
  public private(set) var lastSubmitTimings: GPUSubmitTimings = .zero

  internal var activeDrawCallCount = 0
  internal var activeLayerPassCount = 0
  internal var activeCommandBufferCount = 0
  internal var defaultPresentsWithTransaction = false

  private var renderedLayerTargetIDs: Set<UInt64> = []
  private var hasRetainedMainTarget = false
  private var retainedWidth = 0
  private var retainedHeight = 0
  private var lastOffscreenTarget: MetalOwnedTexture?
  private var scratchInstances: [GPUInstance] = []

  public init(context: MetalContext) throws(SerenaGPUError) {
    self.context = context
    self.resources = try MetalResourcePool(context: context)
  }

  public convenience init() throws(SerenaGPUError) {
    try self.init(context: try MetalContext())
  }

  /// Compiles and caches every Metal render pipeline specialization on the active GPU.
  public func validateAllShaders() throws(SerenaGPUError) -> [String] {
    try context.validateAllShaders()
  }

  /// Precompiles the primary uber-shader pipeline for `variant`.
  package func compileVariant(_ variant: ActiveUberVariant) throws(SerenaGPUError) {
    switch variant {
    case .classic:
      _ = try context.pipelines.uberPipeline(variant: .classic, blendMode: .sourceOver)
    case .windfoil:
      _ = try context.pipelines.uberPipeline(variant: .windfoil, blendMode: .sourceOver)
    case .lcdDualSource:
      _ = try context.pipelines.uberPipeline(variant: .lcdDualSource, blendMode: .dualSourceLCD)
    }
  }

  /// Invalidates retained main framebuffer and cached isolated layer render flags.
  public func invalidateRetainedState() {
    hasRetainedMainTarget = false
    renderedLayerTargetIDs.removeAll(keepingCapacity: true)
  }

  internal static func sanitizeColor(_ color: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(
      color.x.isFinite ? color.x : 0.0,
      color.y.isFinite ? color.y : 0.0,
      color.z.isFinite ? color.z : 0.0,
      color.w.isFinite ? color.w : 0.0
    )
  }

  internal func setLastSubmitTimings(_ timings: GPUSubmitTimings) {
    lastSubmitTimings = timings
  }

  internal func isLayerTargetRendered(_ targetID: UInt64) -> Bool {
    renderedLayerTargetIDs.contains(targetID)
  }

  internal func markLayerTargetRendered(_ targetID: UInt64) {
    renderedLayerTargetIDs.insert(targetID)
  }

  internal func resetFrameCounters() {
    activeDrawCallCount = 0
    activeLayerPassCount = 0
    activeCommandBufferCount = 0
  }

  // MARK: - Resource Upload Forwarding

  public var glyphPageCount: Int { resources.glyphPageCount }
  public var imageCount: Int { resources.imageCount }

  public func uploadOutlineStore(_ store: WindfoilOutlineStore?) throws(SerenaGPUError) {
    try resources.uploadOutlineStore(store)
    invalidateRetainedState()
  }

  public func uploadPackedOutlineWords(_ words: [UInt32]) throws(SerenaGPUError) {
    try resources.uploadPackedOutlineWords(words)
    invalidateRetainedState()
  }

  public func uploadPackedOutlineSIMD4(_ texels: [SIMD4<UInt32>]) throws(SerenaGPUError) {
    try resources.uploadPackedOutlineSIMD4(texels)
    invalidateRetainedState()
  }

  public func uploadImage(_ image: RGBA8Framebuffer) throws(SerenaGPUError) {
    try resources.uploadImage(image)
    invalidateRetainedState()
  }

  public func replaceImage(at index: Int, _ image: RGBA8Framebuffer) throws(SerenaGPUError) {
    try resources.replaceImage(at: index, image)
    invalidateRetainedState()
  }

  public func appendDummyImage() {
    resources.appendDummyImage()
    invalidateRetainedState()
  }

  public func setDummyImage(at index: Int) {
    resources.setDummyImage(at: index)
    invalidateRetainedState()
  }

  public func truncateImages(to count: Int) {
    resources.truncateImages(to: count)
    invalidateRetainedState()
  }

  public func uploadGlyphPage(_ page: GlyphPage) throws(SerenaGPUError) {
    try resources.uploadGlyphPage(page)
    invalidateRetainedState()
  }

  public func replaceGlyphPage(at index: Int, _ page: GlyphPage) throws(SerenaGPUError) {
    try resources.replaceGlyphPage(at: index, page)
    invalidateRetainedState()
  }

  public func appendDummyGlyphPage() {
    resources.appendDummyGlyphPage()
    invalidateRetainedState()
  }

  public func setDummyGlyphPage(at index: Int) {
    resources.setDummyGlyphPage(at: index)
    invalidateRetainedState()
  }

  public func truncateGlyphPages(to count: Int) {
    resources.truncateGlyphPages(to: count)
    invalidateRetainedState()
  }
}

// MARK: - Offscreen Frame Rendering & Shared Encoding Pipeline

extension MetalRenderer {
  /// Renders one frame on a single `MetalCommandBuffer` and reads back `RGBA8Framebuffer` via
  /// unified-memory `MTLStorageModeShared` texture readback.
  package func renderOffscreen(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan = .empty,
    retainedLayerIDs: Set<UInt64> = [],
    keptDraw: KeptDraw = .whole(reason: .firstFrame),
    variant: ActiveUberVariant = .windfoil,
    pinnedEnabled: Bool = true,
    effectPayloads: [GPUEffectPayload] = []
  ) throws(SerenaGPUError) -> RGBA8Framebuffer {
    lastSubmitTimings = .zero
    guard try validateOffscreenViewport(width: width, height: height) else {
      lastOffscreenTarget = nil
      return RGBA8Framebuffer(width: width, height: height)
    }

    let frameStart = GPUClock.now()
    resetFrameCounters()
    let readbackTarget = try resources.ensureReadbackTarget(width: width, height: height)
    let encodeSRGB = globals.flags.x <= 0.5
    let stageTimings = try runOffscreenCommandBuffer(
      width: width, height: height, clearColor: Self.sanitizeColor(clearColor), globals: globals,
      instances: instances, layerPlan: layerPlan, retainedLayerIDs: retainedLayerIDs,
      keptDraw: keptDraw, variant: variant, pinnedEnabled: pinnedEnabled,
      effectPayloads: effectPayloads, readbackTarget: readbackTarget, encodeSRGB: encodeSRGB
    )
    lastOffscreenTarget = readbackTarget

    let readbackStart = GPUClock.now()
    let framebuffer: RGBA8Framebuffer
    do {
      framebuffer = try readbackTarget.readbackRGBA8()
    } catch {
      invalidateRetainedState()
      lastOffscreenTarget = nil
      lastSubmitTimings = .zero
      throw error
    }
    let frameEnd = GPUClock.now()

    lastSubmitTimings = GPUSubmitTimings(
      uploadMs: stageTimings.uploadMs,
      encodeMs: stageTimings.encodeMs,
      submitMs: stageTimings.submitMs,
      readbackMs: GPUClock.elapsedMs(since: readbackStart, to: frameEnd),
      totalGpuMs: GPUClock.elapsedMs(since: frameStart, to: frameEnd),
      commandBufferCount: activeCommandBufferCount,
      drawCallCount: activeDrawCallCount,
      layerPassCount: activeLayerPassCount,
      instanceCount: instances.count,
      wasSkipped: false
    )
    return framebuffer
  }

  /// Renders one frame on a single `MetalCommandBuffer` into the GPU-resident offscreen target
  /// and waits for GPU completion, skipping the CPU `RGBA8Framebuffer` readback copy.
  package func renderOffscreenGPUOnly(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan = .empty,
    retainedLayerIDs: Set<UInt64> = [],
    keptDraw: KeptDraw = .whole(reason: .firstFrame),
    variant: ActiveUberVariant = .windfoil,
    pinnedEnabled: Bool = true,
    effectPayloads: [GPUEffectPayload] = []
  ) throws(SerenaGPUError) {
    lastSubmitTimings = .zero
    guard try validateOffscreenViewport(width: width, height: height) else {
      lastOffscreenTarget = nil
      return
    }

    let frameStart = GPUClock.now()
    resetFrameCounters()
    let encodeSRGB = globals.flags.x <= 0.5
    let offscreenTarget = try resources.ensurePrivateOffscreenTarget(
      width: width, height: height, srgb: encodeSRGB
    )
    let stageTimings = try runOffscreenCommandBuffer(
      width: width, height: height, clearColor: Self.sanitizeColor(clearColor), globals: globals,
      instances: instances, layerPlan: layerPlan, retainedLayerIDs: retainedLayerIDs,
      keptDraw: keptDraw, variant: variant, pinnedEnabled: pinnedEnabled,
      effectPayloads: effectPayloads, readbackTarget: offscreenTarget,
      encodeSRGB: !offscreenTarget.format.isSRGB && encodeSRGB
    )
    lastOffscreenTarget = offscreenTarget
    let frameEnd = GPUClock.now()

    lastSubmitTimings = GPUSubmitTimings(
      uploadMs: stageTimings.uploadMs,
      encodeMs: stageTimings.encodeMs,
      submitMs: stageTimings.submitMs,
      readbackMs: 0.0,
      totalGpuMs: GPUClock.elapsedMs(since: frameStart, to: frameEnd),
      commandBufferCount: activeCommandBufferCount,
      drawCallCount: activeDrawCallCount,
      layerPassCount: activeLayerPassCount,
      instanceCount: instances.count,
      wasSkipped: false
    )
  }

  /// Reads back the most recently rendered offscreen target on demand, if one is resident.
  public func readbackLastOffscreenTarget() throws(SerenaGPUError) -> RGBA8Framebuffer? {
    guard let target = lastOffscreenTarget else {
      return nil
    }
    return try target.readbackRGBA8()
  }

  private func validateOffscreenViewport(width: Int, height: Int) throws(SerenaGPUError) -> Bool {
    if width < 0 || height < 0 {
      throw .invalidViewport(width: Float(width), height: Float(height))
    }
    guard width > 0 && height > 0 else { return false }
    let maxDim = context.adapterInfo.maxTextureDimension2D
    guard width <= maxDim && height <= maxDim else {
      throw .invalidViewport(width: Float(width), height: Float(height))
    }
    return true
  }

  private func runOffscreenCommandBuffer(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    retainedLayerIDs: Set<UInt64>,
    keptDraw: KeptDraw,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool,
    effectPayloads: [GPUEffectPayload],
    readbackTarget: MetalOwnedTexture,
    encodeSRGB: Bool
  ) throws(SerenaGPUError) -> (uploadMs: Double, encodeMs: Double, submitMs: Double) {
    do {
      return try encodeFrameToMainTarget(
        width: width, height: height, clearColor: clearColor, globals: globals,
        instances: instances, layerPlan: layerPlan, retainedLayerIDs: retainedLayerIDs,
        keptDraw: keptDraw, variant: variant, pinnedEnabled: pinnedEnabled,
        effectPayloads: effectPayloads,
        postMainPass: { cmd, mainTarget throws(SerenaGPUError) in
          try encodePresentBlitPass(
            cmd: cmd, source: mainTarget, destination: readbackTarget,
            width: width, height: height, encodeSRGB: encodeSRGB
          )
        },
        commitPass: { cmd, slot throws(SerenaGPUError) in
          try cmd.commitAndWait()
          resources.clearSlotInFlight(slot)
        }
      )
    } catch {
      invalidateRetainedState()
      lastOffscreenTarget = nil
      lastSubmitTimings = .zero
      throw error
    }
  }
}

extension MetalRenderer {
  internal func encodeFrameToMainTarget(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    retainedLayerIDs: Set<UInt64>,
    keptDraw: KeptDraw,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool,
    effectPayloads: [GPUEffectPayload] = [],
    postMainPass: (MetalCommandBuffer, MetalOwnedTexture) throws(SerenaGPUError) -> Void,
    commitPass: (MetalCommandBuffer, Int) throws(SerenaGPUError) -> Void
  ) throws(SerenaGPUError) -> (uploadMs: Double, encodeMs: Double, submitMs: Double) {
    let uploadStart = GPUClock.now()
    let mainTarget = try resources.ensureMainLinearTarget(width: width, height: height)
    if retainedWidth != width || retainedHeight != height {
      invalidateRetainedState()
      retainedWidth = width
      retainedHeight = height
    }
    var frame = try buildFrameContext(
      width: width, height: height, clearColor: clearColor, globals: globals,
      instances: instances, layerPlan: layerPlan, variant: variant, pinnedEnabled: pinnedEnabled,
      effectPayloads: effectPayloads
    )
    defer {
      var recycled = frame.instances
      frame.instances = []
      recycled.removeAll(keepingCapacity: true)
      scratchInstances = recycled
    }
    let uploadEnd = GPUClock.now()

    var slotCommitted = false
    defer {
      if !slotCommitted {
        resources.clearSlotInFlight(frame.instanceSlot)
      }
    }
    let cmd = try MetalCommandBuffer(context: context)
    try renderAllIsolatedLayers(cmd: cmd, frame: frame, originalCount: instances.count)
    if keptDraw.isPartialDamage && hasRetainedMainTarget && !layerPlan.hasBlurOrEffect,
      case .partial(let rects) = keptDraw,
      Self.shouldUsePartialMainPass(rects: rects, width: width, height: height)
    {
      try encodePartialMainPass(
        cmd: cmd, target: mainTarget, rects: rects, frame: frame, originalCount: instances.count
      )
    } else {
      try encodeTargetRange(
        cmd: cmd, target: mainTarget, targetOrigin: .zero,
        targetSize: SIMD2(Float(width), Float(height)), range: 0..<instances.count,
        scissor: PixelRect(x0: 0, y0: 0, x1: width, y1: height), clearTarget: true,
        clearColor: clearColor, additive: false, isMainTarget: true, frame: frame
      )
    }
    try postMainPass(cmd, mainTarget)
    let encodeEnd = GPUClock.now()

    try commitPass(cmd, frame.instanceSlot)
    slotCommitted = true
    activeCommandBufferCount &+= 1
    let submitEnd = GPUClock.now()

    hasRetainedMainTarget = true
    pruneLayerTargets(layerPlan: layerPlan, retainedLayerIDs: retainedLayerIDs)
    return (
      uploadMs: GPUClock.elapsedMs(since: uploadStart, to: uploadEnd),
      encodeMs: GPUClock.elapsedMs(since: uploadEnd, to: encodeEnd),
      submitMs: GPUClock.elapsedMs(since: encodeEnd, to: submitEnd)
    )
  }

  private func buildFrameContext(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool,
    effectPayloads: [GPUEffectPayload]
  ) throws(SerenaGPUError) -> MetalFrameContext {
    var gpuGlobals = globals
    gpuGlobals.viewport = SIMD2(Float(width), Float(height))
    var allInstances: [GPUInstance] = []
    swap(&allInstances, &scratchInstances)
    allInstances.removeAll(keepingCapacity: true)
    allInstances.reserveCapacity(instances.count + layerPlan.scopes.count)
    for idx in 0..<instances.count {
      allInstances.append(instances[idx])
    }
    let prepared = try prepareIsolatedLayers(
      allInstances: &allInstances,
      layerPlan: layerPlan,
      viewportWidth: width,
      viewportHeight: height
    )
    let (instBuf, instSlot) = try resources.uploadInstancesWithSlot(allInstances)
    return MetalFrameContext(
      globals: gpuGlobals,
      instances: allInstances,
      effectPayloads: effectPayloads,
      instanceBuffer: instBuf,
      instanceSlot: instSlot,
      variant: variant,
      pinnedEnabled: pinnedEnabled,
      clearColor: clearColor,
      layerPlan: layerPlan,
      scopeByBegin: prepared.scopeByBegin,
      compositeIndices: prepared.compositeIndices,
      layerRects: prepared.layerRects,
      layerTextures: prepared.layerTextures,
      freshLayerScopes: prepared.freshLayerScopes
    )
  }

  private func encodePartialMainPass(
    cmd: MetalCommandBuffer,
    target: MetalOwnedTexture,
    rects: [PixelRect],
    frame: MetalFrameContext,
    originalCount: Int
  ) throws(SerenaGPUError) {
    guard !rects.isEmpty else { return }
    let clearPipe = try context.pipelines.clearColor(pixelFormat: .rgba16Float)
    let limit = min(max(originalCount, 0), frame.instances.count)
    let culled = DamagePlanner.cullInstances(
      instances: frame.instances.span.extracting(0..<limit),
      to: rects,
      viewport: frame.globals.viewport
    )
    let enc = try cmd.beginRenderPass(target: target, loadClear: false)
    defer { enc.end() }

    enc.setViewport(width: target.width, height: target.height)
    let targetRect = PixelRect(x0: 0, y0: 0, x1: target.width, y1: target.height)
    for (rectIdx, rect) in rects.enumerated() {
      let clamped = rect.intersected(with: targetRect)
      guard !clamped.isEmpty else { continue }
      enc.setScissor(
        x: clamped.x0, y: clamped.y0, width: clamped.width, height: clamped.height,
        targetWidth: target.width, targetHeight: target.height
      )
      enc.setPipeline(clearPipe)
      enc.setFragmentBytes(frame.clearColor, index: 0)
      enc.draw(primitive: .triangle, vertexCount: 3)
      activeDrawCallCount &+= 1
      for subRange in culled[rectIdx] {
        try encodeInstanceRange(
          enc: enc,
          range: subRange,
          projection: .zero,
          additive: false,
          isMainTarget: true,
          frame: frame
        )
      }
    }
  }

  private static func shouldUsePartialMainPass(
    rects: [PixelRect],
    width: Int,
    height: Int
  ) -> Bool {
    if rects.isEmpty { return true }
    let viewportArea = width * height
    guard viewportArea > 0 else { return false }
    var dirtyArea = 0
    for rect in rects {
      dirtyArea += rect.width * rect.height
    }
    return dirtyArea * 10 < viewportArea * 6
  }

  private func pruneLayerTargets(layerPlan: LayerFramePlan, retainedLayerIDs: Set<UInt64>) {
    var keepIDs = retainedLayerIDs
    for scope in layerPlan.scopes {
      if let id = scope.disposition.targetID { keepIDs.insert(id) }
    }
    let evicted = resources.pruneLayerTargets(keeping: keepIDs)
    if !evicted.isEmpty {
      renderedLayerTargetIDs.subtract(evicted)
    }
  }
}
