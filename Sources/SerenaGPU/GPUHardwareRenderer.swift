import SerenaRef
import SerenaRender

#if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
  internal import SerenaMetal
#endif

/// Internal hardware rendering contract shared by `WebGPURenderer` and `MetalHardwareRenderer`.
internal protocol GPUHardwareRenderer: AnyObject {
  var adapterInfo: WebGPUAdapterInfo { get }
  var validateSwapchainFrames: Bool { get set }
  var effectRegistry: EffectRegistry? { get set }
  var failedCustomEffectCount: Int { get }
  var lastSubmitTimings: GPUSubmitTimings { get }

  func validateAllWGSLShaders() throws(SerenaGPUError) -> [String]
  func compileVariant(_ variant: ActiveUberVariant) throws(SerenaGPUError)
  func invalidateRetainedState()

  func uploadOutlineStore(_ store: WindfoilOutlineStore?) throws(SerenaGPUError)
  func uploadPackedOutlineWords(_ words: [UInt32]) throws(SerenaGPUError)
  func uploadPackedOutlineSIMD4(_ texels: [SIMD4<UInt32>]) throws(SerenaGPUError)

  func uploadImage(_ image: RGBA8Framebuffer) throws(SerenaGPUError)
  func replaceImage(at index: Int, _ image: RGBA8Framebuffer) throws(SerenaGPUError)
  func appendDummyImage()
  func setDummyImage(at index: Int)
  func truncateImages(to count: Int)

  func uploadGlyphPage(_ page: GlyphPage) throws(SerenaGPUError)
  func replaceGlyphPage(at index: Int, _ page: GlyphPage) throws(SerenaGPUError)
  func appendDummyGlyphPage()
  func setDummyGlyphPage(at index: Int)
  func truncateGlyphPages(to count: Int)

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
  ) throws(SerenaGPUError) -> RGBA8Framebuffer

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
  ) throws(SerenaGPUError)

  func readbackLastOffscreenTarget() throws(SerenaGPUError) -> RGBA8Framebuffer?

  func createSurfaceTarget(
    descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode,
    transparent: Bool
  ) throws(SerenaGPUError) -> GPUSurfaceTarget

  func acceptsSurface(_ storage: GPUSurfaceTarget.Storage) -> Bool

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
  ) throws(SerenaGPUError) -> SurfaceFrameStatus

  func setPresentsWithTransaction(_ enabled: Bool)
  func setPresentsWithTransaction(_ enabled: Bool, on storage: GPUSurfaceTarget.Storage)
}

extension GPUHardwareRenderer {
  func setPresentsWithTransaction(_: Bool) {}
  func setPresentsWithTransaction(_: Bool, on _: GPUSurfaceTarget.Storage) {}
}

extension WebGPURenderer: GPUHardwareRenderer {
  var adapterInfo: WebGPUAdapterInfo { context.adapterInfo }

  func uploadOutlineStore(_ store: WindfoilOutlineStore?) throws(SerenaGPUError) {
    try resources.uploadOutlineStore(store)
  }

  func uploadPackedOutlineWords(_ words: [UInt32]) throws(SerenaGPUError) {
    try resources.uploadPackedOutlineWords(words)
  }

  func uploadPackedOutlineSIMD4(_ texels: [SIMD4<UInt32>]) throws(SerenaGPUError) {
    try resources.uploadPackedOutlineSIMD4(texels)
  }

  func uploadImage(_ image: RGBA8Framebuffer) throws(SerenaGPUError) {
    try resources.uploadImage(image)
  }

  func replaceImage(at index: Int, _ image: RGBA8Framebuffer) throws(SerenaGPUError) {
    try resources.replaceImage(at: index, image)
  }

  func appendDummyImage() {
    resources.appendDummyImage()
  }

  func setDummyImage(at index: Int) {
    resources.setDummyImage(at: index)
  }

  func truncateImages(to count: Int) {
    resources.truncateImages(to: count)
  }

  func uploadGlyphPage(_ page: GlyphPage) throws(SerenaGPUError) {
    try resources.uploadGlyphPage(page)
  }

  func replaceGlyphPage(at index: Int, _ page: GlyphPage) throws(SerenaGPUError) {
    try resources.replaceGlyphPage(at: index, page)
  }

  func appendDummyGlyphPage() {
    resources.appendDummyGlyphPage()
  }

  func setDummyGlyphPage(at index: Int) {
    resources.setDummyGlyphPage(at: index)
  }

  func truncateGlyphPages(to count: Int) {
    resources.truncateGlyphPages(to: count)
  }

  func createSurfaceTarget(
    descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode,
    transparent: Bool
  ) throws(SerenaGPUError) -> GPUSurfaceTarget {
    try GPUSurfaceTarget(
      context: context,
      descriptor: descriptor,
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: transparent
    )
  }

  func acceptsSurface(_ storage: GPUSurfaceTarget.Storage) -> Bool {
    if case .webgpu(let owned) = storage {
      return owned.context === context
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
    guard case .webgpu(let owned) = storage, owned.context === context else {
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
      return try? MetalHardwareRenderer()
    #else
      return nil
    #endif
  }

  private static func initializeMetal() throws(SerenaGPUError) -> any GPUHardwareRenderer {
    #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
      guard MetalContext.isSupported else {
        throw .hardwareUnavailable("Native Apple Metal device is unavailable on this host")
      }
      return try MetalHardwareRenderer()
    #else
      throw .hardwareUnavailable(
        "SerenaMetal backend is not enabled in this build (requires SerenaMetal trait)"
      )
    #endif
  }
}
