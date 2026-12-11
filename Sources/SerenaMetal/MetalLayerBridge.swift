internal import SerenaCore
internal import SerenaRender

#if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
  internal import Metal
  internal import QuartzCore
#endif

#if os(macOS) && canImport(CSerenaMacDesktop)
  internal import CSerenaMacDesktop
#endif

/// `@safe` wrapper isolating an immutable `CAMetalDrawable` reference.
@safe
internal struct MetalDrawableRef: @unchecked Sendable {
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    let raw: any CAMetalDrawable

    init(_ raw: any CAMetalDrawable) {
      self.raw = raw
    }
  #endif
}

/// `@safe` owned `CAMetalDrawable` released deterministically via Swift ARC.
@safe
internal final class MetalOwnedDrawable: Sendable {
  let drawable: MetalDrawableRef
  let width: Int
  let height: Int

  init(drawable: MetalDrawableRef, width: Int, height: Int) {
    self.drawable = drawable
    self.width = width
    self.height = height
  }
}

/// `@safe` bridge configuring and acquiring drawables from a host `CAMetalLayer`.
@safe
internal enum MetalLayerBridge {
  static func isSupportedDrawableFormat(_ format: MetalPixelFormat) -> Bool {
    format == .bgra8Unorm || format == .bgra8UnormSRGB || format == .rgba16Float
  }

  static func configure(
    context: MetalContext,
    layer: NativeSurfaceHandle,
    width: Int,
    height: Int,
    pixelFormat: MetalPixelFormat,
    presentMode: SurfacePresentMode,
    transparent: Bool = false,
    colorSpace: SurfaceColorSpace = .srgb,
    enableEDR: Bool = false,
    edrMetadata: EDRMetadataMode = .none
  ) throws(SerenaGPUError) {
    guard isSupportedDrawableFormat(pixelFormat) else {
      throw .surfaceError("Unsupported CAMetalLayer pixel format: \(pixelFormat)")
    }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard !layer.isNull else {
        throw .surfaceError("Cannot configure a null CAMetalLayer handle")
      }
      let maxDim = context.adapterInfo.maxTextureDimension2D
      guard width >= 1 && height >= 1 && width <= maxDim && height <= maxDim else {
        throw .surfaceError("Invalid CAMetalLayer dimensions: \(width)x\(height) (max \(maxDim))")
      }
      guard let caLayer = borrowMetalLayer(layer) else {
        throw .surfaceError("Cannot configure a null CAMetalLayer handle")
      }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      caLayer.device = context.device
      caLayer.pixelFormat = pixelFormat.mtlPixelFormat
      caLayer.framebufferOnly = true
      caLayer.isOpaque = !transparent
      caLayer.drawableSize = .init(width: Double(width), height: Double(height))
      #if os(macOS)
        caLayer.displaySyncEnabled = presentMode.displaySyncEnabled
      #endif
      CATransaction.commit()
      #if os(macOS) && canImport(CSerenaMacDesktop)
        if let rawPtr = unsafe layer.rawPointer {
          let applied = unsafe serena_mac_metal_configure_color_space(
            rawPtr,
            colorSpace.rawValue,
            enableEDR ? 1 : 0,
            edrMetadata.rawValue
          )
          if applied == 0 {
            throw .surfaceError("Failed to configure CAMetalLayer color space or EDR metadata")
          }
        }
      #else
        _ = (colorSpace, enableEDR, edrMetadata)
      #endif
    #else
      _ = (transparent, colorSpace, enableEDR, edrMetadata)
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  static func layerColorSpace(_ layer: NativeSurfaceHandle) -> SurfaceColorSpace? {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard let rawPtr = unsafe layer.rawPointer else { return nil }
      let raw = unsafe serena_mac_metal_layer_color_space(rawPtr)
      return SurfaceColorSpace(rawValue: raw)
    #else
      _ = layer
      return nil
    #endif
  }

  static func queryEDRHeadroom() -> EDRHeadroomInfo {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      var current: Float = 1.0
      var potential: Float = 1.0
      _ = unsafe serena_mac_screen_edr_headroom(&current, &potential)
      return EDRHeadroomInfo(current: current, potential: potential)
    #else
      return EDRHeadroomInfo(current: 1.0, potential: 1.0)
    #endif
  }

  static func setTransparent(_ transparent: Bool, on layer: NativeSurfaceHandle) {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard let caLayer = borrowMetalLayer(layer) else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      caLayer.isOpaque = !transparent
      CATransaction.commit()
      CATransaction.flush()
    #else
      _ = transparent
      _ = layer
    #endif
  }

  static func isLayerOpaque(_ layer: NativeSurfaceHandle) -> Bool? {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      return borrowMetalLayer(layer)?.isOpaque
    #else
      _ = layer
      return nil
    #endif
  }

  static func setPresentsWithTransaction(_ enabled: Bool, on layer: NativeSurfaceHandle) {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard let caLayer = borrowMetalLayer(layer) else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      caLayer.presentsWithTransaction = enabled
      CATransaction.commit()
      CATransaction.flush()
    #else
      _ = enabled
      _ = layer
    #endif
  }

  static func nextDrawable(from layer: NativeSurfaceHandle) -> MetalOwnedDrawable? {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard let caLayer = borrowMetalLayer(layer),
        let drawable = caLayer.nextDrawable()
      else {
        return nil
      }
      let tex = drawable.texture
      guard tex.width > 0 && tex.height > 0 else { return nil }
      return MetalOwnedDrawable(
        drawable: MetalDrawableRef(drawable),
        width: tex.width,
        height: tex.height
      )
    #else
      return nil
    #endif
  }

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    @safe
    private static func borrowMetalLayer(_ handle: NativeSurfaceHandle) -> CAMetalLayer? {
      guard !handle.isNull, let raw = unsafe handle.rawPointer else { return nil }
      return unsafe Unmanaged<CAMetalLayer>.fromOpaque(raw).takeUnretainedValue()
    }
  #endif
}
