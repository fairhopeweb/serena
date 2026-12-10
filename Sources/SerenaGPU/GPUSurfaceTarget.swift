internal import CWebGPU
public import SerenaRender

#if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
  internal import SerenaMetal
#endif

/// Owned, `~Copyable` live swapchain presentation target (`CWebGPU`-free public surface hook for
/// `SerenaHost`, dispatching seamlessly to either WebGPU or native Apple Metal).
public struct GPUSurfaceTarget: ~Copyable {
  internal enum Storage {
    case webgpu(OwnedWebGPUSurface)
    #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
      case metal(MetalSurface)
    #endif

    var width: Int {
      switch self {
      case .webgpu(let owned):
        return owned.width
      #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
        case .metal(let surface):
          return surface.width
      #endif
      }
    }

    var height: Int {
      switch self {
      case .webgpu(let owned):
        return owned.height
      #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
        case .metal(let surface):
          return surface.height
      #endif
      }
    }

    var isConfigured: Bool {
      switch self {
      case .webgpu(let owned):
        return owned.isConfigured
      #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
        case .metal(let surface):
          return surface.isConfigured
      #endif
      }
    }

    var transparent: Bool {
      switch self {
      case .webgpu(let owned):
        return owned.transparent
      #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
        case .metal(let surface):
          return surface.transparent
      #endif
      }
    }

    var needsFreshPresent: Bool {
      get {
        switch self {
        case .webgpu(let owned):
          return owned.needsFreshPresent
        #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
          case .metal(let surface):
            return surface.needsFreshPresent
        #endif
        }
      }
      nonmutating set {
        switch self {
        case .webgpu(let owned):
          owned.needsFreshPresent = newValue
        #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
          case .metal(let surface):
            surface.needsFreshPresent = newValue
        #endif
        }
      }
    }

    func configure(
      width: Int,
      height: Int,
      presentMode: SurfacePresentMode,
      transparent: Bool
    ) throws(SerenaGPUError) {
      switch self {
      case .webgpu(let owned):
        try owned.configure(
          width: width,
          height: height,
          presentMode: presentMode,
          transparent: transparent
        )
      #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
        case .metal(let surface):
          do {
            try surface.configure(
              width: width,
              height: height,
              presentMode: MetalHardwareRenderer.toMetalPresentMode(presentMode),
              transparent: transparent
            )
          } catch {
            throw MetalHardwareRenderer.translateError(error)
          }
      #endif
      }
    }
  }

  internal let storage: Storage
  package private(set) var presentMode: SurfacePresentMode
  public private(set) var transparent: Bool

  internal init(
    context: WebGPUContext,
    descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false
  ) throws(SerenaGPUError) {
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
    self.storage = .webgpu(surface)
    self.presentMode = presentMode
    self.transparent = transparent
  }

  #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
    internal init(
      metalSurface: MetalSurface,
      presentMode: SurfacePresentMode = .fifo
    ) {
      self.storage = .metal(metalSurface)
      self.presentMode = presentMode
      self.transparent = metalSurface.transparent
    }
  #endif

  public var width: Int { storage.width }
  public var height: Int { storage.height }
  public var isConfigured: Bool { storage.isConfigured }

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
    try storage.configure(
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: resolvedTransparent
    )
    self.presentMode = presentMode
    self.transparent = resolvedTransparent
  }

  public mutating func resize(width: Int, height: Int) throws(SerenaGPUError) {
    try storage.configure(
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: transparent
    )
  }

  public mutating func renderAndPresent(
    using backend: inout SerenaGPUBackend,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload] = []
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    try backend.presentToSurface(
      storage, globals: globals, instances: instances, effectPayloads: effectPayloads
    )
  }
}
