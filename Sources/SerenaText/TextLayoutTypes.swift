package import SerenaCore

/// Positioned glyph ready for R8 atlas or Windfoil outline `GPUInstance` emission.
@frozen
package struct PositionedGlyph: BitwiseCopyable, Sendable, Equatable {
  package var glyphID: UInt32
  package var faceID: UInt64
  package var cluster: Int
  package var byteLength: UInt8
  package var x: Float
  package var baselineY: Float
  package var advance: Float
  package var fontSize: Float
  package var color: Color
  package var weight: FontWeight
  package var fontStyle: FontStyle
  package var direction: TextDirection
  package var underline: Bool
  package var strikethrough: Bool

  @inlinable
  package init(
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
package struct TextLine: Sendable, Equatable {
  package var glyphs: [PositionedGlyph]
  package var byteRange: Range<Int>
  package var originX: Float
  package var width: Float
  package var ascent: Float
  package var descent: Float
  package var lineHeight: Float
  package var baselineY: Float
  package var wasTruncated: Bool

  package init(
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
package struct TextLayout: Sendable, Equatable {
  package var lines: [TextLine]
  package var width: Float
  package var height: Float
  package var baseDirection: TextDirection
  package var wasTruncated: Bool
  package var utf8ByteCount: Int
  package var estimatedByteSize: Int

  /// Distance from the top of the text layout box to the first line's typographic baseline, if any.
  package var firstBaseline: Float? { lines.first?.baselineY }

  /// Distance from the top of the text layout box to the last line's typographic baseline, if any.
  package var lastBaseline: Float? { lines.last?.baselineY }

  package init(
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
