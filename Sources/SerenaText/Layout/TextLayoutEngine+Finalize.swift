/// UAX #9 L2 visual reordering, alignment, and `TextLine` finalization.
extension TextLayoutEngine {
  static func finalizeLines(
    rawLines: [RawLine],
    shaped: ShapedParagraph,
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

    var fragments: [TextInlineFragment] = []
    let metrics = InlineTextLayout(
      spans: shaped.paint.spans, metrics: shaped.faceMetrics, fallback: face.metrics)
    for raw in rawLines {
      let line = Self.buildTextLine(
        raw: raw,
        cursorY: cursorY,
        baseDirection: raw.items.first?.glyph.bidi.paragraphDirection ?? raw.fallbackDirection
          ?? baseDirection,
        style: style,
        maxWidth: maxWidth,
        metrics: metrics, lineIndex: lines.count, fragments: &fragments
      )
      maxLineWidth = max(maxLineWidth, line.width)
      cursorY += line.lineHeight
      lines.append(line)
    }

    var layout = TextLayout(
      lines: lines,
      width: maxLineWidth,
      height: cursorY,
      baseDirection: baseDirection,
      wasTruncated: wasTruncated,
      utf8ByteCount: utf8ByteCount
    )
    layout.paint = shaped.paint
    layout.inlineFragments = fragments
    layout.estimatedByteSize += fragments.count * MemoryLayout<TextInlineFragment>.stride
    layout.estimatedByteSize += shaped.paint.spans.count * MemoryLayout<TextSpan>.stride
    return layout
  }

  private static func buildTextLine(
    raw: RawLine,
    cursorY: Float,
    baseDirection: TextDirection,
    style: TextStyle,
    maxWidth: Float?,
    metrics: InlineTextLayout, lineIndex: Int, fragments: inout [TextInlineFragment]
  ) -> TextLine {
    let (orderedItems, order) = Self.reorderLineVisually(raw.items)
    let (ascent, descent, lineHeight) = metrics.lineMetrics(orderedItems, style: style)
    let truncated = raw.wasTruncated || orderedItems.contains(where: \.inlineTruncated)
    let leading = max(lineHeight - (ascent + descent), 0.0) * 0.5
    let baselineY = (cursorY + leading + ascent).rounded()

    let lineWidth = Self.measureLineWidth(orderedItems, extraWordSpacing: raw.extraWordSpacing)
    let xOffset = Self.computeAlignmentOffset(
      alignment: style.alignment,
      direction: baseDirection,
      lineWidth: lineWidth,
      alignWidth: maxWidth ?? lineWidth
    )

    var result = Self.positionGlyphs(
      orderedItems: orderedItems,
      xOffset: xOffset,
      baselineY: baselineY,
      extraWordSpacing: raw.extraWordSpacing,
      fallbackByteOffset: raw.fallbackByteOffset
    )

    // Reuse L2's permutation without retaining an extra navigation array. Formats can be
    // hidden and truncation inserts synthetic glyphs, so those lines use the cluster cursor.
    let indexed =
      !truncated && result.glyphs.count == orderedItems.count
      && result.glyphs.count < UInt32.max
    if indexed {
      for (visual, logical) in order.enumerated() {
        result.glyphs[logical].visualSlot = UInt32(visual)
      }
    }
    let line = TextLine(
      glyphs: result.glyphs,
      byteRange: result.byteRange,
      width: lineWidth,
      ascent: ascent,
      descent: descent,
      lineHeight: lineHeight,
      baselineY: baselineY,
      wasTruncated: truncated,
      originX: xOffset,
      baseDirection: baseDirection,
      indexedClusters: indexed,
      topY: cursorY
    )
    metrics.collect(items: orderedItems, line: line, index: lineIndex, into: &fragments)
    return line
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
      if item.glyph.bidi.hidden { continue }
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
          direction: item.glyph.bidi.direction,
          underline: item.underline,
          strikethrough: item.strikethrough,
          faceID: item.glyph.faceID,
          isSynthetic: item.runIndex < 0,
          penX: penX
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

  /// Every member of a cluster has the same level. Pure Swift positions RTL marks for a
  /// reversed buffer; HarfBuzz already positions each cluster's glyphs in visual order.
  private static func reorderLineVisually(_ items: [StyledItem]) -> ([StyledItem], [Int]) {
    guard items.contains(where: { $0.glyph.bidi.level != 0 }) else { return (items, []) }
    var units = items.map(\.glyph.bidi)
    BidiUnit.resetLine(&units)
    var order = BidiUnit.visualOrder(units)
    var start = 0
    while start < order.count {
      let first = items[order[start]].glyph
      var end = start + 1
      if first.bidi.visualCluster && units[order[start]].direction == .rtl {
        while end < order.count && items[order[end]].runIndex == items[order[start]].runIndex
          && items[order[end]].glyph.cluster == first.cluster
        {
          end += 1
        }
        order[start..<end].reverse()
      }
      start = end
    }
    let ordered = order.map { i in
      var item = items[i]
      item.glyph.bidi = units[i]
      return item
    }
    return (ordered, order)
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
