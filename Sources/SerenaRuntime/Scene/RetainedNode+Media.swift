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
  internal var externalTextureID: ExternalTextureID?
  public var key: ImageKey
  public var framebuffer: RGBA8Framebuffer
  public var contentMode: ImageContentMode
  public var tint: Color?
  public var nearest: Bool

  package init(
    texture: ExternalTextureID, descriptor: ExternalTextureDescriptor,
    contentMode: ImageContentMode, nearest: Bool
  ) {
    self.init(
      key: ImageKey(
        lo: texture.rawValue, hi: 0x4558_5445_524e_414c,
        targetWidth: descriptor.width, targetHeight: descriptor.height),
      framebuffer: RGBA8Framebuffer(width: 0, height: 0),
      contentMode: contentMode, nearest: nearest)
    self.externalTextureID = texture
  }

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
  internal var externalTextureID: ExternalTextureID?
  private var externalImageFlags: UInt32 = 0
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

extension ResolvedNodeImage {
  package init?(texture: ExternalTextureID, contentMode: ImageContentMode, nearest: Bool) {
    guard let descriptor = ExternalTextureRegistry.shared.descriptor(for: texture) else {
      return nil
    }
    self.init(
      pageIndex: -2, atlasOriginX: 0, atlasOriginY: 0,
      imageWidth: descriptor.width, imageHeight: descriptor.height,
      contentMode: contentMode, nearest: nearest)
    externalTextureID = texture
    externalImageFlags = descriptor.imageFlags
  }

  package func emit(
    rectPx: SIMD4<Float>, radiiPx: SIMD4<Float>, clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>, opacity: Float, into instances: inout UniqueArray<GPUInstance>
  ) {
    guard let geom = SceneClipResolver.resolveImageGeometry(image: self, rectPx: rectPx) else {
      return
    }
    var quad = GPUInstance.image(
      rect: geom.rect, uv: geom.uv, pageIndex: pageIndex, radii: radiiPx, opacity: opacity,
      tint: tint, nearest: nearest, clip: clipPx, fade: clipFade)
    if let id = externalTextureID {
      quad.bindExternalTexture(id, flags: externalImageFlags)
    }
    instances.append(quad)
  }
}
