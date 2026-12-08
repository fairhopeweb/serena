private import SerenaA11y
public import SerenaCore
public import SerenaImage
private import SerenaLayout
public import SerenaRef
internal import SerenaRuntime
private import SerenaText
public import SerenaUI
private import Synchronization

/// Built-in crisp 24x24 vector icons rasterizable via `SerenaImage.SVGRasterizer`.
@frozen
public enum BuiltInIcon: String, Sendable, Equatable, Hashable, CaseIterable {
  case file
  case folder
  case gitBranch
  case check
  case warning
  case close
  case search
  case play
  case spark

  /// Human-readable default accessibility label for this icon.
  public var accessibilityLabel: String {
    switch self {
    case .file: return "File"
    case .folder: return "Folder"
    case .gitBranch: return "Git Branch"
    case .check: return "Check"
    case .warning: return "Warning"
    case .close: return "Close"
    case .search: return "Search"
    case .play: return "Play"
    case .spark: return "Spark"
    }
  }

  /// Compact ASCII glyph fallback rendered inside `IconGlyphView` badges.
  public var badgeGlyph: String {
    switch self {
    case .file: return "F"
    case .folder: return "D"
    case .gitBranch: return "Y"
    case .check: return "v"
    case .warning: return "!"
    case .close: return "x"
    case .search: return "o"
    case .play: return ">"
    case .spark: return "*"
    }
  }

  /// Primary 24x24 SVG path data (strictly `M/L/H/V/Q/C/Z` commands supported by `SVGRasterizer`).
  public var svgPathData: String {
    switch self {
    case .file:
      return "M6 2 H14 L19 7 V22 H6 Z M14 2 V7 H19"
    case .folder:
      return "M2 5 H9 L11 8 H22 V20 H2 Z"
    case .gitBranch:
      return "M6 4 V20 M18 7 V11 Q18 14 14 14 H6"
    case .check:
      return "M4 12 L9.5 17.5 L20 6.5"
    case .warning:
      return "M12 3 L22 20 H2 Z"
    case .close:
      return "M5 5 L19 19 M19 5 L5 19"
    case .search:
      return "M15.5 15.5 L21 21"
    case .play:
      return "M6 4 L20 12 L6 20 Z"
    case .spark:
      return "M12 2 L14.8 9.2 L22 12 L14.8 14.8 L12 22 L9.2 14.8 L2 12 L9.2 9.2 Z"
    }
  }

  /// Complete self-contained 24x24 `<svg>` markup colored with `colorHex` (e.g. `"#FFFFFF"`).
  public func svgMarkup(colorHex: String = "#FFFFFF") -> String {
    let color = Self.sanitizedSVGColor(colorHex)
    let body: String
    switch self {
    case .file:
      body =
        "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2\"/>"
    case .folder:
      body = "<path d=\"\(svgPathData)\" fill=\"\(color)\"/>"
    case .gitBranch:
      body =
        "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2\"/>"
        + "<circle cx=\"6\" cy=\"5\" r=\"2.5\" fill=\"\(color)\"/>"
        + "<circle cx=\"6\" cy=\"19\" r=\"2.5\" fill=\"\(color)\"/>"
        + "<circle cx=\"18\" cy=\"6\" r=\"2.5\" fill=\"\(color)\"/>"
    case .check:
      body =
        "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2.4\"/>"
    case .warning:
      body =
        "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2\"/>"
        + "<line x1=\"12\" y1=\"9\" x2=\"12\" y2=\"14\" stroke=\"\(color)\" stroke-width=\"2\"/>"
        + "<circle cx=\"12\" cy=\"17\" r=\"1.2\" fill=\"\(color)\"/>"
    case .close:
      body =
        "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2.2\"/>"
    case .search:
      body =
        "<circle cx=\"10.5\" cy=\"10.5\" r=\"6\" fill=\"none\" stroke=\"\(color)\""
        + " stroke-width=\"2\"/>"
        + "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2.2\"/>"
    case .play:
      body = "<path d=\"\(svgPathData)\" fill=\"\(color)\"/>"
    case .spark:
      body = "<path d=\"\(svgPathData)\" fill=\"\(color)\"/>"
    }
    return "<svg width=\"24\" height=\"24\" viewBox=\"0 0 24 24\">\(body)</svg>"
  }

  /// UTF-8 encoded SVG bytes suitable for `SerenaImage.SVGRasterizer` or `ImageKey.from(bytes:)`.
  public func svgBytes(colorHex: String = "#FFFFFF") -> [UInt8] {
    Array(svgMarkup(colorHex: colorHex).utf8)
  }

  /// Rasterizes this icon at `size x size` pixels via `SerenaImage.SVGRasterizer`.
  public func rasterize(
    size: Int = 24,
    colorHex: String = "#FFFFFF"
  ) throws(ImageError) -> RGBA8Framebuffer {
    try SVGRasterizer.rasterize(
      svgBytes(colorHex: colorHex),
      targetSize: (width: size, height: size)
    )
  }

  /// Rasterizes this icon tinted with a premultiplied linear `SerenaCore.Color`.
  public func rasterize(
    size: Int = 24,
    color: Color
  ) throws(ImageError) -> RGBA8Framebuffer {
    try rasterize(size: size, colorHex: Self.hexString(for: color))
  }

  internal static func hexString(for color: Color) -> String {
    let alpha = color.alpha.isFinite ? min(max(color.alpha, 0.0), 1.0) : 0.0
    guard alpha > 1e-6 else {
      return "#00000000"
    }
    let straightR = color.red.isFinite ? min(max(color.red / alpha, 0.0), 1.0) : 0.0
    let straightG = color.green.isFinite ? min(max(color.green / alpha, 0.0), 1.0) : 0.0
    let straightB = color.blue.isFinite ? min(max(color.blue / alpha, 0.0), 1.0) : 0.0
    let pixel = RGBA8Framebuffer.encodeSRGB(SIMD4(straightR, straightG, straightB, alpha))
    let rgb = "#\(Self.hexByte(pixel.r))\(Self.hexByte(pixel.g))\(Self.hexByte(pixel.b))"
    return pixel.a < 255 ? "\(rgb)\(Self.hexByte(pixel.a))" : rgb
  }

  internal static func sanitizedSVGColor(_ raw: String) -> String {
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty && trimmed.utf8.count <= 64 else {
      return "#FFFFFF"
    }
    for byte in trimmed.utf8 {
      let isSafe =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
        || byte == 0x23
        || byte == 0x20
        || byte == 0x25
        || byte == 0x28
        || byte == 0x29
        || byte == 0x2C
        || byte == 0x2E
      if !isSafe {
        return "#FFFFFF"
      }
    }
    return trimmed
  }

  private static func hexByte(_ value: UInt8) -> String {
    let digits = Array("0123456789ABCDEF")
    let hi = digits[Int((value >> 4) & 0x0F)]
    let lo = digits[Int(value & 0x0F)]
    return String([hi, lo])
  }
}

/// Vector/badge icon view integrating `BuiltInIcon` cleanly inside `SerenaUI` layouts.
public struct IconGlyphView: View {
  public let icon: BuiltInIcon
  public let size: Float
  public let tint: Color?
  public let badgeBackground: Color?
  public let accessibilityLabel: String?
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    _ icon: BuiltInIcon,
    size: Float = 20,
    tint: Color? = nil,
    badgeBackground: Color? = nil,
    label: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.icon = icon
    let maxDim = Float(ImageDecoder.maxDimension)
    self.size = size.isFinite ? min(max(size, 12), maxDim) : 20
    self.tint = tint
    self.badgeBackground = badgeBackground
    self.accessibilityLabel = label
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Rasterizes this icon's SVG artwork into an `RGBA8Framebuffer` at `pixelSize x pixelSize`.
  public func rasterizedFramebuffer(
    pixelSize: Int? = nil,
    theme: Theme = .light
  ) throws(ImageError) -> RGBA8Framebuffer {
    let target: Int
    if let pixelSize {
      target = pixelSize
    } else {
      let maxDim = Double(ImageDecoder.maxDimension)
      let clamped = size.isFinite ? min(max(Double(size).rounded(), 1.0), maxDim) : 20.0
      target = Int(clamped)
    }
    let resolvedTint = tint ?? defaultTint(theme: theme)
    return try icon.rasterize(size: target, color: resolvedTint)
  }

  public var body: some View {
    resolvedBody(theme: theme)
  }

  @AppActor
  private func resolvedBody(theme: Theme) -> StyledView {
    let resolvedTint = tint ?? defaultTint(theme: theme)
    let resolvedLabel = accessibilityLabel ?? icon.accessibilityLabel
    let pixelSize = Self.supersampledPixelSize(for: size)

    guard let cached = IconRasterCache.raster(for: icon, pixelSize: pixelSize) else {
      return fallbackBadge(
        theme: theme,
        resolvedTint: resolvedTint,
        resolvedLabel: resolvedLabel
      )
    }

    if let badgeBackground {
      let glyphSize = max(size * 0.68, 8)
      return HStack(alignment: .center, justify: .center, spacing: 0) {
        Image(
          framebuffer: cached.framebuffer,
          key: cached.key,
          contentMode: .fit,
          tint: resolvedTint
        )
        .frame(width: glyphSize, height: glyphSize)
      }
      .frame(width: size, height: size)
      .fill(badgeBackground)
      .border(resolvedTint.scaledOpacity(by: 0.35), width: 1)
      .cornerRadius(min(theme.radii.sm, size * 0.3))
      .role(.image)
      .label(resolvedLabel)
    }

    return Image(
      framebuffer: cached.framebuffer,
      key: cached.key,
      contentMode: .fit,
      tint: resolvedTint
    )
    .frame(width: size, height: size)
    .role(.image)
    .label(resolvedLabel)
  }

  @AppActor
  private func fallbackBadge(
    theme: Theme,
    resolvedTint: Color,
    resolvedLabel: String
  ) -> StyledView {
    let bg = badgeBackground ?? resolvedTint.scaledOpacity(by: 0.14)
    let fontSize = max(size * 0.58, 9)
    return HStack(alignment: .center, justify: .center, spacing: 0) {
      Text(icon.badgeGlyph)
        .font(
          TextStyle(
            fontFamily: "JetBrains Mono",
            fontSize: fontSize,
            weight: .bold,
            color: resolvedTint,
            lineHeightMultiple: 1.0
          )
        )
    }
    .frame(width: size, height: size)
    .fill(bg)
    .border(resolvedTint.scaledOpacity(by: 0.35), width: 1)
    .cornerRadius(min(theme.radii.sm, size * 0.3))
    .role(.image)
    .label(resolvedLabel)
  }

  internal static let rasterLadder: [Int] = [
    16, 24, 32, 48, 64, 96, 128, 192, 256, 384, 512,
  ]

  internal static func supersampledPixelSize(for logicalSize: Float) -> Int {
    guard logicalSize.isFinite else { return 48 }
    let scaled = Int(min(max((Double(logicalSize) * 2.0).rounded(), 16.0), 512.0))
    return Self.quantizePixelSize(scaled)
  }

  internal static func quantizePixelSize(_ rawPixelSize: Int) -> Int {
    for bucket in Self.rasterLadder where bucket >= rawPixelSize {
      return bucket
    }
    return 512
  }

  private func defaultTint(theme: Theme) -> Color {
    switch icon {
    case .check: return theme.palette.success
    case .warning: return theme.palette.warning
    case .close: return theme.palette.danger
    case .spark, .gitBranch, .play: return theme.palette.accent
    case .file, .folder, .search: return theme.palette.foregroundMuted
    }
  }
}

private struct IconRasterCacheKey: Hashable, Sendable {
  let icon: BuiltInIcon
  let pixelSize: Int
}

private struct CachedIconRaster: Sendable {
  let key: ImageKey
  let framebuffer: RGBA8Framebuffer
}

private enum IconRasterCache {
  private static let storage = Mutex<[IconRasterCacheKey: CachedIconRaster]>([:])

  static func raster(for icon: BuiltInIcon, pixelSize: Int) -> CachedIconRaster? {
    let bucket = IconGlyphView.quantizePixelSize(pixelSize)
    let cacheKey = IconRasterCacheKey(icon: icon, pixelSize: bucket)
    if let hit = Self.storage.withLock({ $0[cacheKey] }) {
      return hit
    }
    let bytes = icon.svgBytes(colorHex: "#FFFFFF")
    guard
      let framebuffer = try? SVGRasterizer.rasterize(
        bytes,
        targetSize: (width: bucket, height: bucket)
      )
    else {
      return nil
    }
    let imageKey = ImageKey.from(
      bytes: bytes,
      targetWidth: bucket,
      targetHeight: bucket
    )
    let entry = CachedIconRaster(key: imageKey, framebuffer: framebuffer)
    return Self.storage.withLock { table in
      if let existing = table[cacheKey] {
        return existing
      }
      table[cacheKey] = entry
      return entry
    }
  }
}
