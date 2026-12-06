private import SerenaA11y
public import SerenaCore
public import SerenaImage
private import SerenaLayout
public import SerenaRef
public import SerenaRuntime

/// GPU-textured image view backed by `SerenaImage` decoding and `SerenaRuntime` atlas packing.
public struct Image: PrimitiveView, Equatable, ViewLowerable {
  public let key: ImageKey
  public let framebuffer: RGBA8Framebuffer
  public var contentMode: ImageContentMode
  public var tint: Color?
  public var nearest: Bool
  public let provenance: SourceProvenance

  /// Creates an image view directly from an `RGBA8Framebuffer`, deriving a content-addressed
  /// `ImageKey` automatically when `key` is omitted.
  public init(
    framebuffer: RGBA8Framebuffer,
    key: ImageKey? = nil,
    contentMode: ImageContentMode = .fit,
    tint: Color? = nil,
    nearest: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.framebuffer = framebuffer
    self.key =
      key
      ?? ImageKey.from(
        bytes: framebuffer.bytes,
        targetWidth: framebuffer.width,
        targetHeight: framebuffer.height
      )
    self.contentMode = contentMode
    self.tint = tint
    self.nearest = nearest
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Decodes PNG, baseline JPEG, lossless WebP, or vector SVG bytes via `SerenaImage.ImageDecoder`
  /// with a deterministic content-addressed `ImageKey`.
  public init?(
    encodedBytes: [UInt8],
    targetSize: (width: Int, height: Int)? = nil,
    contentMode: ImageContentMode = .fit,
    tint: Color? = nil,
    nearest: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    guard let decoded = try? ImageDecoder.decode(encodedBytes, targetSize: targetSize) else {
      return nil
    }
    let resolvedKey = ImageKey.from(
      bytes: encodedBytes,
      targetWidth: decoded.width,
      targetHeight: decoded.height
    )
    self.init(
      framebuffer: decoded,
      key: resolvedKey,
      contentMode: contentMode,
      tint: tint,
      nearest: nearest,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  /// Rasterizes inline SVG markup at `size × size` pixels via `SerenaImage.SVGRasterizer`.
  public init?(
    svgMarkup: String,
    size: Int,
    tint: Color? = nil,
    contentMode: ImageContentMode = .fit,
    nearest: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    guard size > 0 else {
      return nil
    }
    let bytes = Array(svgMarkup.utf8)
    guard
      let rasterized = try? SVGRasterizer.rasterize(
        bytes,
        targetSize: (width: size, height: size)
      )
    else {
      return nil
    }
    let resolvedKey = ImageKey.from(bytes: bytes, targetWidth: size, targetHeight: size)
    self.init(
      framebuffer: rasterized,
      key: resolvedKey,
      contentMode: contentMode,
      tint: tint,
      nearest: nearest,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  /// Configures how the image scales within its laid-out bounds (`.fit`, `.fill`, or `.stretch`).
  public func contentMode(_ mode: ImageContentMode) -> Image {
    var copy = self
    copy.contentMode = mode
    return copy
  }

  /// Applies an optional premultiplied tint color to the rendered image.
  public func tinted(_ color: Color?) -> Image {
    var copy = self
    copy.tint = color
    return copy
  }

  /// Selects nearest-neighbor sampling instead of bilinear filtering when scaling pixels.
  public func nearestSampling(_ enabled: Bool = true) -> Image {
    var copy = self
    copy.nearest = enabled
    return copy
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.role = .image

    let valid = Self.isValidFramebuffer(framebuffer)
    if valid {
      base.visual.image = NodeImage(
        key: key,
        framebuffer: framebuffer,
        contentMode: contentMode,
        tint: tint,
        nearest: nearest
      )
      let intrinsicW = Float(framebuffer.width)
      let intrinsicH = Float(framebuffer.height)
      let aspect = intrinsicW / intrinsicH
      let hasExplicitWidth =
        overlayPatch?.assigned.contains(.width) == true && overlayPatch?.layout.width != .auto
      let hasExplicitHeight =
        overlayPatch?.assigned.contains(.height) == true && overlayPatch?.layout.height != .auto
      if !hasExplicitWidth && !hasExplicitHeight {
        base.layout.width = .points(intrinsicW)
        base.layout.height = .points(intrinsicH)
      } else if hasExplicitWidth != hasExplicitHeight {
        base.layout.aspectRatio = aspect
      }
    }

    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    if valid && merged.layout.width == .auto && merged.layout.height == .auto {
      merged.layout.width = .points(Float(framebuffer.width))
      merged.layout.height = .points(Float(framebuffer.height))
    }
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: nil,
        provenance: provenance
      )
    ]
  }

  private static func isValidFramebuffer(_ fb: RGBA8Framebuffer) -> Bool {
    let w = fb.width
    let h = fb.height
    guard w > 0 && h > 0 else {
      return false
    }
    let (pixels, pOverflow) = w.multipliedReportingOverflow(by: h)
    let (expectedBytes, bOverflow) = pixels.multipliedReportingOverflow(by: 4)
    return !pOverflow && !bOverflow && fb.bytes.count >= expectedBytes
  }
}
