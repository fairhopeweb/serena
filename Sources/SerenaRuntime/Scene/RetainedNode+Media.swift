public import SerenaCore
public import SerenaImage
public import SerenaRender

/// Aspect-ratio scaling policy for rendering a `NodeImage` inside its node bounds.
@frozen
public enum ImageContentMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case fit
  case fill
  case stretch
}

/// Declarative RGBA8 image payload attached to a `NodeVisual` for GPU atlas packing and rendering.
public struct NodeImage: Sendable, Equatable {
  public var key: ImageKey
  public var framebuffer: RGBA8Framebuffer
  public var contentMode: ImageContentMode
  public var tint: Color?
  public var nearest: Bool

  public init(
    key: ImageKey,
    framebuffer: RGBA8Framebuffer,
    contentMode: ImageContentMode = .fit,
    tint: Color? = nil,
    nearest: Bool = false
  ) {
    self.key = key
    self.framebuffer = framebuffer
    self.contentMode = contentMode
    self.tint = tint
    self.nearest = nearest
  }
}

/// Atlas-resolved image placement transferred inside `PresentedNodePayload` to `@RenderActor`.
@frozen
package struct ResolvedNodeImage: BitwiseCopyable, Sendable, Equatable {
  package let pageIndex: Int
  /// Normalized atlas UV coordinates `[u0, v0, u1, v1]` in `[0, 1]`.
  package let uvRect: SIMD4<Float>
  /// Exact atlas texel origin `[x, y]` within `pageIndex`.
  package let atlasOriginX: Int
  package let atlasOriginY: Int
  package let imageWidth: Int
  package let imageHeight: Int
  package let contentMode: ImageContentMode
  package let tint: Color?
  package let nearest: Bool

  package init(
    pageIndex: Int,
    uvRect: SIMD4<Float>,
    atlasOriginX: Int? = nil,
    atlasOriginY: Int? = nil,
    imageWidth: Int,
    imageHeight: Int,
    contentMode: ImageContentMode = .fit,
    tint: Color? = nil,
    nearest: Bool = false
  ) {
    let safeW = max(imageWidth, 0)
    let safeH = max(imageHeight, 0)
    self.pageIndex = pageIndex
    self.uvRect = uvRect
    self.imageWidth = safeW
    self.imageHeight = safeH
    self.atlasOriginX =
      atlasOriginX
      ?? Self.derivedTexelOrigin(uv0: uvRect.x, uv1: uvRect.z, dimension: safeW)
    self.atlasOriginY =
      atlasOriginY
      ?? Self.derivedTexelOrigin(uv0: uvRect.y, uv1: uvRect.w, dimension: safeH)
    self.contentMode = contentMode
    self.tint = tint
    self.nearest = nearest
  }

  private static func derivedTexelOrigin(uv0: Float, uv1: Float, dimension: Int) -> Int {
    guard dimension > 0 && uv0.isFinite && uv1.isFinite else {
      return 0
    }
    let span = uv1 - uv0
    guard span > 1e-6 else {
      return 0
    }
    let origin = (uv0 / span) * Float(dimension)
    guard origin.isFinite && origin >= 0.0 else {
      return 0
    }
    return Int(min(origin.rounded(), Float(1_073_741_824)))
  }
}
