private import SerenaA11y
public import SerenaCore
public import SerenaImage
private import SerenaLayout
public import SerenaRef
public import SerenaRuntime

/// Aspect-ratio scaling policy for `Image` and aspect-constrained media views.
@frozen
public enum ContentMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case fit = 0
  case fill = 1
}

/// Texture filtering quality for scaled `Image` rendering.
@frozen
public enum ImageInterpolation:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case none = 0
  case low = 1
  case medium = 2
  case high = 3
}

/// Rendering mode determining whether an `Image` preserves source colors or tints as a template.
@frozen
public enum ImageRenderingMode:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case original = 0
  case template = 1
}

/// GPU-textured image view backed by `SerenaImage` decoding and `SerenaRuntime` atlas packing.
public struct Image: PrimitiveView, Sendable, Equatable, ViewLowerable, PaintedLeafView {
  public let key: ImageKey
  public let framebuffer: RGBA8Framebuffer
  public var contentMode: ImageContentMode
  public var tint: Color?
  public var nearest: Bool
  public var isResizable: Bool
  public var explicitAspectRatio: Float?
  public var interpolationQuality: ImageInterpolation
  public var renderingMode: ImageRenderingMode
  public var intrinsicDisplaySize: SIMD2<Float>?
  public var defaultAccessibilityLabel: String?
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
    self.isResizable = false
    self.explicitAspectRatio = nil
    self.interpolationQuality = nearest ? .none : .medium
    self.renderingMode = .original
    self.intrinsicDisplaySize = nil
    self.defaultAccessibilityLabel = nil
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

  /// Creates a crisp template-tinted vector icon view from `BuiltInIcon`.
  public init(
    icon: BuiltInIcon,
    size: Int = 24,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    let clampedLogical = min(max(size, 8), 512)
    let pixelSize = IconRasterCache.supersampledPixelSize(for: Float(clampedLogical))
    if let cached = IconRasterCache.raster(for: icon, pixelSize: pixelSize) {
      self.init(
        framebuffer: cached.framebuffer,
        key: cached.key,
        contentMode: .fit,
        tint: nil,
        nearest: false,
        fileID: fileID,
        line: line,
        column: column
      )
    } else {
      let emptyFB = RGBA8Framebuffer(width: 1, height: 1)
      self.init(
        framebuffer: emptyFB,
        key: ImageKey.from(bytes: [0, 0, 0, 0], targetWidth: 1, targetHeight: 1),
        contentMode: .fit,
        tint: nil,
        nearest: false,
        fileID: fileID,
        line: line,
        column: column
      )
    }
    self.renderingMode = .template
    self.intrinsicDisplaySize = SIMD2(Float(clampedLogical), Float(clampedLogical))
    self.defaultAccessibilityLabel = icon.accessibilityLabel
  }

  /// Creates a crisp vector symbol image by mapping common SF Symbol names onto `BuiltInIcon`.
  public init(
    systemName: String,
    size: Int = 24,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    if let icon = BuiltInIcon(systemName: systemName) {
      self.init(icon: icon, size: size, fileID: fileID, line: line, column: column)
    } else {
      let clampedLogical = min(max(size, 8), 512)
      let emptyFB = RGBA8Framebuffer(width: 1, height: 1)
      self.init(
        framebuffer: emptyFB,
        key: ImageKey.from(bytes: Array(systemName.utf8), targetWidth: 1, targetHeight: 1),
        contentMode: .fit,
        tint: nil,
        nearest: false,
        fileID: fileID,
        line: line,
        column: column
      )
      self.renderingMode = .template
      self.intrinsicDisplaySize = SIMD2(Float(clampedLogical), Float(clampedLogical))
      self.defaultAccessibilityLabel = systemName
    }
  }

  /// Marks this image resizable so it scales to fill explicit `.frame(...)` bounds.
  public func resizable() -> Image {
    var copy = self
    copy.isResizable = true
    return copy
  }

  /// Configures aspect-ratio scaling (`contentMode: .fit` or `.fill`) and optional explicit ratio.
  public func aspectRatio(_ aspectRatio: Float? = nil, contentMode: ContentMode) -> Image {
    var copy = self
    copy.contentMode = (contentMode == .fit) ? .fit : .fill
    copy.explicitAspectRatio = aspectRatio.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
    return copy
  }

  /// Configures texture sampling interpolation quality (`.none` selects nearest-neighbor).
  public func interpolation(_ quality: ImageInterpolation) -> Image {
    var copy = self
    copy.interpolationQuality = quality
    copy.nearest = (quality == .none)
    return copy
  }

  /// Selects `.original` pixel colors or `.template` tinting using active `.foregroundStyle`.
  public func renderingMode(_ mode: ImageRenderingMode) -> Image {
    var copy = self
    copy.renderingMode = mode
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
    if let defaultAccessibilityLabel {
      base.label = defaultAccessibilityLabel
    }

    let valid = Self.isValidFramebuffer(framebuffer)
    if valid {
      let resolvedTint = resolveTint(environment: session.environment, overlay: overlayPatch)
      base.visual.image = NodeImage(
        key: key,
        framebuffer: framebuffer,
        contentMode: contentMode,
        tint: resolvedTint,
        nearest: nearest
      )
      let displaySize =
        intrinsicDisplaySize ?? SIMD2(Float(framebuffer.width), Float(framebuffer.height))
      let intrinsicW = displaySize.x
      let intrinsicH = displaySize.y
      let aspect = explicitAspectRatio ?? (intrinsicW / max(intrinsicH, 1e-6))
      let hasExplicitWidth =
        overlayPatch?.assigned.contains(.width) == true && overlayPatch?.layout.width != .auto
      let hasExplicitHeight =
        overlayPatch?.assigned.contains(.height) == true && overlayPatch?.layout.height != .auto
      let hasFlexibleExpand =
        overlayPatch?.assigned.contains(.flexGrow) == true
        || overlayPatch?.layout.alignSelf == .stretch
      if !hasExplicitWidth && !hasExplicitHeight {
        if isResizable && hasFlexibleExpand {
          base.layout.aspectRatio = aspect
        } else {
          base.layout.width = .points(intrinsicW)
          base.layout.height = .points(intrinsicH)
        }
      } else if hasExplicitWidth != hasExplicitHeight {
        base.layout.aspectRatio = aspect
      }
    }

    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    if valid && !isResizable && merged.layout.width == .auto && merged.layout.height == .auto {
      let displaySize =
        intrinsicDisplaySize ?? SIMD2(Float(framebuffer.width), Float(framebuffer.height))
      merged.layout.width = .points(displaySize.x)
      merged.layout.height = .points(displaySize.y)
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

  @AppActor
  private func resolveTint(
    environment: EnvironmentValues,
    overlay: StylePatch?
  ) -> Color? {
    if let tint {
      return tint
    }
    guard renderingMode == .template else {
      return nil
    }
    if let envStyle = environment.foregroundStyle {
      return envStyle.resolve(in: environment).primaryColor
    }
    if let patchColor = overlay?.textColor {
      return patchColor
    }
    return environment.theme.palette.foreground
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
