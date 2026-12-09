private import SerenaCore
public import SerenaText

/// Semantic icon size tier scaling vector symbols relative to the active font size.
@frozen
public enum ImageScale: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case small = 0
  case medium = 1
  case large = 2

  /// Logical size multiplier applied to the active font point size.
  @inlinable
  public var multiplier: Float {
    switch self {
    case .small: return 0.82
    case .medium: return 1.0
    case .large: return 1.28
    }
  }
}

/// Multi-layer color rendering mode for vector symbols (`SymbolIcon` / `Image(systemName:)`).
@frozen
public enum SymbolRenderingMode:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case monochrome = 0
  case hierarchical = 1
  case palette = 2
  case multicolor = 3
}

/// Composable SF-Symbols-compatible variant modifiers for symbol lookup and synthesis.
@frozen
public struct SymbolVariant: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt8

  @inlinable
  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let none = Self([])
  public static let fill = Self(rawValue: 1 << 0)
  public static let circle = Self(rawValue: 1 << 1)
  public static let square = Self(rawValue: 1 << 2)
  public static let rectangle = Self(rawValue: 1 << 3)
  public static let slash = Self(rawValue: 1 << 4)

  @usableFromInline
  internal static let enclosureMask: Self = [.circle, .square, .rectangle]

  /// Combines this variant with `.fill`.
  @inlinable public var fill: Self { union(.fill) }
  /// Combines this variant with `.circle`, replacing any prior enclosure shape.
  @inlinable public var circle: Self { subtracting(Self.enclosureMask).union(.circle) }
  /// Combines this variant with `.square`, replacing any prior enclosure shape.
  @inlinable public var square: Self { subtracting(Self.enclosureMask).union(.square) }
  /// Combines this variant with `.rectangle`, replacing any prior enclosure shape.
  @inlinable public var rectangle: Self { subtracting(Self.enclosureMask).union(.rectangle) }
  /// Combines this variant with `.slash`.
  @inlinable public var slash: Self { union(.slash) }
}

/// Pure-Swift vector symbol definition backed by compact SVG geometry.
public struct SymbolIcon: Sendable, Equatable, Hashable {
  public let name: String
  public let viewBox: SIMD4<Float>
  public let svgBody: String
  public let defaultStrokeWidth: Float
  public let isFilled: Bool
  public let isMulticolor: Bool
  public let accessibilityLabel: String

  public init(
    name: String,
    viewBox: SIMD4<Float> = SIMD4(0, 0, 24, 24),
    svgBody: String,
    defaultStrokeWidth: Float = 2.0,
    isFilled: Bool = false,
    isMulticolor: Bool = false,
    accessibilityLabel: String? = nil
  ) {
    self.name = name
    self.viewBox = Self.sanitizeViewBox(viewBox)
    self.svgBody = svgBody
    self.defaultStrokeWidth =
      (defaultStrokeWidth.isFinite && defaultStrokeWidth > 0) ? defaultStrokeWidth : 2.0
    self.isFilled = isFilled
    self.isMulticolor = isMulticolor
    self.accessibilityLabel = accessibilityLabel ?? Self.defaultLabel(for: name)
  }

  /// Whether `svgBody` already carries a full `<svg ...>` document root.
  internal var isFullSVGDocument: Bool {
    Self.detectFullSVGDocument(svgBody)
  }

  /// Returns UTF-8 `<svg ...>...</svg>` bytes ready for `SerenaImage.SVGRasterizer`, passing full
  /// `<svg>` documents through unchanged and wrapping inner SVG fragments with rounded caps/joins.
  public func fullSVGBytes(strokeWidth: Float) -> [UInt8] {
    if isFullSVGDocument {
      return Array(svgBody.utf8)
    }
    let sw = (strokeWidth.isFinite && strokeWidth > 0) ? strokeWidth : defaultStrokeWidth
    let vb =
      "\(Self.formatCoord(viewBox.x)) \(Self.formatCoord(viewBox.y))"
      + " \(Self.formatCoord(viewBox.z)) \(Self.formatCoord(viewBox.w))"
    let swText = Self.formatCoord(sw)
    let fillAttr = isFilled ? "currentColor" : "none"
    let strokeAttr = isFilled ? "none" : "currentColor"
    let markup =
      "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(vb)\""
      + " fill=\"\(fillAttr)\" stroke=\"\(strokeAttr)\" stroke-width=\"\(swText)\""
      + " stroke-linecap=\"round\" stroke-linejoin=\"round\">\(svgBody)</svg>"
    return Array(markup.utf8)
  }

  /// Extracts inner SVG child elements when `svgBody` is a full `<svg>` document so variant
  /// synthesis can embed any icon cleanly inside an enclosure `<g>` transform.
  internal var innerSVGMarkup: String {
    guard isFullSVGDocument else { return svgBody }
    let bytes = Array(svgBody.utf8)
    guard let openStart = Self.findASCIIFolded(bytes, needle: [0x3C, 0x73, 0x76, 0x67]) else {
      return svgBody
    }
    var i = openStart + 4
    while i < bytes.count && bytes[i] != 0x3E { i += 1 }
    guard i < bytes.count else { return svgBody }
    if i > openStart && bytes[i - 1] == 0x2F { return "" }
    let contentStart = i + 1
    let closeNeedle: [UInt8] = [0x3C, 0x2F, 0x73, 0x76, 0x67, 0x3E]
    if let closeStart = Self.findLastASCIIFolded(bytes, needle: closeNeedle),
      closeStart >= contentStart
    {
      return String(decoding: bytes[contentStart..<closeStart], as: UTF8.self)
    }
    return String(decoding: bytes[contentStart...], as: UTF8.self)
  }

  internal static func detectFullSVGDocument(_ raw: String) -> Bool {
    let trimmed = raw.trimmingASCIIWhitespace()
    let bytes = Array(trimmed.utf8)
    let svgNeedle: [UInt8] = [0x3C, 0x73, 0x76, 0x67]
    let xmlNeedle: [UInt8] = [0x3C, 0x3F, 0x78, 0x6D, 0x6C]
    let startsSVG = matchesASCIIFolded(bytes, at: 0, needle: svgNeedle)
    let startsXML = matchesASCIIFolded(bytes, at: 0, needle: xmlNeedle)
    if startsSVG { return true }
    return startsXML && findASCIIFolded(bytes, needle: svgNeedle) != nil
  }

  internal static func replaceLiteral(_ source: String, target: String, with replacement: String)
    -> String
  {
    let src = Array(source.utf8)
    let needle = Array(target.utf8)
    let rep = Array(replacement.utf8)
    guard !needle.isEmpty && src.count >= needle.count else { return source }
    var out: [UInt8] = []
    out.reserveCapacity(src.count)
    var i = 0
    while i < src.count {
      if i + needle.count <= src.count {
        var matched = true
        for j in 0..<needle.count where src[i + j] != needle[j] {
          matched = false
          break
        }
        if matched {
          out.append(contentsOf: rep)
          i += needle.count
          continue
        }
      }
      out.append(src[i])
      i += 1
    }
    return String(decoding: out, as: UTF8.self)
  }

  internal static func containsASCIIFolded(_ haystack: String, needle: String) -> Bool {
    let hayBytes = Array(haystack.utf8)
    let needleBytes = Array(needle.utf8).map { ($0 >= 0x41 && $0 <= 0x5A) ? ($0 + 32) : $0 }
    return findASCIIFolded(hayBytes, needle: needleBytes) != nil
  }

  private static func findASCIIFolded(_ haystack: [UInt8], needle: [UInt8]) -> Int? {
    guard !needle.isEmpty && haystack.count >= needle.count else { return nil }
    let limit = haystack.count - needle.count
    for i in 0...limit where matchesASCIIFolded(haystack, at: i, needle: needle) {
      return i
    }
    return nil
  }

  private static func findLastASCIIFolded(_ haystack: [UInt8], needle: [UInt8]) -> Int? {
    guard !needle.isEmpty && haystack.count >= needle.count else { return nil }
    var i = haystack.count - needle.count
    while i >= 0 {
      if matchesASCIIFolded(haystack, at: i, needle: needle) { return i }
      i -= 1
    }
    return nil
  }

  private static func matchesASCIIFolded(_ haystack: [UInt8], at offset: Int, needle: [UInt8])
    -> Bool
  {
    guard offset >= 0 && offset + needle.count <= haystack.count else { return false }
    for j in 0..<needle.count {
      let b = haystack[offset + j]
      let lowered = (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
      if lowered != needle[j] { return false }
    }
    return true
  }

  internal static func formatCoord(_ value: Float) -> String {
    guard value.isFinite else { return "0" }
    let d = Double(value)
    if d == 0.0 { return "0" }
    if abs(d) < 1e15 {
      let rounded = d.rounded()
      if abs(d - rounded) < 1e-5 {
        return "\(Int64(rounded))"
      }
      if abs(d) >= 1e-4 {
        let scaled = (d * 1_000_000.0).rounded() / 1_000_000.0
        return String(scaled)
      }
    }
    return String(d)
  }

  private static func sanitizeViewBox(_ raw: SIMD4<Float>) -> SIMD4<Float> {
    let x = raw.x.isFinite ? raw.x : 0
    let y = raw.y.isFinite ? raw.y : 0
    let w = (raw.z.isFinite && raw.z > 0) ? raw.z : 24
    let h = (raw.w.isFinite && raw.w > 0) ? raw.w : 24
    return SIMD4(x, y, w, h)
  }

  private static func defaultLabel(for name: String) -> String {
    var out: [UInt8] = []
    out.reserveCapacity(name.utf8.count)
    for b in name.utf8 {
      if b == 0x2E || b == 0x2D || b == 0x5F {
        out.append(0x20)
      } else {
        out.append(b)
      }
    }
    let trimmed = String(decoding: out, as: UTF8.self).trimmingASCIIWhitespace()
    return trimmed.isEmpty ? name : trimmed
  }
}

/// Pluggable provider of named vector `SymbolIcon` assets.
public protocol SymbolPack: Sendable {
  var packID: String { get }
  func symbol(named name: String) -> SymbolIcon?
  var allSymbolNames: [String] { get }
}

/// Optical stroke-weight calculations matching active `FontWeight` and logical point size.
public enum SymbolMetrics {
  private static let weightStops: [(weight: Float, stroke: Float)] = [
    (100, 1.25),
    (200, 1.425),
    (300, 1.60),
    (400, 2.00),
    (500, 2.15),
    (600, 2.30),
    (700, 2.50),
    (800, 2.70),
    (900, 2.90),
  ]

  /// Computes an optical SVG stroke width scaled monotonically by `weight` (`100...900`),
  /// proportional to `base / 2.0`, and gently compensated for small (`<= 12 pt`) vs display
  /// (`>= 48 pt`) logical point sizes.
  public static func opticalStrokeWidth(
    base: Float = 2.0,
    weight: FontWeight = .regular,
    logicalSize: Float = 16.0
  ) -> Float {
    let safeBase = (base.isFinite && base > 0) ? base : 2.0
    let w = Float(min(max(weight.rawValue, 100), 900))
    let weightStroke = interpolateWeightStroke(w)
    let safeSize = (logicalSize.isFinite && logicalSize > 0) ? logicalSize : 16.0
    let sizeFactor: Float
    if safeSize < 20.0 {
      let t = min(max((20.0 - safeSize) / 8.0, 0.0), 1.0)
      sizeFactor = 1.0 + 0.12 * t
    } else if safeSize > 24.0 {
      let t = min(max((safeSize - 24.0) / 24.0, 0.0), 1.0)
      sizeFactor = 1.0 - 0.12 * t
    } else {
      sizeFactor = 1.0
    }
    return weightStroke * (safeBase * 0.5) * sizeFactor
  }

  private static func interpolateWeightStroke(_ weight: Float) -> Float {
    for idx in 0..<(weightStops.count - 1) {
      let lo = weightStops[idx]
      let hi = weightStops[idx + 1]
      if weight <= hi.weight {
        let t = (weight - lo.weight) / (hi.weight - lo.weight)
        return lo.stroke + t * (hi.stroke - lo.stroke)
      }
    }
    return weightStops[weightStops.count - 1].stroke
  }
}
