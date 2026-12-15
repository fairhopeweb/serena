package import SerenaRender

/// Texture pixel formats supported by the native Apple Metal backend.
@frozen
package enum MetalPixelFormat: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable {
  case rgba16Float = 0
  case rgba8Unorm = 1
  case bgra8Unorm = 2
  case bgra8UnormSRGB = 3
  case r8Unorm = 4
  case rgba8UnormSRGB = 5
  case rgba32Uint = 6

  @inlinable
  package var bytesPerPixel: Int {
    switch self {
    case .rgba16Float:
      return 8
    case .rgba8Unorm, .bgra8Unorm, .bgra8UnormSRGB, .rgba8UnormSRGB:
      return 4
    case .r8Unorm:
      return 1
    case .rgba32Uint:
      return 16
    }
  }

  @inlinable
  package var isSRGB: Bool {
    self == .bgra8UnormSRGB || self == .rgba8UnormSRGB
  }
}

/// Render pipeline color blend modes supported by the native Apple Metal backend.
@frozen
package enum MetalBlendMode: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable {
  case sourceOver = 0
  case additive = 1
  case dualSourceLCD = 2
  case none = 3
  case dstIn = 4
  case dstOut = 5
  case dstOver = 6
  case unitClamp = 7
}

/// Swapchain presentation color space applied to a host `CAMetalLayer`.
@frozen
package enum SurfaceColorSpace: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case srgb = 0
  case displayP3 = 1
  case extendedLinearSRGB = 2
  case extendedLinearDisplayP3 = 3

  @inlinable
  package var isExtendedLinear: Bool {
    self == .extendedLinearSRGB || self == .extendedLinearDisplayP3
  }
}

/// HDR / Extended Dynamic Range metadata attached to a `CAMetalLayer`.
@frozen
package enum EDRMetadataMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case none = 0
  case hdr10 = 1
  case hlg = 2
}

/// Complete swapchain configuration applied to a `MetalSurface` / `CAMetalLayer`.
@frozen
package struct MetalSurfaceConfiguration: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var width: Int
  package var height: Int
  package var pixelFormat: MetalPixelFormat
  package var presentMode: SurfacePresentMode
  package var transparent: Bool
  package var colorSpace: SurfaceColorSpace
  package var enableEDR: Bool
  package var edrMetadata: EDRMetadataMode

  /// Resolved swapchain pixel format (automatically promoted to `.rgba16Float` for EDR or
  /// extended linear color spaces).
  @inlinable
  package var effectivePixelFormat: MetalPixelFormat {
    (enableEDR || colorSpace.isExtendedLinear) ? .rgba16Float : pixelFormat
  }

  /// Resolved swapchain color space (non-extended color spaces are promoted to
  /// `.extendedLinearSRGB` whenever `enableEDR` is true so the `CAMetalLayer` matches the
  /// linear extended present-blit shader output).
  @inlinable
  package var effectiveColorSpace: SurfaceColorSpace {
    (enableEDR && !colorSpace.isExtendedLinear) ? .extendedLinearSRGB : colorSpace
  }

  @inlinable
  package init(
    width: Int,
    height: Int,
    pixelFormat: MetalPixelFormat = .bgra8Unorm,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false,
    colorSpace: SurfaceColorSpace = .srgb,
    enableEDR: Bool = false,
    edrMetadata: EDRMetadataMode = .none
  ) {
    self.width = width
    self.height = height
    self.pixelFormat = pixelFormat
    self.presentMode = presentMode
    self.transparent = transparent
    self.colorSpace = colorSpace
    self.enableEDR = enableEDR
    self.edrMetadata = edrMetadata
  }
}

/// Texture usage bitmask for Metal render targets and shader resources.
internal struct MetalTextureUsage: OptionSet, BitwiseCopyable, Sendable, Equatable {
  let rawValue: UInt32

  static let shaderRead = Self(rawValue: 1 << 0)
  static let renderTarget = Self(rawValue: 1 << 1)
  static let shaderWrite = Self(rawValue: 1 << 2)
}

/// Primitive topology for Metal draw calls.
internal enum MetalPrimitiveType: UInt32, BitwiseCopyable, Sendable, Equatable {
  case triangle = 0
  case triangleStrip = 1
}
