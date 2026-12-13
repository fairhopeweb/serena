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
    atlasOriginX: Int,
    atlasOriginY: Int,
    imageWidth: Int,
    imageHeight: Int,
    contentMode: ImageContentMode = .fit,
    tint: Color? = nil,
    nearest: Bool = false
  ) {
    self.pageIndex = pageIndex
    self.imageWidth = max(imageWidth, 0)
    self.imageHeight = max(imageHeight, 0)
    self.atlasOriginX = atlasOriginX
    self.atlasOriginY = atlasOriginY
    self.contentMode = contentMode
    self.tint = tint
    self.nearest = nearest
  }
}
