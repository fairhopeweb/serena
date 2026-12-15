package import SerenaCore
package import SerenaRender

extension MetalRenderer: GPUHardwareRenderer {
  package var adapterInfo: WebGPUAdapterInfo {
    context.adapterInfo
  }

  package var failedCustomEffectCount: Int {
    failedCustomEffectKeys.count
  }

  package func validateAllWGSLShaders() throws(SerenaGPUError) -> [String] {
    try validateAllShaders()
  }

  package func createSurfaceTarget(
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
    let surface = try MetalSurface(
      renderer: self,
      layerHandle: handle,
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: transparent
    )
    if defaultPresentsWithTransaction {
      surface.setPresentsWithTransaction(true)
    }
    return GPUSurfaceTarget(handle: surface, presentMode: presentMode, transparent: transparent)
  }

  package func acceptsSurface(_ handle: any GPUSurfaceHandle) -> Bool {
    guard let surface = handle as? MetalSurface else { return false }
    return surface.submissions === submissions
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
    effects: EffectFrame
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    guard let surface = handle as? MetalSurface else {
      throw .surfaceError("GPUSurfaceTarget does not match the active Metal backend")
    }
    return try surface.presentFrame(
      renderer: self,
      clearColor: clearColor,
      globals: globals,
      instances: instances,
      layerPlan: layerPlan,
      retainedLayerIDs: retainedLayerIDs,
      keptDraw: keptDraw,
      variant: variant,
      pinnedEnabled: pinnedEnabled,
      effects: effects
    )
  }

  package func setPresentsWithTransaction(_ enabled: Bool) {
    defaultPresentsWithTransaction = enabled
  }

  package func setPresentsWithTransaction(_ enabled: Bool, on handle: any GPUSurfaceHandle) {
    guard let surface = handle as? MetalSurface, surface.submissions === submissions else { return }
    defaultPresentsWithTransaction = enabled
    surface.setPresentsWithTransaction(enabled)
  }
}
