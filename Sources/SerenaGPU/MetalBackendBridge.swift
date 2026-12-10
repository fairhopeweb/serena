#if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
  internal import SerenaMetal
  import SerenaRef
  import SerenaRender

  /// Bridges `SerenaMetal.MetalRenderer` onto `SerenaGPU`'s `GPUHardwareRenderer` contract.
  internal final class MetalHardwareRenderer: GPUHardwareRenderer {
    static let nativeLibrarySentinel = "<native:Metal>"

    let renderer: MetalRenderer
    let adapterInfo: WebGPUAdapterInfo
    private var presentsWithTransaction = false

    init() throws(SerenaGPUError) {
      do {
        let metalRenderer = try MetalRenderer()
        self.renderer = metalRenderer
        self.adapterInfo = Self.translateAdapterInfo(metalRenderer.context.adapterInfo)
      } catch {
        throw Self.translateError(error)
      }
    }

    var validateSwapchainFrames: Bool {
      get { renderer.validateSwapchainFrames }
      set { renderer.validateSwapchainFrames = newValue }
    }

    var effectRegistry: EffectRegistry? {
      get { renderer.effectRegistry }
      set { renderer.effectRegistry = newValue }
    }

    var failedCustomEffectCount: Int {
      renderer.failedCustomEffectKeys.count
    }

    var lastSubmitTimings: GPUSubmitTimings {
      Self.translateTimings(renderer.lastSubmitTimings)
    }

    func validateAllWGSLShaders() throws(SerenaGPUError) -> [String] {
      do {
        return try renderer.validateAllShaders()
      } catch {
        throw Self.translateError(error)
      }
    }

    func compileVariant(_ variant: ActiveUberVariant) throws(SerenaGPUError) {
      do {
        try renderer.compileVariant(Self.translateVariant(variant))
      } catch {
        throw Self.translateError(error)
      }
    }

    func invalidateRetainedState() {
      renderer.invalidateRetainedState()
    }

    func uploadOutlineStore(_ store: WindfoilOutlineStore?) throws(SerenaGPUError) {
      do {
        try renderer.uploadOutlineStore(store)
      } catch {
        throw Self.translateError(error)
      }
    }

    func uploadPackedOutlineWords(_ words: [UInt32]) throws(SerenaGPUError) {
      do {
        try renderer.uploadPackedOutlineWords(words)
      } catch {
        throw Self.translateError(error)
      }
    }

    func uploadPackedOutlineSIMD4(_ texels: [SIMD4<UInt32>]) throws(SerenaGPUError) {
      do {
        try renderer.uploadPackedOutlineSIMD4(texels)
      } catch {
        throw Self.translateError(error)
      }
    }

    func uploadImage(_ image: RGBA8Framebuffer) throws(SerenaGPUError) {
      do {
        try renderer.uploadImage(image)
      } catch {
        throw Self.translateError(error)
      }
    }

    func replaceImage(at index: Int, _ image: RGBA8Framebuffer) throws(SerenaGPUError) {
      do {
        try renderer.replaceImage(at: index, image)
      } catch {
        throw Self.translateError(error)
      }
    }

    func appendDummyImage() {
      renderer.appendDummyImage()
    }

    func setDummyImage(at index: Int) {
      renderer.setDummyImage(at: index)
    }

    func truncateImages(to count: Int) {
      renderer.truncateImages(to: count)
    }

    func uploadGlyphPage(_ page: GlyphPage) throws(SerenaGPUError) {
      do {
        try renderer.uploadGlyphPage(page)
      } catch {
        throw Self.translateError(error)
      }
    }

    func replaceGlyphPage(at index: Int, _ page: GlyphPage) throws(SerenaGPUError) {
      do {
        try renderer.replaceGlyphPage(at: index, page)
      } catch {
        throw Self.translateError(error)
      }
    }

    func appendDummyGlyphPage() {
      renderer.appendDummyGlyphPage()
    }

    func setDummyGlyphPage(at index: Int) {
      renderer.setDummyGlyphPage(at: index)
    }

    func truncateGlyphPages(to count: Int) {
      renderer.truncateGlyphPages(to: count)
    }

    func renderOffscreen(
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
      effectPayloads: [GPUEffectPayload]
    ) throws(SerenaGPUError) -> RGBA8Framebuffer {
      do {
        return try renderer.renderOffscreen(
          width: width,
          height: height,
          clearColor: clearColor,
          globals: globals,
          instances: instances,
          layerPlan: Self.translateLayerPlan(layerPlan),
          retainedLayerIDs: retainedLayerIDs,
          keptDraw: Self.translateKeptDraw(keptDraw),
          variant: Self.translateVariant(variant),
          pinnedEnabled: pinnedEnabled,
          effectPayloads: effectPayloads
        )
      } catch {
        throw Self.translateError(error)
      }
    }

    func renderOffscreenGPUOnly(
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
      effectPayloads: [GPUEffectPayload]
    ) throws(SerenaGPUError) {
      do {
        try renderer.renderOffscreenGPUOnly(
          width: width,
          height: height,
          clearColor: clearColor,
          globals: globals,
          instances: instances,
          layerPlan: Self.translateLayerPlan(layerPlan),
          retainedLayerIDs: retainedLayerIDs,
          keptDraw: Self.translateKeptDraw(keptDraw),
          variant: Self.translateVariant(variant),
          pinnedEnabled: pinnedEnabled,
          effectPayloads: effectPayloads
        )
      } catch {
        throw Self.translateError(error)
      }
    }

    func readbackLastOffscreenTarget() throws(SerenaGPUError) -> RGBA8Framebuffer? {
      do {
        return try renderer.readbackLastOffscreenTarget()
      } catch {
        throw Self.translateError(error)
      }
    }

    func createSurfaceTarget(
      descriptor: NativeSurfaceDescriptor,
      width: Int,
      height: Int,
      presentMode: SurfacePresentMode,
      transparent: Bool
    ) throws(SerenaGPUError) -> GPUSurfaceTarget {
      guard case .metalLayer(let handle) = descriptor else {
        throw .surfaceError(
          "Native Apple Metal backend requires a .metalLayer NativeSurfaceDescriptor"
        )
      }
      guard !handle.isNull else {
        throw .surfaceError("Cannot create Metal GPUSurfaceTarget from a null CAMetalLayer handle")
      }
      let metalHandle = MetalLayerHandle(bitPattern: handle.bitPattern)
      do {
        let surface = try MetalSurface(
          context: renderer.context,
          layerHandle: metalHandle,
          width: width,
          height: height,
          presentMode: Self.toMetalPresentMode(presentMode),
          transparent: transparent
        )
        if presentsWithTransaction {
          surface.setPresentsWithTransaction(true)
        }
        return GPUSurfaceTarget(metalSurface: surface, presentMode: presentMode)
      } catch {
        throw Self.translateError(error)
      }
    }

    func acceptsSurface(_ storage: GPUSurfaceTarget.Storage) -> Bool {
      if case .metal(let surface) = storage {
        return surface.context === renderer.context
      }
      return false
    }

    func presentSurface(
      _ storage: GPUSurfaceTarget.Storage,
      clearColor: SIMD4<Float>,
      globals: GlobalsUniform,
      instances: Span<GPUInstance>,
      layerPlan: LayerFramePlan,
      retainedLayerIDs: Set<UInt64>,
      keptDraw: KeptDraw,
      variant: ActiveUberVariant,
      pinnedEnabled: Bool,
      effectPayloads: [GPUEffectPayload]
    ) throws(SerenaGPUError) -> SurfaceFrameStatus {
      guard case .metal(let surface) = storage, surface.context === renderer.context else {
        throw .surfaceError("GPUSurfaceTarget does not match the active Metal backend")
      }
      do {
        let status = try surface.presentFrame(
          renderer: renderer,
          clearColor: clearColor,
          globals: globals,
          instances: instances,
          layerPlan: Self.translateLayerPlan(layerPlan),
          retainedLayerIDs: retainedLayerIDs,
          keptDraw: Self.translateKeptDraw(keptDraw),
          variant: Self.translateVariant(variant),
          pinnedEnabled: pinnedEnabled,
          effectPayloads: effectPayloads
        )
        return Self.translateSurfaceStatus(status)
      } catch {
        throw Self.translateError(error)
      }
    }

    func setPresentsWithTransaction(_ enabled: Bool) {
      presentsWithTransaction = enabled
    }

    func setPresentsWithTransaction(_ enabled: Bool, on storage: GPUSurfaceTarget.Storage) {
      presentsWithTransaction = enabled
      if case .metal(let surface) = storage {
        surface.setPresentsWithTransaction(enabled)
      }
    }
  }

  extension MetalHardwareRenderer {
    static func translateAdapterInfo(_ info: MetalAdapterInfo) -> WebGPUAdapterInfo {
      WebGPUAdapterInfo(
        backendKind: .metalNative,
        name: info.name,
        libraryPath: nativeLibrarySentinel,
        supportsDualSourceBlending: info.supportsDualSourceBlending,
        supportsUnifiedMemoryDirectWrite: info.hasUnifiedMemory,
        maxTextureDimension2D: info.maxTextureDimension2D,
        supportsTimestampQueries: info.supportsTimestampQueries
      )
    }

    static func translateLayerPlan(_ plan: LayerFramePlan) -> MetalLayerPlan {
      if plan.scopes.isEmpty {
        return MetalLayerPlan(
          scopes: [],
          hasUnbalancedScopes: plan.hasUnbalancedScopes,
          hasIsolatedLayers: plan.hasIsolatedLayers,
          hasTurnedLayers: plan.hasTurnedLayers,
          hasBlurOrEffect: plan.hasBlurOrEffect
        )
      }
      var scopes: [MetalLayerScope] = []
      scopes.reserveCapacity(plan.scopes.count)
      for scope in plan.scopes {
        let disposition: MetalLayerDisposition
        switch scope.disposition {
        case .skip:
          disposition = .skip
        case .inline:
          disposition = .inline
        case .render(let rect, let targetID, _):
          disposition = .render(rect: rect, targetID: targetID)
        case .cached(let rect, let targetID, _):
          disposition = .cached(rect: rect, targetID: targetID)
        }
        scopes.append(
          MetalLayerScope(
            index: scope.index,
            beginIndex: scope.beginIndex,
            endIndex: scope.endIndex,
            parentIndex: scope.parentIndex,
            depth: scope.depth,
            disposition: disposition,
            blurSigma: scope.blurSigma,
            isAdditive: scope.isAdditive,
            isDstIn: scope.isDstIn,
            isTurned: scope.isTurned,
            isScaled: scope.isScaled
          )
        )
      }
      return MetalLayerPlan(
        scopes: scopes,
        hasUnbalancedScopes: plan.hasUnbalancedScopes,
        hasIsolatedLayers: plan.hasIsolatedLayers,
        hasTurnedLayers: plan.hasTurnedLayers,
        hasBlurOrEffect: plan.hasBlurOrEffect
      )
    }

    static func translateKeptDraw(_ keptDraw: KeptDraw) -> MetalKeptDraw {
      switch keptDraw {
      case .partial(let rects):
        return .partial(rects)
      case .whole:
        return .whole
      }
    }

    static func translateVariant(_ variant: ActiveUberVariant) -> MetalUberVariant {
      switch variant {
      case .classic:
        return .classic
      case .windfoil:
        return .windfoil
      case .lcdDualSource:
        return .lcdDualSource
      }
    }

    static func translateTimings(_ timings: MetalSubmitTimings) -> GPUSubmitTimings {
      GPUSubmitTimings(
        uploadMs: timings.uploadMs,
        encodeMs: timings.encodeMs,
        submitMs: timings.submitMs,
        readbackMs: timings.readbackMs,
        totalGpuMs: timings.totalGpuMs,
        commandBufferCount: timings.commandBufferCount,
        drawCallCount: timings.drawCallCount,
        layerPassCount: timings.layerPassCount,
        instanceCount: timings.instanceCount,
        wasSkipped: timings.wasSkipped
      )
    }

    static func toMetalPresentMode(_ mode: SurfacePresentMode) -> MetalPresentMode {
      switch mode {
      case .fifo:
        return .fifo
      case .fifoRelaxed:
        return .fifoRelaxed
      case .immediate:
        return .immediate
      case .mailbox:
        return .mailbox
      }
    }

    static func translateSurfaceStatus(_ status: MetalSurfaceStatus) -> SurfaceFrameStatus {
      switch status {
      case .presented:
        return .presented
      case .suboptimalPresented:
        return .suboptimalPresented
      case .skippedOccluded:
        return .skippedOccluded
      case .needsReconfigure:
        return .needsReconfigure
      }
    }

    static func translateError(_ error: MetalError) -> SerenaGPUError {
      switch error {
      case .unavailable(let message):
        return .hardwareUnavailable(message)
      case .invalidViewport(let width, let height):
        return .invalidViewport(width: width, height: height)
      case .shaderCompilationFailed(let shader, let message):
        return .shaderCompilationFailed(shader: shader, message: message)
      case .pipelineCreationFailed(let name, let message):
        return .shaderCompilationFailed(shader: name, message: message)
      case .resourceCreationFailed(let message):
        return .deviceError(message)
      case .commandBufferFailed(let message):
        return .deviceError(message)
      case .surfaceError(let message):
        return .surfaceError(message)
      case .readbackFailed(let message):
        return .deviceError(message)
      }
    }
  }
#endif
