internal import SerenaCore
internal import SerenaRender

#if SerenaMetal && canImport(Metal) && canImport(QuartzCore) && canImport(CoreGraphics)
  internal import CoreGraphics
  internal import Metal
  internal import QuartzCore
#endif

/// `@safe` wrapper isolating an immutable `CAMetalDrawable` reference.
@safe
internal struct MetalDrawableRef: @unchecked Sendable {
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore) && canImport(CoreGraphics)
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
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore) && canImport(CoreGraphics)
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
      let cgColorSpaceName = cgColorSpaceName(for: colorSpace, enableEDR: enableEDR)
      guard let cgColorSpace = CGColorSpace(name: cgColorSpaceName) else {
        throw .surfaceError("Failed to create CGColorSpace for \(colorSpace)")
      }
      let metadata = makeEDRMetadata(enableEDR: enableEDR, mode: edrMetadata)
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
      caLayer.colorspace = cgColorSpace
      caLayer.wantsExtendedDynamicRangeContent = enableEDR
      caLayer.edrMetadata = metadata
      CATransaction.commit()
    #else
      _ = (transparent, colorSpace, enableEDR, edrMetadata)
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  static func layerColorSpace(_ layer: NativeSurfaceHandle) -> SurfaceColorSpace? {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore) && canImport(CoreGraphics)
      guard let name = borrowMetalLayer(layer)?.colorspace?.name else { return nil }
      if name == CGColorSpace.extendedLinearDisplayP3 {
        return .extendedLinearDisplayP3
      }
      if name == CGColorSpace.extendedLinearSRGB {
        return .extendedLinearSRGB
      }
      if name == CGColorSpace.displayP3 {
        return .displayP3
      }
      if name == CGColorSpace.sRGB {
        return .srgb
      }
      return nil
    #else
      _ = layer
      return nil
    #endif
  }

  static func setTransparent(_ transparent: Bool, on layer: NativeSurfaceHandle) {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore) && canImport(CoreGraphics)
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
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore) && canImport(CoreGraphics)
      return borrowMetalLayer(layer)?.isOpaque
    #else
      _ = layer
      return nil
    #endif
  }

  static func setPresentsWithTransaction(_ enabled: Bool, on layer: NativeSurfaceHandle) {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore) && canImport(CoreGraphics)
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
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore) && canImport(CoreGraphics)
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

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore) && canImport(CoreGraphics)
    private static func cgColorSpaceName(
      for colorSpace: SurfaceColorSpace,
      enableEDR: Bool
    ) -> CFString {
      if enableEDR && !colorSpace.isExtendedLinear {
        return CGColorSpace.extendedLinearSRGB
      }
      switch colorSpace {
      case .srgb:
        return CGColorSpace.sRGB
      case .displayP3:
        return CGColorSpace.displayP3
      case .extendedLinearSRGB:
        return CGColorSpace.extendedLinearSRGB
      case .extendedLinearDisplayP3:
        return CGColorSpace.extendedLinearDisplayP3
      }
    }

    private static func makeEDRMetadata(
      enableEDR: Bool,
      mode: EDRMetadataMode
    ) -> CAEDRMetadata? {
      guard enableEDR else { return nil }
      switch mode {
      case .none:
        return nil
      case .hdr10:
        return CAEDRMetadata.hdr10(
          minLuminance: 0.005,
          maxLuminance: 1000.0,
          opticalOutputScale: 100.0
        )
      case .hlg:
        return CAEDRMetadata.hlg
      }
    }

    @safe
    private static func borrowMetalLayer(_ handle: NativeSurfaceHandle) -> CAMetalLayer? {
      guard !handle.isNull, let raw = unsafe handle.rawPointer else { return nil }
      return unsafe Unmanaged<CAMetalLayer>.fromOpaque(raw).takeUnretainedValue()
    }
  #endif
}
