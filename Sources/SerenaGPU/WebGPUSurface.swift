internal import CWebGPU
internal import SerenaRender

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

/// Portable swapchain alpha compositing mode negotiated with the OS compositor.
@frozen
public enum SurfaceCompositeAlphaMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case auto = 0
  case opaque = 1
  case preMultiplied = 2
  case postMultiplied = 3
  case inherit = 4
}

/// Complete swapchain configuration applied when creating or reconfiguring a `GPUSurfaceTarget`.
@frozen
public struct SurfaceConfiguration: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var width: Int
  public var height: Int
  public var presentMode: SurfacePresentMode
  public var transparent: Bool

  @inlinable
  public init(
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false
  ) {
    self.width = width
    self.height = height
    self.presentMode = presentMode
    self.transparent = transparent
  }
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
internal final class OwnedWebGPUSurface {
  let context: WebGPUContext
  let surface: SurfaceHandle
  var configuredFormat: WGPUTextureFormat
  var configuredAlphaMode: WGPUCompositeAlphaMode
  var configuredPresentMode: WGPUPresentMode
  var transparent: Bool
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
    self.transparent = false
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
    presentMode: SurfacePresentMode,
    transparent: Bool = false
  ) throws(SerenaGPUError) {
    try Self.validateDimensions(width: width, height: height, maxDim: context.maxTextureDimension2D)
    let chosen = chooseCapabilities(requestedPresentMode: presentMode, transparent: transparent)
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
    self.transparent = transparent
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
    pinnedEnabled: Bool,
    effectPayloads: [GPUEffectPayload] = []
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
    let effectiveClear = Self.effectiveClearColor(clearColor, transparent: transparent)
    try renderer.renderToTextureView(
      destinationView: view, destinationFormat: configuredFormat, width: width, height: height,
      clearColor: effectiveClear, globals: globals, instances: instances, layerPlan: layerPlan,
      retainedLayerIDs: retainedLayerIDs, keptDraw: keptDraw, variant: variant,
      pinnedEnabled: pinnedEnabled, effectPayloads: effectPayloads
    )
    let presentStatus = withExtendedLifetime(context.libraryBox) {
      unsafe context.procs.surfacePresent(surface.opaque)
    }
    guard presentStatus == WGPUStatus_Success else {
      throw .surfaceError("wgpuSurfacePresent failed (\(presentStatus.rawValue))")
    }
    return suboptimal ? .suboptimalPresented : .presented
  }
}

extension OwnedWebGPUSurface {
  /// Sanitizes `clearColor` for transparent premultiplied swapchains, matching `MetalSurface`.
  package static func effectiveClearColor(
    _ clearColor: SIMD4<Float>,
    transparent: Bool
  ) -> SIMD4<Float> {
    let sx = clearColor.x.isFinite ? clearColor.x : 0.0
    let sy = clearColor.y.isFinite ? clearColor.y : 0.0
    let sz = clearColor.z.isFinite ? clearColor.z : 0.0
    let sw = clearColor.w.isFinite ? clearColor.w : 0.0
    guard transparent else { return SIMD4(sx, sy, sz, sw) }
    let alpha = min(max(sw, 0.0), 1.0)
    if alpha <= 0.0 { return .zero }
    return SIMD4(
      min(max(sx, 0.0), alpha), min(max(sy, 0.0), alpha), min(max(sz, 0.0), alpha), alpha)
  }

  /// Pure capability selector choosing format, alpha compositing mode, and present mode.
  internal static func chooseSurfaceFormatAndMode(
    formats: [WGPUTextureFormat],
    alphaModes: [WGPUCompositeAlphaMode],
    presentModes: [WGPUPresentMode],
    requestedPresentMode: SurfacePresentMode,
    transparent: Bool
  ) -> (
    format: WGPUTextureFormat,
    alphaMode: WGPUCompositeAlphaMode,
    presentMode: WGPUPresentMode
  ) {
    var format = WGPUTextureFormat_BGRA8UnormSrgb
    if !formats.isEmpty {
      if let srgb = formats.first(where: {
        $0 == WGPUTextureFormat_BGRA8UnormSrgb || $0 == WGPUTextureFormat_RGBA8UnormSrgb
      }) {
        format = srgb
      } else {
        format = formats[0]
      }
    }
    let wanted = Self.toWGPUPresentMode(requestedPresentMode)
    let mode: WGPUPresentMode = presentModes.contains(wanted) ? wanted : WGPUPresentMode_Fifo
    let alpha = Self.chooseAlphaMode(from: alphaModes, transparent: transparent)
    return (format, alpha, mode)
  }

  internal static func chooseAlphaMode(
    from alphaModes: [WGPUCompositeAlphaMode],
    transparent: Bool
  ) -> WGPUCompositeAlphaMode {
    if transparent {
      if alphaModes.contains(WGPUCompositeAlphaMode_Premultiplied) {
        return WGPUCompositeAlphaMode_Premultiplied
      }
      if alphaModes.contains(WGPUCompositeAlphaMode_Unpremultiplied) {
        return WGPUCompositeAlphaMode_Unpremultiplied
      }
      return WGPUCompositeAlphaMode_Auto
    }
    if alphaModes.contains(WGPUCompositeAlphaMode_Opaque) {
      return WGPUCompositeAlphaMode_Opaque
    }
    return alphaModes.first ?? WGPUCompositeAlphaMode_Auto
  }

  /// Portable `CWebGPU`-free alpha compositing selection helper used by unit tests and surface
  /// capability negotiation.
  package static func choosePortableAlphaMode(
    from available: [SurfaceCompositeAlphaMode],
    transparent: Bool
  ) -> SurfaceCompositeAlphaMode {
    let wgpuModes = available.map(Self.toWGPUAlphaMode)
    let selected = chooseAlphaMode(from: wgpuModes, transparent: transparent)
    return Self.fromWGPUAlphaMode(selected)
  }

  internal static func toWGPUAlphaMode(_ mode: SurfaceCompositeAlphaMode) -> WGPUCompositeAlphaMode
  {
    switch mode {
    case .auto: return WGPUCompositeAlphaMode_Auto
    case .opaque: return WGPUCompositeAlphaMode_Opaque
    case .preMultiplied: return WGPUCompositeAlphaMode_Premultiplied
    case .postMultiplied: return WGPUCompositeAlphaMode_Unpremultiplied
    case .inherit: return WGPUCompositeAlphaMode_Inherit
    }
  }

  internal static func fromWGPUAlphaMode(
    _ mode: WGPUCompositeAlphaMode
  ) -> SurfaceCompositeAlphaMode {
    switch mode {
    case WGPUCompositeAlphaMode_Opaque: return .opaque
    case WGPUCompositeAlphaMode_Premultiplied: return .preMultiplied
    case WGPUCompositeAlphaMode_Unpremultiplied: return .postMultiplied
    case WGPUCompositeAlphaMode_Inherit: return .inherit
    default: return .auto
    }
  }

  private func chooseCapabilities(
    requestedPresentMode: SurfacePresentMode,
    transparent: Bool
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
      let formats: [WGPUTextureFormat]
      if let fmtPtr = unsafe caps.formats, unsafe caps.formatCount > 0 {
        formats = unsafe Array(UnsafeBufferPointer(start: fmtPtr, count: caps.formatCount))
      } else {
        formats = []
      }
      let presentModes: [WGPUPresentMode]
      if let modePtr = unsafe caps.presentModes, unsafe caps.presentModeCount > 0 {
        presentModes = unsafe Array(
          UnsafeBufferPointer(start: modePtr, count: caps.presentModeCount)
        )
      } else {
        presentModes = []
      }
      let alphaModes: [WGPUCompositeAlphaMode]
      if let alphaPtr = unsafe caps.alphaModes, unsafe caps.alphaModeCount > 0 {
        alphaModes = unsafe Array(UnsafeBufferPointer(start: alphaPtr, count: caps.alphaModeCount))
      } else {
        alphaModes = []
      }
      return Self.chooseSurfaceFormatAndMode(
        formats: formats,
        alphaModes: alphaModes,
        presentModes: presentModes,
        requestedPresentMode: requestedPresentMode,
        transparent: transparent
      )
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
