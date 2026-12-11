public import SerenaCore
public import SerenaImage
public import SerenaRender
private import Synchronization

/// Built-in crisp 24×24 vector icons rasterizable via `SerenaImage.SVGRasterizer`.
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
  case plus
  case minus
  case chevronRight
  case chevronDown
  case chevronLeft
  case gear
  case sidebarLeft
  case star
  case trash
  case info
  case bell
  case person
  case list
  case grid

  /// Resolves common SF Symbol names or `BuiltInIcon` raw values onto a built-in vector icon.
  public init?(systemName: String) {
    switch systemName {
    case "doc", "doc.text", "doc.fill", "file":
      self = .file
    case "folder", "folder.fill":
      self = .folder
    case "arrow.triangle.branch", "tuningfork", "gitBranch":
      self = .gitBranch
    case "checkmark", "checkmark.circle", "checkmark.circle.fill", "check":
      self = .check
    case "exclamationmark.triangle", "exclamationmark.triangle.fill",
      "exclamationmark.circle", "warning":
      self = .warning
    case "xmark", "xmark.circle", "xmark.circle.fill", "close":
      self = .close
    case "magnifyingglass", "search":
      self = .search
    case "play", "play.fill", "play.circle":
      self = .play
    case "sparkles", "wand.and.stars", "spark":
      self = .spark
    case "plus", "plus.circle", "plus.circle.fill":
      self = .plus
    case "minus", "minus.circle", "minus.circle.fill":
      self = .minus
    case "chevron.right", "chevron.forward", "chevronRight":
      self = .chevronRight
    case "chevron.down", "chevronDown":
      self = .chevronDown
    case "chevron.left", "chevron.backward", "chevronLeft":
      self = .chevronLeft
    case "gear", "gearshape", "gearshape.fill":
      self = .gear
    case "sidebar.left", "sidebar.leading", "sidebarLeft":
      self = .sidebarLeft
    case "star", "star.fill":
      self = .star
    case "trash", "trash.fill":
      self = .trash
    case "info", "info.circle", "info.circle.fill":
      self = .info
    case "bell", "bell.fill":
      self = .bell
    case "person", "person.fill", "person.circle":
      self = .person
    case "list.bullet", "line.3.horizontal", "list":
      self = .list
    case "square.grid.2x2", "square.grid.2x2.fill", "rectangle.grid.2x2", "grid":
      self = .grid
    default:
      return nil
    }
  }

  /// Human-readable default accessibility label for this icon.
  public var accessibilityLabel: String {
    switch self {
    case .file: "File"
    case .folder: "Folder"
    case .gitBranch: "Git Branch"
    case .check: "Check"
    case .warning: "Warning"
    case .close: "Close"
    case .search: "Search"
    case .play: "Play"
    case .spark: "Spark"
    case .plus: "Add"
    case .minus: "Remove"
    case .chevronRight: "Next"
    case .chevronDown: "Expand"
    case .chevronLeft: "Back"
    case .gear: "Settings"
    case .sidebarLeft: "Sidebar"
    case .star: "Star"
    case .trash: "Delete"
    case .info: "Info"
    case .bell: "Notifications"
    case .person: "Person"
    case .list: "List"
    case .grid: "Grid"
    }
  }

  /// Compact ASCII glyph fallback rendered inside `IconGlyphView` badges.
  public var badgeGlyph: String {
    switch self {
    case .file: "F"
    case .folder: "D"
    case .gitBranch: "Y"
    case .check: "v"
    case .warning: "!"
    case .close: "x"
    case .search: "o"
    case .play: ">"
    case .spark: "*"
    case .plus: "+"
    case .minus: "-"
    case .chevronRight: ">"
    case .chevronDown: "v"
    case .chevronLeft: "<"
    case .gear: "@"
    case .sidebarLeft: "|"
    case .star: "*"
    case .trash: "T"
    case .info: "i"
    case .bell: "B"
    case .person: "P"
    case .list: "="
    case .grid: "#"
    }
  }

  /// Complete self-contained 24×24 `<svg>` markup colored with `colorHex` (e.g. `"#FFFFFF"`),
  /// backed by `SerenaStarterSymbolPack` so SVG geometry stays single-sourced.
  public func svgMarkup(colorHex: String = "#FFFFFF") -> String {
    let c = Self.sanitizedSVGColor(colorHex)
    let symbol = SerenaStarterSymbolPack.shared.symbol(for: self)
    let svgBytes = symbol.fullSVGBytes(strokeWidth: symbol.defaultStrokeWidth)
    let raw = String(decoding: svgBytes, as: UTF8.self)
    return SymbolIcon.replaceLiteral(raw, target: "currentColor", with: c)
  }

  /// UTF-8 encoded SVG bytes suitable for `SerenaImage.SVGRasterizer` or `ImageKey.from(bytes:)`.
  public func svgBytes(colorHex: String = "#FFFFFF") -> [UInt8] {
    Array(svgMarkup(colorHex: colorHex).utf8)
  }

  /// Rasterizes this icon at `size × size` pixels via `SerenaImage.SVGRasterizer`.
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

  package static func hexString(for color: Color) -> String {
    let alpha = color.alpha.isFinite ? min(max(color.alpha, 0.0), 1.0) : 0.0
    guard alpha > 1e-6 else { return "#00000000" }
    let straightR = color.red.isFinite ? min(max(color.red / alpha, 0.0), 1.0) : 0.0
    let straightG = color.green.isFinite ? min(max(color.green / alpha, 0.0), 1.0) : 0.0
    let straightB = color.blue.isFinite ? min(max(color.blue / alpha, 0.0), 1.0) : 0.0
    let pixel = RGBA8Framebuffer.encodeSRGB(SIMD4(straightR, straightG, straightB, alpha))
    let rgb = "#\(Self.hexByte(pixel.r))\(Self.hexByte(pixel.g))\(Self.hexByte(pixel.b))"
    return pixel.a < 255 ? "\(rgb)\(Self.hexByte(pixel.a))" : rgb
  }

  package static func sanitizedSVGColor(_ raw: String) -> String {
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty && trimmed.utf8.count <= 64 else { return "#FFFFFF" }
    for byte in trimmed.utf8 {
      let isSafe =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
        || byte == 0x23 || byte == 0x20 || byte == 0x25
        || byte == 0x28 || byte == 0x29 || byte == 0x2C || byte == 0x2E
      if !isSafe { return "#FFFFFF" }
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

// MARK: - Shared Icon Raster Cache

private struct IconRasterCacheKey: Hashable, Sendable {
  let icon: BuiltInIcon
  let pixelSize: Int
}

package struct CachedIconRaster: Sendable {
  package let key: ImageKey
  package let framebuffer: RGBA8Framebuffer
}

package enum IconRasterCache {
  package static let rasterLadder: [Int] = [
    16, 24, 32, 48, 64, 96, 128, 192, 256, 384, 512,
  ]

  private static let storage = Mutex<[IconRasterCacheKey: CachedIconRaster]>([:])

  package static func supersampledPixelSize(for logicalSize: Float) -> Int {
    guard logicalSize.isFinite else { return 48 }
    let scaled = Int(min(max((Double(logicalSize) * 2.0).rounded(), 16.0), 512.0))
    return Self.quantizePixelSize(scaled)
  }

  package static func quantizePixelSize(_ rawPixelSize: Int) -> Int {
    for bucket in Self.rasterLadder where bucket >= rawPixelSize {
      return bucket
    }
    return 512
  }

  package static func raster(for icon: BuiltInIcon, pixelSize: Int) -> CachedIconRaster? {
    let bucket = Self.quantizePixelSize(pixelSize)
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
    let imageKey = ImageKey.from(bytes: bytes, targetWidth: bucket, targetHeight: bucket)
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
