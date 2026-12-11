internal import SerenaCore
internal import SerenaRender

#if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
  internal import SerenaMetal
#endif

extension WebGPURenderer: GPUHardwareRenderer {
  package var adapterInfo: WebGPUAdapterInfo { context.adapterInfo }

  package func uploadOutlineStore(_ store: WindfoilOutlineStore?) throws(SerenaGPUError) {
    try resources.uploadOutlineStore(store)
  }

  package func uploadPackedOutlineWords(_ words: [UInt32]) throws(SerenaGPUError) {
    try resources.uploadPackedOutlineWords(words)
  }

  package func uploadPackedOutlineSIMD4(_ texels: [SIMD4<UInt32>]) throws(SerenaGPUError) {
    try resources.uploadPackedOutlineSIMD4(texels)
  }

  package func uploadImage(_ image: RGBA8Framebuffer) throws(SerenaGPUError) {
    try resources.uploadImage(image)
  }

  package func replaceImage(at index: Int, _ image: RGBA8Framebuffer) throws(SerenaGPUError) {
    try resources.replaceImage(at: index, image)
  }

  package func appendDummyImage() {
    resources.appendDummyImage()
  }

  package func setDummyImage(at index: Int) {
    resources.setDummyImage(at: index)
  }

  package func truncateImages(to count: Int) {
    resources.truncateImages(to: count)
  }

  package func uploadGlyphPage(_ page: GlyphPage) throws(SerenaGPUError) {
    try resources.uploadGlyphPage(page)
  }

  package func replaceGlyphPage(at index: Int, _ page: GlyphPage) throws(SerenaGPUError) {
    try resources.replaceGlyphPage(at: index, page)
  }

  package func appendDummyGlyphPage() {
    resources.appendDummyGlyphPage()
  }

  package func setDummyGlyphPage(at index: Int) {
    resources.setDummyGlyphPage(at: index)
  }

  package func truncateGlyphPages(to count: Int) {
    resources.truncateGlyphPages(to: count)
  }

  package func createSurfaceTarget(
    descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode,
    transparent: Bool
  ) throws(SerenaGPUError) -> GPUSurfaceTarget {
    let surface = try OwnedWebGPUSurface(context: context, descriptor: descriptor)
    if width != 0 || height != 0 {
      try surface.configure(
        width: width,
        height: height,
        presentMode: presentMode,
        transparent: transparent
      )
    } else {
      surface.transparent = transparent
    }
    return GPUSurfaceTarget(handle: surface, presentMode: presentMode, transparent: transparent)
  }

  package func acceptsSurface(_ handle: any GPUSurfaceHandle) -> Bool {
    guard let owned = handle as? OwnedWebGPUSurface else { return false }
    return owned.context === context
  }

  package func presentSurface(
    _ handle: any GPUSurfaceHandle,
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
    guard let owned = handle as? OwnedWebGPUSurface, owned.context === context else {
      throw .surfaceError("GPUSurfaceTarget does not match the active WebGPU backend")
    }
    return try owned.presentFrame(
      renderer: self,
      clearColor: clearColor,
      globals: globals,
      instances: instances,
      layerPlan: layerPlan,
      retainedLayerIDs: retainedLayerIDs,
      keptDraw: keptDraw,
      variant: variant,
      pinnedEnabled: pinnedEnabled,
      effectPayloads: effectPayloads
    )
  }
}

/// Resolves the concrete hardware renderer according to `GPUBackendPreference` and `searchPaths`.
internal enum GPURendererFactory {
  static func tryInitialize(
    searchPaths: [String],
    preference: GPUBackendPreference
  ) -> (any GPUHardwareRenderer)? {
    switch preference {
    case .reference:
      return nil
    case .wgpu:
      return Self.tryInitializeWebGPU(searchPaths: searchPaths)
    case .metal:
      return Self.tryInitializeMetal()
    case .automatic:
      if searchPaths.contains(where: { !$0.isEmpty }) {
        return Self.tryInitializeWebGPU(searchPaths: searchPaths)
      }
      if let metal = Self.tryInitializeMetal() {
        return metal
      }
      return Self.tryInitializeWebGPU(searchPaths: [])
    }
  }

  static func initializeRequired(
    searchPaths: [String],
    preference: GPUBackendPreference
  ) throws(SerenaGPUError) -> any GPUHardwareRenderer {
    switch preference {
    case .reference:
      throw .hardwareUnavailable("SERENA_GPU_BACKEND=ref disabled hardware GPU")
    case .wgpu:
      return try Self.initializeWebGPU(searchPaths: searchPaths)
    case .metal:
      return try Self.initializeMetal()
    case .automatic:
      if searchPaths.contains(where: { !$0.isEmpty }) {
        return try Self.initializeWebGPU(searchPaths: searchPaths)
      }
      #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
        if MetalContext.isSupported {
          do {
            return try Self.initializeMetal()
          } catch let metalError {
            if let wgpu = Self.tryInitializeWebGPU(searchPaths: []) {
              return wgpu
            }
            throw metalError
          }
        }
      #endif
      return try Self.initializeWebGPU(searchPaths: [])
    }
  }

  private static func tryInitializeWebGPU(searchPaths: [String]) -> WebGPURenderer? {
    guard let loaded = WebGPUDynamicLoader.open(searchPaths: searchPaths) else { return nil }
    guard let ctx = try? WebGPUContext(library: loaded) else { return nil }
    return try? WebGPURenderer(context: ctx)
  }

  private static func initializeWebGPU(
    searchPaths: [String]
  ) throws(SerenaGPUError) -> WebGPURenderer {
    guard let loaded = WebGPUDynamicLoader.open(searchPaths: searchPaths) else {
      throw .hardwareUnavailable("No compatible libwgpu_native shared library found")
    }
    let ctx = try WebGPUContext(library: loaded)
    return try WebGPURenderer(context: ctx)
  }

  private static func tryInitializeMetal() -> (any GPUHardwareRenderer)? {
    #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
      guard MetalContext.isSupported else { return nil }
      return try? MetalRenderer()
    #else
      return nil
    #endif
  }

  private static func initializeMetal() throws(SerenaGPUError) -> any GPUHardwareRenderer {
    #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
      guard MetalContext.isSupported else {
        throw .hardwareUnavailable("Native Apple Metal device is unavailable on this host")
      }
      return try MetalRenderer()
    #else
      throw .hardwareUnavailable(
        "SerenaMetal backend is not enabled in this build (requires SerenaMetal trait)"
      )
    #endif
  }
}
