public import SerenaCore

/// Numeric CSS-compatible font weight in the range `100...900`.
@frozen
public struct FontWeight: BitwiseCopyable, Sendable, Equatable, Hashable, Comparable {
  public var rawValue: UInt16

  @inlinable
  public init(rawValue: UInt16) {
    self.rawValue = min(max(rawValue, 100), 900)
  }

  @inlinable public static var thin: Self { Self(rawValue: 100) }
  @inlinable public static var extraLight: Self { Self(rawValue: 200) }
  @inlinable public static var light: Self { Self(rawValue: 300) }
  @inlinable public static var regular: Self { Self(rawValue: 400) }
  @inlinable public static var medium: Self { Self(rawValue: 500) }
  @inlinable public static var semiBold: Self { Self(rawValue: 600) }
  @inlinable public static var bold: Self { Self(rawValue: 700) }
  @inlinable public static var extraBold: Self { Self(rawValue: 800) }
  @inlinable public static var black: Self { Self(rawValue: 900) }

  @inlinable
  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

/// Visual slant style of a font face.
@frozen
public enum FontStyle: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case normal = 0
  case italic = 1
  case oblique = 2
}

/// Horizontal paragraph alignment relative to base text direction.
@frozen
public enum TextAlignment: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case leading = 0
  case trailing = 1
  case center = 2
  case justified = 3
}

/// Requested paragraph base direction (`auto` uses UAX #9 first-strong detection).
@frozen
public enum BaseDirection: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case auto = 0
  case ltr = 1
  case rtl = 2
}

/// Resolved bidirectional flow direction for a paragraph or run.
@frozen
public enum TextDirection: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case ltr = 0
  case rtl = 1
}

/// Rendering path used when emitting `GPUInstance` glyph quads.
@frozen
public enum GlyphRenderMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// CPU-rasterized R8 coverage atlas (`PrimitiveKind.glyph` with `radii.w == 0`).
  case atlasR8 = 0
  /// Resolution-independent GPU Windfoil quadratic outline (`radii.w > 0`).
  case windfoilOutline = 1
}

/// Selects the outline record identifier packed into `GPUInstance.border.x` for Windfoil glyphs.
@frozen
public enum OutlineIndexMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Index into `SerenaRef.WindfoilOutlineStore.records` (for `SerenaRefBackend`).
  case referenceStoreIndex = 0
  /// Absolute texel offset into `WindfoilPackedStore.texels` (for `ShadersWGSL.outlineWGSL`).
  case packedTexelOffset = 1
}

/// Four-character OpenType variation axis tag (such as `"wght"`, `"wdth"`, `"opsz"`).
@frozen
public struct FontVariationAxisTag: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var rawValue: UInt32

  @inlinable
  public init(rawValue: UInt32) {
    self.rawValue = rawValue
  }

  public init(_ fourCC: String) {
    var bytes: [UInt8] = [0x20, 0x20, 0x20, 0x20]
    var idx = 0
    for b in fourCC.utf8 {
      guard idx < 4 else { break }
      bytes[idx] = b
      idx += 1
    }
    self.rawValue =
      (UInt32(bytes[0]) << 24)
      | (UInt32(bytes[1]) << 16)
      | (UInt32(bytes[2]) << 8)
      | UInt32(bytes[3])
  }

  public var stringValue: String {
    let bytes: [UInt8] = [
      UInt8((rawValue >> 24) & 0xFF),
      UInt8((rawValue >> 16) & 0xFF),
      UInt8((rawValue >> 8) & 0xFF),
      UInt8(rawValue & 0xFF),
    ]
    return String(decoding: bytes, as: UTF8.self)
  }

  @inlinable public static var weight: Self { Self(rawValue: 0x7767_6874) }
  @inlinable public static var width: Self { Self(rawValue: 0x7764_7468) }
  @inlinable public static var opticalSize: Self { Self(rawValue: 0x6F70_737A) }
  @inlinable public static var italic: Self { Self(rawValue: 0x6974_616C) }
  @inlinable public static var slant: Self { Self(rawValue: 0x736C_6E74) }
}

/// Design-space variation axis declared in a variable font's `fvar` table.
@frozen
public struct FontVariationAxis: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var tag: FontVariationAxisTag
  public var minValue: Float
  public var defaultValue: Float
  public var maxValue: Float

  @inlinable
  public init(
    tag: FontVariationAxisTag,
    minValue: Float,
    defaultValue: Float,
    maxValue: Float
  ) {
    self.tag = tag
    self.minValue = minValue
    self.defaultValue = defaultValue
    self.maxValue = maxValue
  }
}

/// User-space design coordinate targeting a single OpenType variation axis.
@frozen
public struct FontVariationCoord: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var tag: FontVariationAxisTag
  public var value: Float

  @inlinable
  public init(tag: FontVariationAxisTag, value: Float) {
    self.tag = tag
    self.value = value
  }
}

/// Strategy used when truncating text that exceeds its line or width limit.
@frozen
public enum TruncationMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case head = 0
  case middle = 1
  case tail = 2
}

/// Paragraph-level typography and layout styling.
public struct TextStyle: Sendable, Equatable, Hashable {
  public var fontFamily: String
  public var fontSize: Float
  public var weight: FontWeight
  public var style: FontStyle
  public var color: Color
  public var lineHeightMultiple: Float
  public var letterSpacing: Float
  public var alignment: TextAlignment
  public var direction: BaseDirection
  public var maxLines: Int?
  public var truncationMode: TruncationMode
  public var minimumScaleFactor: Float
  public var baselineOffset: Float
  public var underline: Bool
  public var strikethrough: Bool
  public var useKnuthPlass: Bool
  public var fontWidth: Float
  public var variationCoords: [FontVariationCoord]

  public init(
    fontFamily: String = "SerenaSans",
    fontSize: Float = 16.0,
    weight: FontWeight = .regular,
    style: FontStyle = .normal,
    color: Color = .black,
    lineHeightMultiple: Float = 1.25,
    letterSpacing: Float = 0.0,
    alignment: TextAlignment = .leading,
    direction: BaseDirection = .auto,
    maxLines: Int? = nil,
    truncationMode: TruncationMode = .tail,
    minimumScaleFactor: Float = 1.0,
    baselineOffset: Float = 0.0,
    underline: Bool = false,
    strikethrough: Bool = false,
    useKnuthPlass: Bool = false,
    fontWidth: Float = 100.0,
    variationCoords: [FontVariationCoord] = []
  ) {
    self.fontFamily = fontFamily
    self.fontSize = fontSize
    self.weight = weight
    self.style = style
    self.color = color
    self.lineHeightMultiple = lineHeightMultiple
    self.letterSpacing = letterSpacing
    self.alignment = alignment
    self.direction = direction
    self.maxLines = maxLines
    self.truncationMode = truncationMode
    self.minimumScaleFactor = Self.sanitizeMinimumScaleFactor(minimumScaleFactor)
    self.baselineOffset = baselineOffset.isFinite ? baselineOffset : 0.0
    self.underline = underline
    self.strikethrough = strikethrough
    self.useKnuthPlass = useKnuthPlass
    self.fontWidth = fontWidth
    self.variationCoords = variationCoords
  }

  /// Sanitizes a minimum scale factor into `[0.05, 1.0]` (defaulting non-finite or `<= 0`
  /// to `1.0`).
  public static func sanitizeMinimumScaleFactor(_ value: Float) -> Float {
    guard value.isFinite && value > 0.0 else {
      return 1.0
    }
    return min(max(value, 0.05), 1.0)
  }
}

/// Inline rich-text style override over a UTF-8 byte range of the source string.
public struct TextSpan: Sendable, Equatable, Hashable {
  public var range: Range<Int>
  public var color: Color?
  public var fontSize: Float?
  public var weight: FontWeight?
  public var style: FontStyle?
  public var underline: Bool?
  public var strikethrough: Bool?
  public var letterSpacing: Float?

  public init(
    range: Range<Int>,
    color: Color? = nil,
    fontSize: Float? = nil,
    weight: FontWeight? = nil,
    style: FontStyle? = nil,
    underline: Bool? = nil,
    strikethrough: Bool? = nil,
    letterSpacing: Float? = nil
  ) {
    self.range = range
    self.color = color
    self.fontSize = fontSize
    self.weight = weight
    self.style = style
    self.underline = underline
    self.strikethrough = strikethrough
    self.letterSpacing = letterSpacing
  }
}

/// Single quadratic Bezier curve segment `(p0, p1, p2)` in y-up font design units.
@frozen
public struct QuadraticSegment: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var p0: SIMD2<Float>
  public var p1: SIMD2<Float>
  public var p2: SIMD2<Float>

  @inlinable
  public init(p0: SIMD2<Float>, p1: SIMD2<Float>, p2: SIMD2<Float>) {
    self.p0 = p0
    self.p1 = p1
    self.p2 = p2
  }

  /// Creates a straight-line segment encoded as a degenerate quadratic Bezier.
  @inlinable
  public static func line(from start: SIMD2<Float>, to end: SIMD2<Float>) -> Self {
    Self(p0: start, p1: (start + end) * 0.5, p2: end)
  }
}

/// Axis-aligned bounding box of a glyph outline in y-up font units.
@frozen
public struct OutlineBounds: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var minX: Float
  public var minY: Float
  public var maxX: Float
  public var maxY: Float

  @inlinable
  public init(minX: Float, minY: Float, maxX: Float, maxY: Float) {
    self.minX = minX
    self.minY = minY
    self.maxX = maxX
    self.maxY = maxY
  }

  @inlinable public static var zero: Self { Self(minX: 0, minY: 0, maxX: 0, maxY: 0) }
  @inlinable public var width: Float { max(maxX - minX, 0) }
  @inlinable public var height: Float { max(maxY - minY, 0) }
  @inlinable public var isEmpty: Bool { maxX <= minX || maxY <= minY }
}

/// Closed quadratic Bezier contours and horizontal metrics for a single glyph in font units.
public struct GlyphOutline: Sendable, Equatable {
  public var glyphID: UInt32
  public var contours: [[QuadraticSegment]]
  public var advanceWidth: Float
  public var leftSideBearing: Float
  public var bounds: OutlineBounds

  public init(
    glyphID: UInt32,
    contours: [[QuadraticSegment]],
    advanceWidth: Float,
    leftSideBearing: Float = 0,
    bounds: OutlineBounds? = nil
  ) {
    self.glyphID = glyphID
    self.contours = contours
    self.advanceWidth = advanceWidth
    self.leftSideBearing = leftSideBearing
    self.bounds = bounds ?? Self.computeBounds(of: contours)
  }

  @inlinable
  public var isEmpty: Bool {
    contours.allSatisfy(\.isEmpty)
  }

  public static func computeBounds(of contours: [[QuadraticSegment]]) -> OutlineBounds {
    var minX = Float.greatestFiniteMagnitude
    var minY = Float.greatestFiniteMagnitude
    var maxX = -Float.greatestFiniteMagnitude
    var maxY = -Float.greatestFiniteMagnitude
    var found = false
    for contour in contours {
      for seg in contour {
        found = true
        minX = min(minX, min(seg.p0.x, min(seg.p1.x, seg.p2.x)))
        minY = min(minY, min(seg.p0.y, min(seg.p1.y, seg.p2.y)))
        maxX = max(maxX, max(seg.p0.x, max(seg.p1.x, seg.p2.x)))
        maxY = max(maxY, max(seg.p0.y, max(seg.p1.y, seg.p2.y)))
      }
    }
    guard found else { return .zero }
    return OutlineBounds(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
  }
}

/// Vertical and design-grid metrics of a font face in font units (y-up).
@frozen
public struct FontMetrics: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var unitsPerEm: UInt16
  public var ascender: Float
  public var descender: Float
  public var lineGap: Float
  public var xHeight: Float
  public var capHeight: Float
  public var underlinePosition: Float
  public var underlineThickness: Float
  public var isMonospace: Bool

  @inlinable
  public init(
    unitsPerEm: UInt16,
    ascender: Float,
    descender: Float,
    lineGap: Float = 0,
    xHeight: Float = 0,
    capHeight: Float = 0,
    underlinePosition: Float = -100,
    underlineThickness: Float = 50,
    isMonospace: Bool = false
  ) {
    self.unitsPerEm = max(unitsPerEm, 1)
    let safeAsc = ascender.isFinite ? ascender : 800
    let safeDesc = descender.isFinite ? descender : -200
    let safeGap = lineGap.isFinite ? lineGap : 0
    self.ascender = safeAsc
    self.descender = safeDesc
    self.lineGap = safeGap
    self.xHeight = (xHeight.isFinite && xHeight > 0) ? xHeight : safeAsc * 0.625
    self.capHeight = (capHeight.isFinite && capHeight > 0) ? capHeight : safeAsc * 0.875
    self.underlinePosition = underlinePosition.isFinite ? underlinePosition : -100
    self.underlineThickness =
      (underlineThickness.isFinite && underlineThickness > 0)
      ? underlineThickness : 50
    self.isMonospace = isMonospace
  }

  @inlinable
  public func scale(forFontSize fontSize: Float) -> Float {
    guard fontSize.isFinite && fontSize > 0.0 else { return 0.0 }
    return fontSize / Float(unitsPerEm)
  }

  @inlinable
  public func ascent(forFontSize fontSize: Float) -> Float {
    ascender * scale(forFontSize: fontSize)
  }

  @inlinable
  public func descent(forFontSize fontSize: Float) -> Float {
    abs(descender) * scale(forFontSize: fontSize)
  }

  @inlinable
  public func lineHeight(forFontSize fontSize: Float, multiple: Float = 1.0) -> Float {
    let safeSize = (fontSize.isFinite && fontSize > 0.0) ? fontSize : 0.0
    let safeMult = (multiple.isFinite && multiple > 0.0) ? max(multiple, 0.5) : 1.0
    let base = (ascender - descender + lineGap) * scale(forFontSize: safeSize)
    return max(base * safeMult, safeSize * 0.5)
  }
}

/// Pure-Swift font face interface shared by SFNT binary fonts and embedded vector fonts.
public protocol FontFace: Sendable {
  var familyName: String { get }
  var styleName: String { get }
  var faceID: UInt64 { get }
  var weight: FontWeight { get }
  var fontStyle: FontStyle { get }
  var metrics: FontMetrics { get }
  var glyphCount: Int { get }
  var rawFontBytes: [UInt8]? { get }
  var hasRawFontData: Bool { get }
  var hasColorGlyphs: Bool { get }

  func glyphID(for scalar: Unicode.Scalar) -> UInt32
  func advanceWidth(for glyphID: UInt32) -> Float
  func leftSideBearing(for glyphID: UInt32) -> Float
  func kerning(left: UInt32, right: UInt32) -> Float
  func outline(for glyphID: UInt32) -> GlyphOutline?
  func colorGlyph(
    for glyphID: UInt32,
    pixelSize: Float,
    foregroundColor: Color
  ) -> ColorGlyphBitmap?
  func withRawFontSpan<R>(_ body: (Span<UInt8>) -> R) -> R?
}

extension FontFace {
  public var rawFontBytes: [UInt8]? { nil }
  public var hasRawFontData: Bool { rawFontBytes.map { !$0.isEmpty } ?? false }
  public var hasColorGlyphs: Bool { false }

  public func colorGlyph(
    for glyphID: UInt32,
    pixelSize: Float,
    foregroundColor: Color
  ) -> ColorGlyphBitmap? {
    nil
  }

  public func withRawFontSpan<R>(_ body: (Span<UInt8>) -> R) -> R? {
    guard let bytes = rawFontBytes, !bytes.isEmpty else { return nil }
    return body(bytes.span)
  }
}
