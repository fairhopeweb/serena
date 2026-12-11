/// Tight dirty rectangle in texel coordinates tracking modified atlas pixels for incremental GPU
/// uploads (shared by R8 glyph atlases and RGBA8 image atlases).
@frozen
public struct AtlasDirtyRect: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var x: Int
  public var y: Int
  public var width: Int
  public var height: Int

  @inlinable
  public init(x: Int, y: Int, width: Int, height: Int) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  @inlinable public var maxX: Int { x + width }
  @inlinable public var maxY: Int { y + height }

  @inlinable
  public func union(_ other: Self) -> Self {
    let minX = min(x, other.x)
    let minY = min(y, other.y)
    let hiX = max(maxX, other.maxX)
    let hiY = max(maxY, other.maxY)
    return Self(x: minX, y: minY, width: hiX - minX, height: hiY - minY)
  }
}

/// R8 single-channel coverage atlas page for `PrimitiveKind.glyph`.
public struct GlyphPage: Sendable, Equatable {
  public let width: Int
  public let height: Int
  public var bytes: [UInt8]

  public init(width: Int, height: Int, bytes: [UInt8]) {
    precondition(width >= 0 && height >= 0, "GlyphPage dimensions must be non-negative")
    precondition(bytes.count == width * height, "GlyphPage expects width * height R8 bytes")
    self.width = width
    self.height = height
    self.bytes = bytes
  }

  @inlinable
  public func sample(x: Int, y: Int) -> UInt8 {
    guard x >= 0 && x < width && y >= 0 && y < height else { return 0 }
    return bytes[y * width + x]
  }
}

/// Immutable atlas resources referenced by renderers during frame evaluation.
public struct AtlasResources: Sendable {
  public var images: [RGBA8Framebuffer]
  public var glyphPages: [GlyphPage]
  public var outlineStore: WindfoilOutlineStore?
  public var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)?
  public var effectPayloads: [GPUEffectPayload]
  public var effectRegistry: EffectRegistry?

  public init(
    images: [RGBA8Framebuffer] = [],
    glyphPages: [GlyphPage] = [],
    outlineStore: WindfoilOutlineStore? = nil,
    outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)? = nil,
    effectPayloads: [GPUEffectPayload] = [],
    effectRegistry: EffectRegistry? = nil
  ) {
    self.images = images
    self.glyphPages = glyphPages
    self.outlineStore = outlineStore
    self.outlineEvaluator = outlineEvaluator
    self.effectPayloads = effectPayloads
    self.effectRegistry = effectRegistry
  }
}
