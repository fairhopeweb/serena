public import SerenaCore

/// Positioned glyph ready for R8 atlas or Windfoil outline `GPUInstance` emission.
@frozen
public struct PositionedGlyph: BitwiseCopyable, Sendable, Equatable {
  public var glyphID: UInt32
  public var faceID: UInt64
  public var cluster: Int
  public var byteLength: UInt8
  public var x: Float
  public var baselineY: Float
  public var advance: Float
  public var fontSize: Float
  public var color: Color
  public var weight: FontWeight
  public var fontStyle: FontStyle
  public var direction: TextDirection
  public var underline: Bool
  public var strikethrough: Bool

  @inlinable
  public init(
    glyphID: UInt32,
    cluster: Int,
    byteLength: UInt8 = 1,
    x: Float,
    baselineY: Float,
    advance: Float,
    fontSize: Float,
    color: Color,
    weight: FontWeight,
    fontStyle: FontStyle,
    direction: TextDirection = .ltr,
    underline: Bool = false,
    strikethrough: Bool = false,
    faceID: UInt64 = 0
  ) {
    self.glyphID = glyphID
    self.faceID = faceID
    self.cluster = cluster
    self.byteLength = byteLength
    self.x = x
    self.baselineY = baselineY
    self.advance = advance
    self.fontSize = fontSize
    self.color = color
    self.weight = weight
    self.fontStyle = fontStyle
    self.direction = direction
    self.underline = underline
    self.strikethrough = strikethrough
  }
}

/// Single laid-out line of positioned glyphs and vertical metrics.
public struct TextLine: Sendable, Equatable {
  public var glyphs: [PositionedGlyph]
  public var byteRange: Range<Int>
  public var originX: Float
  public var width: Float
  public var ascent: Float
  public var descent: Float
  public var lineHeight: Float
  public var baselineY: Float
  public var wasTruncated: Bool

  public init(
    glyphs: [PositionedGlyph],
    byteRange: Range<Int>,
    width: Float,
    ascent: Float,
    descent: Float,
    lineHeight: Float,
    baselineY: Float,
    wasTruncated: Bool = false,
    originX: Float = 0.0
  ) {
    self.glyphs = glyphs
    self.byteRange = byteRange
    self.originX = originX.isFinite ? originX : 0.0
    self.width = width
    self.ascent = ascent
    self.descent = descent
    self.lineHeight = lineHeight
    self.baselineY = baselineY
    self.wasTruncated = wasTruncated
  }
}

/// Complete wrapped and aligned text layout (tier-2 cached by `TextSystem`).
public struct TextLayout: Sendable, Equatable {
  public var lines: [TextLine]
  public var width: Float
  public var height: Float
  public var baseDirection: TextDirection
  public var wasTruncated: Bool
  public var utf8ByteCount: Int
  public var estimatedByteSize: Int

  /// Distance from the top of the text layout box to the first line's typographic baseline, if any.
  public var firstBaseline: Float? { lines.first?.baselineY }

  /// Distance from the top of the text layout box to the last line's typographic baseline, if any.
  public var lastBaseline: Float? { lines.last?.baselineY }

  public init(
    lines: [TextLine],
    width: Float,
    height: Float,
    baseDirection: TextDirection,
    wasTruncated: Bool,
    utf8ByteCount: Int? = nil
  ) {
    self.lines = lines
    self.width = width
    self.height = height
    self.baseDirection = baseDirection
    self.wasTruncated = wasTruncated
    let inferredBytes = lines.map(\.byteRange.upperBound).max() ?? 0
    self.utf8ByteCount = max(utf8ByteCount ?? inferredBytes, 0)
    let glyphCount = lines.reduce(0) { $0 + $1.glyphs.count }
    self.estimatedByteSize =
      lines.count * MemoryLayout<TextLine>.stride
      + glyphCount * MemoryLayout<PositionedGlyph>.stride
      + 128
  }
}
