/// UAX #9 L2 visual reordering, alignment, and `TextLine` finalization.
extension TextLayoutEngine {
  static func finalizeLines(
    rawLines: [RawLine],
    baseDirection: TextDirection,
    style: TextStyle,
    maxWidth: Float?,
    face: SFNTFontFace,
    wasTruncated: Bool,
    utf8ByteCount: Int
  ) -> TextLayout {
    var lines: [TextLine] = []
    lines.reserveCapacity(rawLines.count)
    var maxLineWidth: Float = 0.0
    var cursorY: Float = 0.0

    for raw in rawLines {
      let line = Self.buildTextLine(
        raw: raw,
        cursorY: cursorY,
        baseDirection: baseDirection,
        style: style,
        maxWidth: maxWidth,
        face: face
      )
      maxLineWidth = max(maxLineWidth, line.width)
      cursorY += line.lineHeight
      lines.append(line)
    }

    return TextLayout(
      lines: lines,
      width: maxLineWidth,
      height: cursorY,
      baseDirection: baseDirection,
      wasTruncated: wasTruncated,
      utf8ByteCount: utf8ByteCount
    )
  }

  private static func buildTextLine(
    raw: RawLine,
    cursorY: Float,
    baseDirection: TextDirection,
    style: TextStyle,
    maxWidth: Float?,
    face: SFNTFontFace
  ) -> TextLine {
    let orderedItems = Self.reorderLineVisually(raw.items, baseDirection: baseDirection)
    let maxFontSize = orderedItems.map(\.fontSize).max() ?? style.fontSize
    let ascent = face.metrics.ascent(forFontSize: maxFontSize)
    let descent = face.metrics.descent(forFontSize: maxFontSize)
    let lineHeight = face.metrics.lineHeight(
      forFontSize: maxFontSize,
      multiple: style.lineHeightMultiple
    )
    let leading = max(lineHeight - (ascent + descent), 0.0) * 0.5
    let baselineY = (cursorY + leading + ascent).rounded()

    let lineWidth = Self.measureLineWidth(orderedItems, extraWordSpacing: raw.extraWordSpacing)
    let xOffset = Self.computeAlignmentOffset(
      alignment: style.alignment,
      direction: baseDirection,
      lineWidth: lineWidth,
      alignWidth: maxWidth ?? lineWidth
    )

    let (positioned, byteRange) = Self.positionGlyphs(
      orderedItems: orderedItems,
      xOffset: xOffset,
      baselineY: baselineY,
      extraWordSpacing: raw.extraWordSpacing,
      fallbackByteOffset: raw.fallbackByteOffset
    )

    return TextLine(
      glyphs: positioned,
      byteRange: byteRange,
      width: lineWidth,
      ascent: ascent,
      descent: descent,
      lineHeight: lineHeight,
      baselineY: baselineY,
      wasTruncated: raw.wasTruncated,
      originX: xOffset
    )
  }

  private static func positionGlyphs(
    orderedItems: [StyledItem],
    xOffset: Float,
    baselineY: Float,
    extraWordSpacing: Float,
    fallbackByteOffset: Int
  ) -> (glyphs: [PositionedGlyph], byteRange: Range<Int>) {
    var positioned: [PositionedGlyph] = []
    positioned.reserveCapacity(orderedItems.count)
    var penX = xOffset
    var minByte = Int.max
    var maxByte = 0
    for item in orderedItems {
      var adv = item.glyph.xAdvance
      if item.isJustifiableGap {
        adv += extraWordSpacing
      }
      if item.glyph.byteLength > 0 {
        minByte = min(minByte, item.glyph.cluster)
        maxByte = max(maxByte, item.glyph.cluster + Int(item.glyph.byteLength))
      }
      positioned.append(
        PositionedGlyph(
          glyphID: item.glyph.glyphID,
          cluster: item.glyph.cluster,
          byteLength: item.glyph.byteLength,
          x: penX + item.glyph.xOffset,
          baselineY: baselineY - item.glyph.yOffset,
          advance: adv,
          fontSize: item.fontSize,
          color: item.color,
          weight: item.weight,
          fontStyle: item.fontStyle,
          direction: item.direction,
          underline: item.underline,
          strikethrough: item.strikethrough,
          faceID: item.glyph.faceID
        )
      )
      penX += adv
    }
    let byteRange =
      minByte <= maxByte
      ? (minByte..<maxByte)
      : (fallbackByteOffset..<fallbackByteOffset)
    return (positioned, byteRange)
  }

  private static func measureLineWidth(
    _ items: [StyledItem],
    extraWordSpacing: Float
  ) -> Float {
    var width: Float = 0.0
    for item in items {
      var adv = item.glyph.xAdvance
      if item.isJustifiableGap {
        adv += extraWordSpacing
      }
      width += adv
    }
    return width
  }

  /// UAX #9 L2 visual reordering for a single wrapped line: reverses glyphs inside every RTL run,
  /// and reverses directional run order when `baseDirection == .rtl`.
  private static func reorderLineVisually(
    _ items: [StyledItem],
    baseDirection: TextDirection
  ) -> [StyledItem] {
    guard !items.isEmpty else { return [] }
    var groups: [(direction: TextDirection, items: [StyledItem])] = []
    var currentDir = items[0].direction
    var current: [StyledItem] = [items[0]]
    for item in items.dropFirst() {
      if item.direction == currentDir {
        current.append(item)
      } else {
        groups.append((currentDir, currentDir == .rtl ? Array(current.reversed()) : current))
        currentDir = item.direction
        current = [item]
      }
    }
    groups.append((currentDir, currentDir == .rtl ? Array(current.reversed()) : current))
    if baseDirection == .rtl {
      groups.reverse()
    }
    var out: [StyledItem] = []
    out.reserveCapacity(items.count)
    for group in groups {
      out.append(contentsOf: group.items)
    }
    return out
  }

  private static func computeAlignmentOffset(
    alignment: TextAlignment,
    direction: TextDirection,
    lineWidth: Float,
    alignWidth: Float
  ) -> Float {
    let slack = max(alignWidth - lineWidth, 0.0)
    switch alignment {
    case .leading:
      return direction == .rtl ? slack : 0.0
    case .trailing:
      return direction == .rtl ? 0.0 : slack
    case .center:
      return slack * 0.5
    case .justified:
      return direction == .rtl ? slack : 0.0
    }
  }
}
