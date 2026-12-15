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
  package var externalImages: [ExternalTextureID: RGBA8Framebuffer] = [:]

  private var hardwareSRGB: Set<ExternalTextureID> = []
  package var effectArena: EffectArenaSnapshot?

  /// Snapshot at most once per ID before dispatching any software raster worker.
  package mutating func resolveExternalImages(_ instances: [GPUInstance]) {
    var visited: Set<ExternalTextureID> = []
    func resolve(_ id: ExternalTextureID) {
      guard visited.insert(id).inserted else { return }
      let source = ExternalTextureRegistry.shared.texture(id)
      externalImages[id] = source?.fallbackFrame()
      if source?.descriptor.pixelFormat.hardwareSRGB == true { hardwareSRGB.insert(id) }
    }
    for instance in instances {
      if let id = instance.externalTextureID {
        resolve(id)
      } else if instance.params.y == PrimitiveKind.effect.shaderValue,
        let slot = instance.effectSlot(count: effectPayloads.count)
      {
        if let id = effectPayloads[slot].auxiliary(0) { resolve(id) }
        if let id = effectPayloads[slot].auxiliary(1) { resolve(id) }
      }
    }
  }

  /// Match GPU filtering by decoding the four source texels before interpolation. Keep only
  /// the producer's RGBA8 snapshot, including when the texture is also an ordinary image.
  package func sampleAuxiliary(_ id: ExternalTextureID, uv: SIMD2<Float>) -> SIMD4<Float> {
    guard uv.x.isFinite, uv.y.isFinite, let image = externalImages[id],
      image.width > 0, image.height > 0
    else { return .zero }
    let x = min(max(uv.x, 0), 1) * Float(image.width) - 0.5
    let y = min(max(uv.y, 0), 1) * Float(image.height) - 0.5
    let x0 = Int(x.rounded(.down))
    let y0 = Int(y.rounded(.down))
    let fx = x - Float(x0)
    let fy = y - Float(y0)
    let decode = hardwareSRGB.contains(id)
    func fetch(_ ix: Int, _ iy: Int) -> SIMD4<Float> {
      image.linearPixel(
        x: min(max(ix, 0), image.width - 1), y: min(max(iy, 0), image.height - 1),
        srgbDecode: decode)
    }
    let top = fetch(x0, y0) * (1 - fx) + fetch(x0 + 1, y0) * fx
    let bottom = fetch(x0, y0 + 1) * (1 - fx) + fetch(x0 + 1, y0 + 1) * fx
    return top * (1 - fy) + bottom * fy
  }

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
    effectRegistry: EffectRegistry? = nil,
    effectArena: EffectArenaSnapshot? = nil
  ) {
    self.images = images
    self.glyphPages = glyphPages
    self.outlineStore = outlineStore
    self.outlineEvaluator = outlineEvaluator
    self.effectPayloads = effectPayloads
    self.effectRegistry = effectRegistry
    self.effectArena = effectArena
  }
}
