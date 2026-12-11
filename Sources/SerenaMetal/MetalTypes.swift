public import SerenaRender

/// Texture pixel formats supported by the native Apple Metal backend.
@frozen
public enum MetalPixelFormat: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable {
  case rgba16Float = 0
  case rgba8Unorm = 1
  case bgra8Unorm = 2
  case bgra8UnormSRGB = 3
  case r8Unorm = 4
  case rgba8UnormSRGB = 5
  case rgba32Uint = 6

  @inlinable
  public var bytesPerPixel: Int {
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
  public var isSRGB: Bool {
    self == .bgra8UnormSRGB || self == .rgba8UnormSRGB
  }
}

/// Render pipeline color blend modes supported by the native Apple Metal backend.
@frozen
public enum MetalBlendMode: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable {
  case sourceOver = 0
  case additive = 1
  case dualSourceLCD = 2
  case none = 3
  case dstIn = 4
}

/// Swapchain presentation color space applied to a host `CAMetalLayer`.
@frozen
public enum SurfaceColorSpace: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case srgb = 0
  case displayP3 = 1
  case extendedLinearSRGB = 2
}

/// HDR / Extended Dynamic Range metadata attached to a `CAMetalLayer`.
@frozen
public enum EDRMetadataMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case none = 0
  case hdr10 = 1
  case hlg = 2
}

/// Active display Extended Dynamic Range headroom (`>= 1.0`, `potential >= current`).
@frozen
public struct EDRHeadroomInfo: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let current: Float
  public let potential: Float

  @inlinable
  public init(current: Float, potential: Float) {
    let safeCurrent = (current.isFinite && current >= 1.0) ? current : 1.0
    let safePotential =
      (potential.isFinite && potential >= safeCurrent) ? potential : safeCurrent
    self.current = safeCurrent
    self.potential = safePotential
  }
}

/// Complete swapchain configuration applied to a `MetalSurface` / `CAMetalLayer`.
@frozen
public struct MetalSurfaceConfiguration: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var width: Int
  public var height: Int
  public var pixelFormat: MetalPixelFormat
  public var presentMode: SurfacePresentMode
  public var transparent: Bool
  public var colorSpace: SurfaceColorSpace
  public var enableEDR: Bool
  public var edrMetadata: EDRMetadataMode

  /// Resolved swapchain pixel format (automatically promoted to `.rgba16Float` for EDR or
  /// `.extendedLinearSRGB` color spaces).
  @inlinable
  public var effectivePixelFormat: MetalPixelFormat {
    (enableEDR || colorSpace == .extendedLinearSRGB) ? .rgba16Float : pixelFormat
  }

  /// Resolved swapchain color space (promoted to `.extendedLinearSRGB` whenever `enableEDR` is
  /// true so the `CAMetalLayer` matches the linear extended present-blit shader output).
  @inlinable
  public var effectiveColorSpace: SurfaceColorSpace {
    enableEDR ? .extendedLinearSRGB : colorSpace
  }

  @inlinable
  public init(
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
