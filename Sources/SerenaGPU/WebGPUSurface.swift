internal import CWebGPU
public import SerenaRender

#if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
  internal import SerenaMetal
#endif

/// Opaque, `Sendable`, `CWebGPU`-free handle wrapping a native OS window or layer pointer.
@frozen
@safe
public struct NativeSurfaceHandle: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let bitPattern: UInt

  @inlinable
  public init(bitPattern: UInt) {
    self.bitPattern = bitPattern
  }

  @unsafe
  public init(_ pointer: UnsafeMutableRawPointer) {
    self.bitPattern = UInt(bitPattern: pointer)
  }

  public var isNull: Bool { bitPattern == 0 }

  internal var rawPointer: UnsafeMutableRawPointer? {
    unsafe UnsafeMutableRawPointer(bitPattern: bitPattern)
  }
}

/// Cross-platform native surface descriptor for attaching `GPUSurfaceTarget` to a live window
/// without exposing `CWebGPU` types or legacy Apple frameworks.
public enum NativeSurfaceDescriptor: Sendable, Equatable, Hashable {
  /// macOS / iOS `CAMetalLayer` pointer (extracted via SDL3 `SDL_Metal_GetLayer`).
  case metalLayer(NativeSurfaceHandle)
  /// Linux Wayland `(wl_display*, wl_surface*)`.
  case wayland(display: NativeSurfaceHandle, surface: NativeSurfaceHandle)
  /// Linux X11 Xlib `(Display*, Window)`.
  case xlib(display: NativeSurfaceHandle, window: UInt64)
  /// Linux X11 XCB `(xcb_connection_t*, xcb_window_t)`.
  case xcb(connection: NativeSurfaceHandle, window: UInt32)
  /// Windows Win32 `(HINSTANCE, HWND)`.
  case win32(hinstance: NativeSurfaceHandle, hwnd: NativeSurfaceHandle)
  /// Android `ANativeWindow*`.
  case androidNativeWindow(NativeSurfaceHandle)
}

/// Swapchain presentation pacing mode.
@frozen
public enum SurfacePresentMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case fifo = 0
  case fifoRelaxed = 1
  case immediate = 2
  case mailbox = 3
}

/// Result of attempting to render and present one frame onto a live `GPUSurfaceTarget`.
@frozen
public enum SurfaceFrameStatus: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case presented = 0
  case suboptimalPresented = 1
  case skippedOccluded = 2
  case needsReconfigure = 3
}

/// Internal `@safe` owner of a live `WGPUSurface` handle and its active configuration.
@safe
internal final class OwnedWebGPUSurface: @unchecked Sendable {
  let context: WebGPUContext
  let surface: SurfaceHandle
  var configuredFormat: WGPUTextureFormat
  var configuredAlphaMode: WGPUCompositeAlphaMode
  var configuredPresentMode: WGPUPresentMode
  var width: Int
  var height: Int
  var isConfigured: Bool
  var needsFreshPresent: Bool

  init(
    context: WebGPUContext,
    descriptor: NativeSurfaceDescriptor
  ) throws(SerenaGPUError) {
    let created = Self.createRawSurface(context: context, descriptor: descriptor)
    guard let created else {
      throw .surfaceError("wgpuInstanceCreateSurface returned null for native surface descriptor")
    }
    self.context = context
    self.surface = created
    self.configuredFormat = WGPUTextureFormat_BGRA8UnormSrgb
    self.configuredAlphaMode = WGPUCompositeAlphaMode_Auto
    self.configuredPresentMode = WGPUPresentMode_Fifo
    self.width = 0
    self.height = 0
    self.isConfigured = false
    self.needsFreshPresent = true
  }

  deinit {
    withExtendedLifetime(context.libraryBox) {
      if isConfigured {
        unsafe context.procs.surfaceUnconfigure(surface.opaque)
      }
      unsafe context.procs.surfaceRelease(surface.opaque)
    }
  }

  internal static func validateDimensions(
    width: Int,
    height: Int,
    maxDim: Int
  ) throws(SerenaGPUError) {
    guard width >= 1 && height >= 1 && width <= maxDim && height <= maxDim else {
      throw .surfaceError(
        "Surface dimensions out of bounds: \(width)x\(height) (valid 1...\(maxDim))")
    }
  }

  func configure(
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode
  ) throws(SerenaGPUError) {
    try Self.validateDimensions(width: width, height: height, maxDim: context.maxTextureDimension2D)
    let chosen = chooseCapabilities(requestedPresentMode: presentMode)
    context.pushValidationScope()
    withExtendedLifetime(context.libraryBox) {
      var config = unsafe WGPUSurfaceConfiguration(
        nextInChain: nil,
        device: context.device.opaque,
        format: chosen.format,
        usage: WGPUTextureUsage_RenderAttachment,
        width: UInt32(width),
        height: UInt32(height),
        viewFormatCount: 0,
        viewFormats: nil,
        alphaMode: chosen.alphaMode,
        presentMode: chosen.presentMode
      )
      unsafe context.procs.surfaceConfigure(surface.opaque, &config)
    }
    if let err = context.popValidationScope() {
      throw .surfaceError("wgpuSurfaceConfigure validation failed: \(err)")
    }
    self.configuredFormat = chosen.format
    self.configuredAlphaMode = chosen.alphaMode
    self.configuredPresentMode = chosen.presentMode
    self.width = width
    self.height = height
    self.isConfigured = true
    self.needsFreshPresent = true
  }

  private enum AcquiredSurfaceTexture {
    case ready(texture: TextureHandle, suboptimal: Bool)
    case skippedOccluded
    case needsReconfigure
  }

  private func acquireSurfaceTexture() throws(SerenaGPUError) -> AcquiredSurfaceTexture {
    let (status, texHandle): (WGPUSurfaceGetCurrentTextureStatus, TextureHandle?) =
      withExtendedLifetime(context.libraryBox) {
        var surfTex = unsafe WGPUSurfaceTexture(
          nextInChain: nil, texture: nil, status: WGPUSurfaceGetCurrentTextureStatus_Error
        )
        unsafe context.procs.surfaceGetCurrentTexture(surface.opaque, &surfTex)
        let handle = unsafe surfTex.texture.map { unsafe TextureHandle($0) }
        return (unsafe surfTex.status, handle)
      }
    func releaseIfPresent() {
      if let texHandle {
        withExtendedLifetime(context.libraryBox) {
          unsafe context.procs.textureRelease(texHandle.opaque)
        }
      }
    }
    if status.rawValue == WGPUSurfaceGetCurrentTextureStatus_Occluded.rawValue
      || status == WGPUSurfaceGetCurrentTextureStatus_Timeout
    {
      releaseIfPresent()
      return .skippedOccluded
    }
    if status == WGPUSurfaceGetCurrentTextureStatus_Outdated
      || status == WGPUSurfaceGetCurrentTextureStatus_Lost
    {
      releaseIfPresent()
      return .needsReconfigure
    }
    guard
      let texture = texHandle,
      status == WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal
        || status == WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal
    else {
      releaseIfPresent()
      throw .surfaceError("wgpuSurfaceGetCurrentTexture failed (\(status.rawValue))")
    }
    return .ready(
      texture: texture, suboptimal: status == WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal)
  }

  func presentFrame(
    renderer: WebGPURenderer,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    retainedLayerIDs: Set<UInt64>,
    keptDraw: KeptDraw,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    guard isConfigured && width > 0 && height > 0 else {
      return .needsReconfigure
    }
    let texture: TextureHandle
    let suboptimal: Bool
    switch try acquireSurfaceTexture() {
    case .ready(let tex, let isSuboptimal):
      texture = tex
      suboptimal = isSuboptimal
    case .skippedOccluded:
      return .skippedOccluded
    case .needsReconfigure:
      return .needsReconfigure
    }
    defer {
      withExtendedLifetime(context.libraryBox) {
        unsafe context.procs.textureRelease(texture.opaque)
      }
    }
    let view: TextureViewHandle? = withExtendedLifetime(context.libraryBox) {
      guard let raw = unsafe context.procs.textureCreateView(texture.opaque, nil) else {
        return nil
      }
      return unsafe TextureViewHandle(raw)
    }
    guard let view else {
      throw .surfaceError("Failed to create swapchain WGPUTextureView")
    }
    defer {
      withExtendedLifetime(context.libraryBox) {
        unsafe context.procs.textureViewRelease(view.opaque)
      }
    }
    try renderer.renderToTextureView(
      destinationView: view, destinationFormat: configuredFormat, width: width, height: height,
      clearColor: clearColor, globals: globals, instances: instances, layerPlan: layerPlan,
      retainedLayerIDs: retainedLayerIDs, keptDraw: keptDraw, variant: variant,
      pinnedEnabled: pinnedEnabled
    )
    let presentStatus = withExtendedLifetime(context.libraryBox) {
      unsafe context.procs.surfacePresent(surface.opaque)
    }
    guard presentStatus == WGPUStatus_Success else {
      throw .surfaceError("wgpuSurfacePresent failed (\(presentStatus.rawValue))")
    }
    return suboptimal ? .suboptimalPresented : .presented
  }

  private func chooseCapabilities(
    requestedPresentMode: SurfacePresentMode
  ) -> (
    format: WGPUTextureFormat, alphaMode: WGPUCompositeAlphaMode, presentMode: WGPUPresentMode
  ) {
    withExtendedLifetime(context.libraryBox) {
      var caps = unsafe WGPUSurfaceCapabilities()
      guard
        unsafe context.procs.surfaceGetCapabilities(
          surface.opaque, context.adapter.opaque, &caps) == WGPUStatus_Success
      else {
        return (
          WGPUTextureFormat_BGRA8UnormSrgb, WGPUCompositeAlphaMode_Auto, WGPUPresentMode_Fifo
        )
      }
      defer { unsafe context.procs.surfaceCapabilitiesFreeMembers(caps) }
      var format = WGPUTextureFormat_BGRA8UnormSrgb
      let fmtCount = unsafe caps.formatCount
      if let fmtPtr = unsafe caps.formats, fmtCount > 0 {
        let fmts = unsafe UnsafeBufferPointer(start: fmtPtr, count: fmtCount)
        if let srgb = unsafe fmts.first(where: {
          $0 == WGPUTextureFormat_BGRA8UnormSrgb || $0 == WGPUTextureFormat_RGBA8UnormSrgb
        }) {
          format = srgb
        } else {
          format = unsafe fmts[0]
        }
      }
      let wanted = Self.toWGPUPresentMode(requestedPresentMode)
      var mode = WGPUPresentMode_Fifo
      let modeCount = unsafe caps.presentModeCount
      if let modePtr = unsafe caps.presentModes, modeCount > 0 {
        let modes = unsafe UnsafeBufferPointer(start: modePtr, count: modeCount)
        if unsafe modes.contains(wanted) { mode = wanted }
      }
      var alpha = WGPUCompositeAlphaMode_Auto
      let alphaCount = unsafe caps.alphaModeCount
      if let alphaPtr = unsafe caps.alphaModes, alphaCount > 0 {
        alpha = unsafe alphaPtr[0]
      }
      return (format, alpha, mode)
    }
  }

  private static func toWGPUPresentMode(_ mode: SurfacePresentMode) -> WGPUPresentMode {
    switch mode {
    case .fifo: return WGPUPresentMode_Fifo
    case .fifoRelaxed: return WGPUPresentMode_FifoRelaxed
    case .immediate: return WGPUPresentMode_Immediate
    case .mailbox: return WGPUPresentMode_Mailbox
    }
  }

  private static func createRawSurface(
    context: WebGPUContext,
    descriptor: NativeSurfaceDescriptor
  ) -> SurfaceHandle? {
    withExtendedLifetime(context.libraryBox) {
      unsafe WGPUStringBridge.withStringView("serena.surface") { labelView in
        switch descriptor {
        case .metalLayer(let layer):
          guard let ptr = unsafe layer.rawPointer else { return nil }
          var src = unsafe WGPUSurfaceSourceMetalLayer(
            chain: WGPUChainedStruct(next: nil, sType: WGPUSType_SurfaceSourceMetalLayer),
            layer: ptr
          )
          return unsafe Self.createSurfaceFromSource(
            context: context, source: &src, labelView: labelView)

        case .wayland(let display, let surface):
          guard let dPtr = unsafe display.rawPointer, let sPtr = unsafe surface.rawPointer else {
            return nil
          }
          var src = unsafe WGPUSurfaceSourceWaylandSurface(
            chain: WGPUChainedStruct(next: nil, sType: WGPUSType_SurfaceSourceWaylandSurface),
            display: dPtr,
            surface: sPtr
          )
          return unsafe Self.createSurfaceFromSource(
            context: context, source: &src, labelView: labelView)

        case .xlib(let display, let window):
          guard let dPtr = unsafe display.rawPointer else { return nil }
          var src = unsafe WGPUSurfaceSourceXlibWindow(
            chain: WGPUChainedStruct(next: nil, sType: WGPUSType_SurfaceSourceXlibWindow),
            display: dPtr,
            window: window
          )
          return unsafe Self.createSurfaceFromSource(
            context: context, source: &src, labelView: labelView)

        case .xcb(let connection, let window):
          guard let cPtr = unsafe connection.rawPointer else { return nil }
          var src = unsafe WGPUSurfaceSourceXCBWindow(
            chain: WGPUChainedStruct(next: nil, sType: WGPUSType_SurfaceSourceXCBWindow),
            connection: cPtr,
            window: window
          )
          return unsafe Self.createSurfaceFromSource(
            context: context, source: &src, labelView: labelView)

        case .win32(let hinstance, let hwnd):
          guard let hiPtr = unsafe hinstance.rawPointer, let hwPtr = unsafe hwnd.rawPointer else {
            return nil
          }
          var src = unsafe WGPUSurfaceSourceWindowsHWND(
            chain: WGPUChainedStruct(next: nil, sType: WGPUSType_SurfaceSourceWindowsHWND),
            hinstance: hiPtr,
            hwnd: hwPtr
          )
          return unsafe Self.createSurfaceFromSource(
            context: context, source: &src, labelView: labelView)

        case .androidNativeWindow(let window):
          guard let wPtr = unsafe window.rawPointer else { return nil }
          var src = unsafe WGPUSurfaceSourceAndroidNativeWindow(
            chain: WGPUChainedStruct(
              next: nil, sType: WGPUSType_SurfaceSourceAndroidNativeWindow),
            window: wPtr
          )
          return unsafe Self.createSurfaceFromSource(
            context: context, source: &src, labelView: labelView)
        }
      }
    }
  }

  private static func createSurfaceFromSource<Source>(
    context: WebGPUContext,
    source: inout Source,
    labelView: WGPUStringView
  ) -> SurfaceHandle? {
    withUnsafeMutablePointer(to: &source) { srcPtr in
      let chainPtr = unsafe UnsafeMutableRawPointer(srcPtr).assumingMemoryBound(
        to: WGPUChainedStruct.self)
      var desc = unsafe WGPUSurfaceDescriptor(nextInChain: chainPtr, label: labelView)
      guard let raw = unsafe context.procs.instanceCreateSurface(context.instance.opaque, &desc)
      else { return nil }
      return unsafe SurfaceHandle(raw)
    }
  }
}

/// Owned, `~Copyable` live swapchain presentation target (`CWebGPU`-free public surface hook for
/// `SerenaHost`, dispatching seamlessly to either WebGPU or native Apple Metal).
public struct GPUSurfaceTarget: ~Copyable {
  internal enum Storage: Sendable {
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
      presentMode: SurfacePresentMode
    ) throws(SerenaGPUError) {
      switch self {
      case .webgpu(let owned):
        try owned.configure(width: width, height: height, presentMode: presentMode)
      #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
        case .metal(let surface):
          do {
            try surface.configure(
              width: width,
              height: height,
              presentMode: MetalHardwareRenderer.toMetalPresentMode(presentMode)
            )
          } catch {
            throw MetalHardwareRenderer.translateError(error)
          }
      #endif
      }
    }
  }

  internal let storage: Storage
  internal private(set) var presentMode: SurfacePresentMode

  internal init(
    context: WebGPUContext,
    descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo
  ) throws(SerenaGPUError) {
    let surface = try OwnedWebGPUSurface(context: context, descriptor: descriptor)
    if width != 0 || height != 0 {
      try surface.configure(width: width, height: height, presentMode: presentMode)
    }
    self.storage = .webgpu(surface)
    self.presentMode = presentMode
  }

  #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
    internal init(
      metalSurface: MetalSurface,
      presentMode: SurfacePresentMode = .fifo
    ) {
      self.storage = .metal(metalSurface)
      self.presentMode = presentMode
    }
  #endif

  public var width: Int { storage.width }
  public var height: Int { storage.height }
  public var isConfigured: Bool { storage.isConfigured }

  public mutating func configure(
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo
  ) throws(SerenaGPUError) {
    try storage.configure(width: width, height: height, presentMode: presentMode)
    self.presentMode = presentMode
  }

  public mutating func resize(width: Int, height: Int) throws(SerenaGPUError) {
    try storage.configure(width: width, height: height, presentMode: presentMode)
  }

  public mutating func renderAndPresent(
    using backend: inout SerenaGPUBackend,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    try backend.presentToSurface(storage, globals: globals, instances: instances)
  }
}
