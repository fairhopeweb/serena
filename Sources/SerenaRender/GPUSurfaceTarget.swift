/// Backend-owned swapchain surface backing a `GPUSurfaceTarget` (implemented by `MetalSurface`
/// in `SerenaMetal` and `OwnedWebGPUSurface` in `SerenaGPU`).
package protocol GPUSurfaceHandle: AnyObject {
  var width: Int { get }
  var height: Int { get }
  /// Pixel size used for a successful suboptimal presentation, which may differ during resize.
  var suboptimalPresentedSize: SIMD2<Int> { get }
  var isConfigured: Bool { get }
  var transparent: Bool { get }
  var lifecycle: SurfaceLifecycleMachine.State { get set }

  func setTransparent(_ enabled: Bool, presentMode: SurfacePresentMode) throws(SerenaGPUError)

  func configure(
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode,
    transparent: Bool
  ) throws(SerenaGPUError)
}

extension GPUSurfaceHandle {
  package func setTransparent(
    _ enabled: Bool, presentMode: SurfacePresentMode
  ) throws(SerenaGPUError) {
    try configure(width: width, height: height, presentMode: presentMode, transparent: enabled)
  }

  package var suboptimalPresentedSize: SIMD2<Int> { SIMD2(width, height) }

  /// Direct surface users and the backend share one commit point, including acquisition errors.
  package func withPresentation(
    renderer: some GPUHardwareRenderer,
    _ present: () throws(SerenaGPUError) -> SurfaceFrameStatus
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    do {
      let status: SurfaceFrameStatus = isConfigured ? try present() : .needsReconfigure
      lifecycle.send(.frame(status))
      if status == .skippedOccluded || status == .needsReconfigure {
        renderer.invalidateRetainedState()
        renderer.lastSubmitTimings = GPUSubmitTimings(wasSkipped: true)
      }
      return status
    } catch {
      lifecycle.send(.invalidate)
      renderer.invalidateRetainedState()
      renderer.lastSubmitTimings = .zero
      throw error
    }
  }
}

/// Owned, `~Copyable` live swapchain presentation target dispatching seamlessly to any concrete
/// GPU backend (`SerenaMetal` or `SerenaGPU` WebGPU).
package struct GPUSurfaceTarget: ~Copyable {
  package let handle: any GPUSurfaceHandle
  package private(set) var presentMode: SurfacePresentMode
  package private(set) var transparent: Bool

  package init(
    handle: any GPUSurfaceHandle,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool
  ) {
    self.handle = handle
    self.presentMode = presentMode
    self.transparent = transparent
  }

  package var width: Int { handle.width }
  package var height: Int { handle.height }
  package var isConfigured: Bool { handle.isConfigured }

  package mutating func configure(_ configuration: SurfaceConfiguration) throws(SerenaGPUError) {
    try configure(
      width: configuration.width,
      height: configuration.height,
      presentMode: configuration.presentMode,
      transparent: configuration.transparent
    )
  }

  package mutating func configure(
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool? = nil
  ) throws(SerenaGPUError) {
    let resolvedTransparent = transparent ?? self.transparent
    try handle.configure(
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: resolvedTransparent
    )
    self.presentMode = presentMode
    self.transparent = resolvedTransparent
  }

  package mutating func setTransparent(_ enabled: Bool) throws(SerenaGPUError) {
    guard transparent != enabled else { return }
    try handle.setTransparent(enabled, presentMode: presentMode)
    transparent = enabled
  }

  package mutating func resize(width: Int, height: Int) throws(SerenaGPUError) {
    try handle.configure(
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: transparent
    )
  }

  package mutating func renderAndPresent(
    using backend: any RenderPipelineBackend,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effects: EffectFrame = []
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    try backend.present(
      to: self, globals: globals, instances: instances, effects: effects
    )
  }
}
