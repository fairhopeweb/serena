package import SerenaCore

/// Positioned glyph ready for R8 atlas or Windfoil outline `GPUInstance` emission.
@frozen
package struct PositionedGlyph: BitwiseCopyable, Sendable, Equatable {
  package var faceID: UInt64
  package var cluster: Int
  package var byteLength: Int
  package var glyphID: UInt32
  package var x: Float
  package var baselineY: Float
  package var advance: Float
  package var fontSize: Float
  package var color: Color
  package var weight: FontWeight
  package var fontStyle: FontStyle
  // Pack flags so retaining both the typographic pen and the ink origin costs no extra stride.
  @usableFromInline var flags: UInt8
  package var direction: TextDirection { flags & 1 == 0 ? .ltr : .rtl }
  package var underline: Bool { flags & 2 != 0 }
  package var strikethrough: Bool { flags & 4 != 0 }
  package var isSynthetic: Bool { flags & 8 != 0 }
  package let penX: Float

  // The line uses alignment padding as a parallel logical-to-visual permutation. The slot
  // at logical index i identifies glyph i's physical position; .max means identity.
  @usableFromInline var visualSlot: UInt32 = .max

  @inlinable
  package init(
    glyphID: UInt32,
    cluster: Int,
    byteLength: Int = 1,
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
    faceID: UInt64 = 0,
    isSynthetic: Bool = false,
    penX: Float? = nil
  ) {
    self.glyphID = glyphID
    self.faceID = faceID
    self.penX = penX ?? x
    self.cluster = cluster
    self.byteLength = byteLength
    self.x = x
    self.baselineY = baselineY
    self.advance = advance
    self.fontSize = fontSize
    self.color = color
    self.weight = weight
    self.fontStyle = fontStyle
    self.flags =
      direction.rawValue | (underline ? 2 : 0) | (strikethrough ? 4 : 0)
      | (isSynthetic ? 8 : 0)
  }
}

/// Single laid-out line of positioned glyphs and vertical metrics.
package struct TextLine: Sendable, Equatable {
  package internal(set) var glyphs: [PositionedGlyph]
  package var byteRange: Range<Int>
  package var originX: Float
  package var baseDirection: TextDirection
  package var wasTruncated: Bool
  let indexedClusters: Bool
  let topY: Float
  package var width: Float
  package var ascent: Float
  package var descent: Float
  package var lineHeight: Float
  package var baselineY: Float

  package init(
    glyphs: [PositionedGlyph],
    byteRange: Range<Int>,
    width: Float,
    ascent: Float,
    descent: Float,
    lineHeight: Float,
    baselineY: Float,
    wasTruncated: Bool = false,
    originX: Float = 0.0,
    baseDirection: TextDirection = .ltr,
    indexedClusters: Bool = false,
    topY: Float = -1
  ) {
    self.glyphs = glyphs
    self.indexedClusters = indexedClusters
    self.topY = topY
    self.byteRange = byteRange
    self.baseDirection = baseDirection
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
  package internal(set) var lines: [TextLine]
  package internal(set) var inlineFragments: [TextInlineFragment] = []
  var paint = TextPaint()
  package var width: Float
  package var height: Float
  package var baseDirection: TextDirection
  package var wasTruncated: Bool
  let indexedHeights: Bool
  package let utf8ByteCount: Int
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
    var glyphCount = 0
    var bytes = max(utf8ByteCount ?? 0, 0)
    var validHeights = true
    for line in lines {
      bytes = max(bytes, line.byteRange.upperBound)
      glyphCount += line.glyphs.count
      if line.topY < 0 || !line.lineHeight.isFinite || line.lineHeight <= 0 {
        validHeights = false
      }
    }
    self.indexedHeights = validHeights
    self.utf8ByteCount = bytes
    self.estimatedByteSize =
      lines.count * MemoryLayout<TextLine>.stride
      + glyphCount * MemoryLayout<PositionedGlyph>.stride
      + 128
  }
}
