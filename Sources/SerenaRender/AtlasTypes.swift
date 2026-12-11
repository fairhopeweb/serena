/// Tight dirty rectangle in texel coordinates tracking modified atlas pixels for incremental GPU
/// uploads (shared by R8 glyph atlases and RGBA8 image atlases).
@frozen
package struct AtlasDirtyRect: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var x: Int
  package var y: Int
  package var width: Int
  package var height: Int

  @inlinable
  package init(x: Int, y: Int, width: Int, height: Int) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  @inlinable package var maxX: Int { x + width }
  @inlinable package var maxY: Int { y + height }

  @inlinable
  package func union(_ other: Self) -> Self {
    let minX = min(x, other.x)
    let minY = min(y, other.y)
    let hiX = max(maxX, other.maxX)
    let hiY = max(maxY, other.maxY)
    return Self(x: minX, y: minY, width: hiX - minX, height: hiY - minY)
  }
}

/// R8 single-channel coverage atlas page for `PrimitiveKind.glyph`.
package struct GlyphPage: Sendable, Equatable {
  package let width: Int
  package let height: Int
  package var bytes: [UInt8]

  package init(width: Int, height: Int, bytes: [UInt8]) {
    precondition(width >= 0 && height >= 0, "GlyphPage dimensions must be non-negative")
    precondition(bytes.count == width * height, "GlyphPage expects width * height R8 bytes")
    self.width = width
    self.height = height
    self.bytes = bytes
  }

  @inlinable
  package func sample(x: Int, y: Int) -> UInt8 {
    guard x >= 0 && x < width && y >= 0 && y < height else { return 0 }
    return bytes[y * width + x]
  }
}

/// Immutable atlas resources referenced by renderers during frame evaluation.
package struct AtlasResources: Sendable {
  package var images: [RGBA8Framebuffer]
  package var glyphPages: [GlyphPage]
  package var outlineStore: WindfoilOutlineStore?
  package var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)?
  package var effectPayloads: [GPUEffectPayload]
  package var effectRegistry: EffectRegistry?

  package init(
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
