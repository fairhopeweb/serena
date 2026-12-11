/// Backend-owned swapchain surface backing a `GPUSurfaceTarget` (implemented by `MetalSurface`
/// in `SerenaMetal` and `OwnedWebGPUSurface` in `SerenaGPU`).
package protocol GPUSurfaceHandle: AnyObject {
  var width: Int { get }
  var height: Int { get }
  var isConfigured: Bool { get }
  var transparent: Bool { get }
  var needsFreshPresent: Bool { get set }

  func configure(
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode,
    transparent: Bool
  ) throws(SerenaGPUError)
}

/// Owned, `~Copyable` live swapchain presentation target dispatching seamlessly to any concrete
/// GPU backend (`SerenaMetal` or `SerenaGPU` WebGPU).
public struct GPUSurfaceTarget: ~Copyable {
  package let handle: any GPUSurfaceHandle
  package private(set) var presentMode: SurfacePresentMode
  public private(set) var transparent: Bool

  package init(
    handle: any GPUSurfaceHandle,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool
  ) {
    self.handle = handle
    self.presentMode = presentMode
    self.transparent = transparent
  }

  public var width: Int { handle.width }
  public var height: Int { handle.height }
  public var isConfigured: Bool { handle.isConfigured }

  public mutating func configure(_ configuration: SurfaceConfiguration) throws(SerenaGPUError) {
    try configure(
      width: configuration.width,
      height: configuration.height,
      presentMode: configuration.presentMode,
      transparent: configuration.transparent
    )
  }

  public mutating func configure(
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

  public mutating func resize(width: Int, height: Int) throws(SerenaGPUError) {
    try handle.configure(
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: transparent
    )
  }

  public mutating func renderAndPresent(
    using backend: any RenderPipelineBackend,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload] = []
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    try backend.present(
      to: self, globals: globals, instances: instances, effectPayloads: effectPayloads
    )
  }
}
