extension TextSpan {
  var isAtomic: Bool { keepTogether || maxInlineWidth?.isFinite == true }
}

/// A contiguous visual piece of an inline span. Coordinates are logical points, relative to the
/// text origin. A bidirectional or wrapped span may own several pieces.
package struct TextInlineFragment: Sendable, Equatable {
  package let spanIndex: Int
  package let lineIndex: Int
  package internal(set) var rect: SIMD4<Float>
  package internal(set) var attachmentID: UInt64?
  package internal(set) var attachmentRect: SIMD4<Float>?
  package let wasTruncated: Bool
  let textRect: SIMD4<Float>

  mutating func apply(_ decoration: TextSpanDecoration?, line: TextLine) {
    rect = textRect
    guard let decoration else { return }
    if decoration.alignment == .line {
      rect.y = line.topY
      rect.w = line.lineHeight
    }
    if decoration.verticalPadding.isFinite {
      let padding = max(0, decoration.verticalPadding)
      rect.y -= padding
      rect.w += 2 * padding
    }
  }
}

struct InlineTextLayout {
  /// Cap an inline object before paragraph wrapping, with the padding inside its width budget.
  static func prepareInlineItems(
    _ items: [TextLayoutEngine.StyledItem], spans: [TextSpan], width: Float?, style: TextStyle,
    face: SFNTFontFace, faces: [UInt64: SFNTFontFace]
  ) -> [TextLayoutEngine.StyledItem] {
    guard spans.contains(where: { $0.isAtomic || $0.layoutInsets != .init() }) else { return items }
    var result: [TextLayoutEngine.StyledItem] = []
    result.reserveCapacity(items.count)
    var start = 0
    while start < items.count {
      let first = items[start]
      let index = first.glyph.spanIndex
      guard spans.indices.contains(index), !first.glyph.isLineBreak else {
        result.append(first)
        start += 1
        continue
      }
      let span = spans[index]
      var end = start + 1
      while end < items.count && items[end].glyph.spanIndex == index
        && !items[end].glyph.isLineBreak
      {
        end += 1
      }
      var group = Array(items[start..<end])
      let insets = span.layoutInsets
      var leading = safeDimension(insets.leading)
      var trailing = safeDimension(insets.trailing)
      if let cap = span.maxInlineWidth, cap.isFinite {
        let limit = min(safeDimension(cap), width ?? cap.magnitude)
        leading = min(leading, limit)
        trailing = min(trailing, limit - leading)
        let available = limit - leading - trailing
        if group.reduce(0, { $0 + $1.glyph.xAdvance }) > available {
          let resolved = faces[first.glyph.faceID] ?? face
          group = elideInline(
            group, limit: available, span: span, style: style, face: resolved
          )
        }
      }
      if span.isAtomic {
        for i in group.indices { group[i].isAtomic = true }
      }
      if let left = group.firstIndex(where: { !$0.glyph.bidi.hidden }),
        let right = group.lastIndex(where: { !$0.glyph.bidi.hidden })
      {
        group[left].glyph.xAdvance += leading
        group[right].glyph.xAdvance += trailing
        if first.glyph.bidi.direction == .rtl {
          group[right].glyph.xOffset += trailing
        } else {
          group[left].glyph.xOffset += leading
        }
      }
      result.append(contentsOf: group)
      start = end
    }
    return result
  }

  private static func elideInline(
    _ items: [TextLayoutEngine.StyledItem], limit: Float, span: TextSpan, style: TextStyle,
    face: SFNTFontFace
  ) -> [TextLayoutEngine.StyledItem] {
    guard let first = items.first else { return [] }
    var line = TextLayoutEngine.RawLine(
      items: items, extraWordSpacing: 0, wasTruncated: true,
      fallbackByteOffset: first.glyph.cluster)
    var inlineStyle = style
    inlineStyle.letterSpacing = span.letterSpacing ?? style.letterSpacing
    switch span.truncationMode {
    case .tail:
      TextLayoutEngine.applyTailEllipsis(to: &line, maxWidth: limit, style: inlineStyle, face: face)
    case .head:
      TextLayoutEngine.applyHeadEllipsis(to: &line, maxWidth: limit, style: inlineStyle, face: face)
    case .middle:
      TextLayoutEngine.applySingleMiddleEllipsis(
        to: &line, maxWidth: limit, style: inlineStyle, face: face)
    }
    if line.items.reduce(0, { $0 + $1.glyph.xAdvance }) > limit + 1e-4 {
      // Even the ellipsis is wider than the available space. Keep a hit-testable empty box.
      var empty = first
      empty.runIndex = -1
      empty.glyph.glyphID = .max
      empty.glyph.xAdvance = limit
      empty.glyph.bidi.hidden = false
      empty.glyph.byteLength = 0
      line.items = [empty]
    }
    // One source cluster covers the discarded range, including any trimmed whitespace.
    // A font without U+2026 may render that cluster as three dots.
    if let start = line.items.firstIndex(where: { $0.runIndex < 0 }),
      let end = line.items.lastIndex(where: { $0.runIndex < 0 })
    {
      let lower = line.items[..<start].reduce(first.glyph.cluster) {
        max($0, $1.glyph.cluster + $1.glyph.byteLength)
      }
      let upper =
        line.items[(end + 1)...].first?.glyph.cluster
        ?? items.reduce(lower) { max($0, $1.glyph.cluster + $1.glyph.byteLength) }
      for i in start...end {
        line.items[i].glyph.cluster = lower
        line.items[i].glyph.byteLength = i == start ? max(0, upper - lower) : 0
      }
    }
    for i in line.items.indices {
      line.items[i].glyph.spanIndex = first.glyph.spanIndex
      line.items[i].inlineTruncated = true
    }
    return line.items
  }

  private static func safeDimension(_ value: Float) -> Float {
    value.isFinite ? max(0, value) : 0
  }

  let spans: [TextSpan]
  let metrics: [UInt64: FontMetrics]
  let fallback: FontMetrics

  func extents(of item: TextLayoutEngine.StyledItem) -> (ascent: Float, descent: Float) {
    let font = metrics[item.glyph.faceID] ?? fallback
    if item.glyph.glyphID == .max && item.runIndex >= 0,
      spans.indices.contains(item.glyph.spanIndex),
      let attachment = spans[item.glyph.spanIndex].attachment
    {
      let ascent = Self.safeDimension(attachment.ascent)
      let descent = Self.safeDimension(attachment.descent)
      switch attachment.baselineAlignment {
      case .baseline: return (ascent, descent)
      case .xHeightCentered:
        let center = font.xHeight * font.scale(forFontSize: item.fontSize) / 2
        let radius = (ascent + descent) / 2
        return (radius + center, radius - center)
      }
    }
    return (font.ascent(forFontSize: item.fontSize), font.descent(forFontSize: item.fontSize))
  }

  func lineMetrics(
    _ items: [TextLayoutEngine.StyledItem], style: TextStyle
  ) -> (ascent: Float, descent: Float, height: Float) {
    var ascent: Float = 0
    var descent: Float = 0
    var height: Float = 0
    if let minimum = style.editableLineHeight, minimum.isFinite { height = max(0, minimum) }
    if items.isEmpty {
      ascent = fallback.ascent(forFontSize: style.fontSize)
      descent = fallback.descent(forFontSize: style.fontSize)
      height = max(
        height, fallback.lineHeight(forFontSize: style.fontSize, multiple: style.lineHeightMultiple)
      )
    }
    for item in items {
      let font = metrics[item.glyph.faceID] ?? fallback
      let bounds = extents(of: item)
      ascent = max(ascent, bounds.ascent)
      descent = max(descent, bounds.descent)
      height = max(
        height, font.lineHeight(forFontSize: item.fontSize, multiple: style.lineHeightMultiple))
    }
    return (ascent, descent, max(height, ascent + descent))
  }

  func collect(
    items: [TextLayoutEngine.StyledItem], line: TextLine, index: Int,
    into fragments: inout [TextInlineFragment]
  ) {
    guard !spans.isEmpty else { return }
    var start = 0
    var pen = line.originX
    var glyph = 0
    while start < items.count {
      let spanIndex = items[start].glyph.spanIndex
      let left = pen
      var ascent: Float = 0
      var descent: Float = 0
      var box: SIMD4<Float>?
      let span = spans.indices.contains(spanIndex) ? spans[spanIndex] : nil
      let truncated = items[start].inlineTruncated
      repeat {
        let item = items[start]
        start += 1
        if item.glyph.bidi.hidden { continue }
        let placed = line.glyphs[glyph]
        pen += placed.advance
        glyph += 1
        let bounds = extents(of: item)
        ascent = max(ascent, bounds.ascent)
        descent = max(descent, bounds.descent)
        if placed.glyphID == .max && !placed.isSynthetic, let attachment = span?.attachment {
          box = SIMD4(
            placed.x, line.baselineY - bounds.ascent, Self.safeDimension(attachment.width),
            bounds.ascent + bounds.descent)
        }
      } while start < items.count && items[start].glyph.spanIndex == spanIndex
        && !(box != nil && items[start].glyph.glyphID == .max)
      guard let span else { continue }
      let rect = SIMD4(left, line.baselineY - ascent, pen - left, ascent + descent)
      var fragment = TextInlineFragment(
        spanIndex: spanIndex, lineIndex: index, rect: rect,
        attachmentID: box == nil ? nil : span.attachment?.id, attachmentRect: box,
        wasTruncated: truncated, textRect: rect)
      fragment.apply(span.background, line: line)
      fragments.append(fragment)
    }
  }
}
