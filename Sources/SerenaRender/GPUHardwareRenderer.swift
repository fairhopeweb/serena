package import SerenaCore

/// Hardware rendering contract shared by native Apple `MetalRenderer` (`SerenaMetal`) and
/// `WebGPURenderer` (`SerenaGPU`).
package protocol GPUHardwareRenderer: AnyObject {
  var adapterInfo: WebGPUAdapterInfo { get }
  var gpuResourceOwnerID: UInt64 { get }
  func gpuInventory() -> GPUResourceInventory
  func trimGPUResources(keeping ids: Set<UInt64>, hidden: Bool)
  var validateSwapchainFrames: Bool { get set }
  var effectRegistry: EffectRegistry? { get set }
  var failedCustomEffectCount: Int { get }
  var lastSubmitTimings: GPUSubmitTimings { get set }

  func validateAllWGSLShaders() throws(SerenaGPUError) -> [String]
  func compileVariant(_ variant: ActiveUberVariant) throws(SerenaGPUError)
  func invalidateRetainedState()
  func isLayerTargetRendered(_ targetID: UInt64, size: SIMD2<Int>) -> Bool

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

  func acceptsSurface(_ handle: any GPUSurfaceHandle) -> Bool

  func presentSurface(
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
  ) throws(SerenaGPUError) -> SurfaceFrameStatus

  func setPresentsWithTransaction(_ enabled: Bool)
  func setPresentsWithTransaction(_ enabled: Bool, on handle: any GPUSurfaceHandle)
}

extension GPUHardwareRenderer {
  package func setPresentsWithTransaction(_: Bool) {}
  package func setPresentsWithTransaction(_: Bool, on _: any GPUSurfaceHandle) {}
}
