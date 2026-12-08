public import SerenaCore
public import SerenaImage
public import SerenaRef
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

  /// Primary 24×24 SVG path data (strictly `M/L/H/V/Q/C/Z` commands supported by `SVGRasterizer`).
  public var svgPathData: String {
    switch self {
    case .file:
      "M6 2 H14 L19 7 V22 H6 Z M14 2 V7 H19"
    case .folder:
      "M2 5 H9 L11 8 H22 V20 H2 Z"
    case .gitBranch:
      "M6 4 V20 M18 7 V11 Q18 14 14 14 H6"
    case .check:
      "M4 12 L9.5 17.5 L20 6.5"
    case .warning:
      "M12 3 L22 20 H2 Z"
    case .close:
      "M5 5 L19 19 M19 5 L5 19"
    case .search:
      "M15.5 15.5 L21 21"
    case .play:
      "M6 4 L20 12 L6 20 Z"
    case .spark:
      "M12 2 L14.8 9.2 L22 12 L14.8 14.8 L12 22 L9.2 14.8 L2 12 L9.2 9.2 Z"
    case .plus:
      "M12 4 V20 M4 12 H20"
    case .minus:
      "M4 12 H20"
    case .chevronRight:
      "M9 5 L16 12 L9 19"
    case .chevronDown:
      "M5 9 L12 16 L19 9"
    case .chevronLeft:
      "M15 5 L8 12 L15 19"
    case .gear:
      "M12 2 V5 M12 19 V22 M2 12 H5 M19 12 H22 M4.9 4.9 L7.1 7.1 M16.9 16.9 L19.1 19.1"
        + " M19.1 4.9 L16.9 7.1 M7.1 16.9 L4.9 19.1"
    case .sidebarLeft:
      "M3 4 H21 V20 H3 Z M9 4 V20"
    case .star:
      "M12 2 L14.9 8.6 L22 9.3 L16.6 14 L18.2 21 L12 17.3 L5.8 21 L7.4 14 L2 9.3 L9.1 8.6 Z"
    case .trash:
      "M4 6 H20 M9 6 V4 H15 V6 M6 6 L7 20 H17 L18 6 M10 10 V16 M14 10 V16"
    case .info:
      "M12 11 V16"
    case .bell:
      "M6 16 V11 C6 7.7 8.7 5 12 5 C15.3 5 18 7.7 18 11 V16 L20 18 H4 Z M10 19 Q12 21.5 14 19"
    case .person:
      "M4 20 C4 16.2 7.6 14 12 14 C16.4 14 20 16.2 20 20"
    case .list:
      "M8 6 H20 M8 12 H20 M8 18 H20"
    case .grid:
      "M3 3 H10 V10 H3 Z M14 3 H21 V10 H14 Z M3 14 H10 V21 H3 Z M14 14 H21 V21 H14 Z"
    }
  }

  /// Complete self-contained 24×24 `<svg>` markup colored with `colorHex` (e.g. `"#FFFFFF"`).
  public func svgMarkup(colorHex: String = "#FFFFFF") -> String {
    let c = Self.sanitizedSVGColor(colorHex)
    let body = svgBody(color: c)
    return "<svg width=\"24\" height=\"24\" viewBox=\"0 0 24 24\">\(body)</svg>"
  }

  private func svgBody(color: String) -> String {
    switch self {
    case .folder, .play, .spark, .star, .grid:
      return "<path d=\"\(svgPathData)\" fill=\"\(color)\"/>"
    case .file, .sidebarLeft, .trash, .bell:
      return "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2\"/>"
    case .check:
      return "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2.4\"/>"
    case .close, .plus, .minus, .chevronRight, .chevronDown, .chevronLeft:
      return "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2.2\"/>"
    case .gitBranch:
      return
        "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2\"/>"
        + "<circle cx=\"6\" cy=\"5\" r=\"2.5\" fill=\"\(color)\"/>"
        + "<circle cx=\"6\" cy=\"19\" r=\"2.5\" fill=\"\(color)\"/>"
        + "<circle cx=\"18\" cy=\"6\" r=\"2.5\" fill=\"\(color)\"/>"
    case .warning:
      return
        "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2\"/>"
        + "<line x1=\"12\" y1=\"9\" x2=\"12\" y2=\"14\" stroke=\"\(color)\" stroke-width=\"2\"/>"
        + "<circle cx=\"12\" cy=\"17\" r=\"1.2\" fill=\"\(color)\"/>"
    case .search:
      return
        "<circle cx=\"10.5\" cy=\"10.5\" r=\"6\" fill=\"none\" stroke=\"\(color)\""
        + " stroke-width=\"2\"/>"
        + "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2.2\"/>"
    case .gear:
      return
        "<circle cx=\"12\" cy=\"12\" r=\"4.5\" fill=\"none\" stroke=\"\(color)\""
        + " stroke-width=\"2\"/>"
        + "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2.2\"/>"
    case .info:
      return
        "<circle cx=\"12\" cy=\"12\" r=\"9\" fill=\"none\" stroke=\"\(color)\""
        + " stroke-width=\"2\"/>"
        + "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2.2\"/>"
        + "<circle cx=\"12\" cy=\"7.5\" r=\"1.3\" fill=\"\(color)\"/>"
    case .person:
      return
        "<circle cx=\"12\" cy=\"8\" r=\"4\" fill=\"none\" stroke=\"\(color)\""
        + " stroke-width=\"2\"/>"
        + "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2\"/>"
    case .list:
      return
        "<circle cx=\"4.5\" cy=\"6\" r=\"1.4\" fill=\"\(color)\"/>"
        + "<circle cx=\"4.5\" cy=\"12\" r=\"1.4\" fill=\"\(color)\"/>"
        + "<circle cx=\"4.5\" cy=\"18\" r=\"1.4\" fill=\"\(color)\"/>"
        + "<path d=\"\(svgPathData)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"2\"/>"
    }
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
