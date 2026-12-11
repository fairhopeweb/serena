private import SerenaA11y
public import SerenaCore
public import SerenaImage
private import SerenaLayout
public import SerenaRender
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

/// Backing asset source for `Image`, deferring vector symbol rasterization until lowering time so
/// active font size, weight, `imageScale`, `symbolRenderingMode`, `symbolVariant`, `symbolCatalog`,
/// and display `scale` resolve dynamically.
internal enum ImageSource: Sendable, Equatable {
  case framebuffer(key: ImageKey, framebuffer: RGBA8Framebuffer)
  case systemSymbol(name: String, explicitSize: Float?)
  case directSymbol(icon: SymbolIcon, explicitSize: Float?)
}

/// GPU-textured image and vector symbol view backed by `SerenaImage`, `SymbolRasterCache`, and
/// `SerenaRuntime` atlas packing.
public struct Image: PrimitiveView, Sendable, Equatable, ViewLowerable, PaintedLeafView {
  internal var source: ImageSource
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

  /// Content-addressed `ImageKey` for raster images or a lazily rasterized fallback key for
  /// deferred vector symbol views.
  public var key: ImageKey {
    switch source {
    case .framebuffer(let key, _):
      return key
    case .systemSymbol, .directSymbol:
      return defaultSymbolRaster().key
    }
  }

  /// Backing `RGBA8Framebuffer` for raster images or a lazily rasterized fallback bitmap for
  /// deferred vector symbol views.
  public var framebuffer: RGBA8Framebuffer {
    switch source {
    case .framebuffer(_, let fb):
      return fb
    case .systemSymbol, .directSymbol:
      return defaultSymbolRaster().framebuffer
    }
  }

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
    let resolvedKey =
      key
      ?? ImageKey.from(
        bytes: framebuffer.bytes,
        targetWidth: framebuffer.width,
        targetHeight: framebuffer.height
      )
    self.source = .framebuffer(key: resolvedKey, framebuffer: framebuffer)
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

  /// Creates a crisp template-tinted vector icon view from `BuiltInIcon` backed by
  /// `SerenaStarterSymbolPack`.
  public init(
    icon: BuiltInIcon,
    size: Float = 16,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    let symbol = SerenaStarterSymbolPack.shared.symbol(for: icon)
    self.init(
      symbol: symbol,
      size: Self.sanitizeLogicalSize(size, fallback: 16),
      fileID: fileID,
      line: line,
      column: column
    )
    self.renderingMode = .template
  }

  /// Creates a lazy HiDPI vector symbol image resolved against `@Environment(\.symbolCatalog)` at
  /// lowering time. When `size` is `nil`, logical size adapts to active `.font` × `.imageScale`.
  public init(
    systemName: String,
    size: Float? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    let explicitSize = size.map { Self.sanitizeLogicalSize($0, fallback: 16) }
    self.source = .systemSymbol(name: systemName, explicitSize: explicitSize)
    self.contentMode = .fit
    self.tint = nil
    self.nearest = false
    self.isResizable = false
    self.explicitAspectRatio = nil
    self.interpolationQuality = .medium
    self.renderingMode = .template
    self.intrinsicDisplaySize = explicitSize.map { SIMD2($0, $0) }
    self.defaultAccessibilityLabel =
      SerenaStarterSymbolPack.shared.symbol(named: systemName)?.accessibilityLabel ?? systemName
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Creates a lazy HiDPI vector symbol image directly from a `SymbolIcon`.
  public init(
    symbol: SymbolIcon,
    size: Float? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    let explicitSize = size.map { Self.sanitizeLogicalSize($0, fallback: 16) }
    self.source = .directSymbol(icon: symbol, explicitSize: explicitSize)
    self.contentMode = .fit
    self.tint = nil
    self.nearest = false
    self.isResizable = false
    self.explicitAspectRatio = nil
    self.interpolationQuality = .medium
    self.renderingMode = symbol.isMulticolor ? .original : .template
    self.intrinsicDisplaySize = explicitSize.map {
      Self.aspectDisplaySize(logicalHeight: $0, viewBox: symbol.viewBox)
    }
    self.defaultAccessibilityLabel = symbol.accessibilityLabel
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Creates a lazy HiDPI vector image directly from raw SVG markup or inner SVG elements.
  public init(
    svg: String,
    name: String = "custom-svg",
    viewBox: SIMD4<Float> = SIMD4(0, 0, 24, 24),
    size: Float? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    let multicolor = Self.svgLooksMulticolor(svg)
    let icon = SymbolIcon(
      name: name,
      viewBox: viewBox,
      svgBody: svg,
      isMulticolor: multicolor
    )
    self.init(
      symbol: icon,
      size: size,
      fileID: fileID,
      line: line,
      column: column
    )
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
}

// MARK: - Local File & Bundled Resource Image Initializers

/// Decoded image loaded from a local filesystem path paired with its content-addressed `ImageKey`.
public struct CachedFileImage: Sendable, Equatable {
  public let key: ImageKey
  public let framebuffer: RGBA8Framebuffer

  public init(key: ImageKey, framebuffer: RGBA8Framebuffer) {
    self.key = key
    self.framebuffer = framebuffer
  }
}

/// Resolved bundle resource pairing its filesystem path with its inferred display scale factor.
public struct ResolvedBundleResource: Sendable, Equatable, Hashable {
  public let path: String
  public let scale: Float

  public init(path: String, scale: Float = 1.0) {
    self.path = path
    self.scale = scale
  }
}

extension Image {
  private static let emptyFallbackFramebuffer = RGBA8Framebuffer(width: 0, height: 0)
  private static let emptyFallbackKey = ImageKey(lo: 0, hi: 0, targetWidth: 0, targetHeight: 0)

  /// Loads an image (PNG, JPEG, WebP, GIF, or SVG) from a local filesystem path through the
  /// bounded thread-safe `ImageFileCache`.
  ///
  /// Missing, non-regular, NUL-containing, oversized (> 32 MiB by default), or corrupt files
  /// degrade safely to an empty fallback image without crashing.
  public init(
    filePath: String,
    targetSize: (width: Int, height: Int)? = nil,
    contentMode: ImageContentMode = .fit,
    tint: Color? = nil,
    nearest: Bool = false,
    scale: Float = 1.0,
    cache: ImageFileCache = .shared,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    if let cached = cache.load(filePath: filePath, targetSize: targetSize) {
      self.init(
        framebuffer: cached.framebuffer,
        key: cached.key,
        contentMode: contentMode,
        tint: tint,
        nearest: nearest,
        fileID: fileID,
        line: line,
        column: column
      )
      let safeScale = (scale.isFinite && scale > 0) ? scale : 1.0
      if safeScale != 1.0 {
        let displayW = Float(cached.framebuffer.width) / safeScale
        let displayH = Float(cached.framebuffer.height) / safeScale
        if displayW.isFinite && displayW > 0 && displayH.isFinite && displayH > 0 {
          self.intrinsicDisplaySize = SIMD2(displayW, displayH)
        }
      }
      return
    }
    self.init(
      framebuffer: Self.emptyFallbackFramebuffer,
      key: Self.emptyFallbackKey,
      contentMode: contentMode,
      tint: tint,
      nearest: nearest,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  /// Loads a named image resource from a cross-platform `ResourceBundleRef`, probing supported
  /// image extensions (`.png`, `.jpg`, `.jpeg`, `.webp`, `.gif`, `.svg`) and preferring `@2x`
  /// HiDPI variants when present.
  public init(
    named name: String,
    in bundle: ResourceBundleRef,
    subdirectory: String? = nil,
    targetSize: (width: Int, height: Int)? = nil,
    contentMode: ImageContentMode = .fit,
    tint: Color? = nil,
    nearest: Bool = false,
    preferHiDPI: Bool = true,
    cache: ImageFileCache = .shared,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    if let resolved = BundleLocator.resolveResource(
      named: name,
      inBundleDirectory: bundle.directoryPath,
      subdirectory: subdirectory,
      preferHiDPI: preferHiDPI
    ) {
      self.init(
        filePath: resolved.path,
        targetSize: targetSize,
        contentMode: contentMode,
        tint: tint,
        nearest: nearest,
        scale: resolved.scale,
        cache: cache,
        fileID: fileID,
        line: line,
        column: column
      )
      return
    }
    self.init(
      framebuffer: Self.emptyFallbackFramebuffer,
      key: Self.emptyFallbackKey,
      contentMode: contentMode,
      tint: tint,
      nearest: nearest,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  /// Loads a named image resource from a bundle or resource directory path, supporting direct
  /// directories, SwiftPM `.bundle`/`.resources`, packaged macOS `.app`, and Linux AppDir layouts.
  public init(
    named name: String,
    in directory: String,
    subdirectory: String? = nil,
    targetSize: (width: Int, height: Int)? = nil,
    contentMode: ImageContentMode = .fit,
    tint: Color? = nil,
    nearest: Bool = false,
    preferHiDPI: Bool = true,
    cache: ImageFileCache = .shared,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      named: name,
      in: ResourceBundleRef.directory(directory),
      subdirectory: subdirectory,
      targetSize: targetSize,
      contentMode: contentMode,
      tint: tint,
      nearest: nearest,
      preferHiDPI: preferHiDPI,
      cache: cache,
      fileID: fileID,
      line: line,
      column: column
    )
  }
}
