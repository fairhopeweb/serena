internal import SerenaCore

/// Last-requested paint travels beside cached geometry. Recoloring leaves both cache keys stable.
struct TextPaint: Equatable, Sendable {
  struct Foreground: Equatable, Sendable {
    var color: Color
    var underline: Bool
    var strikethrough: Bool
  }

  let base: Foreground
  let spans: [TextSpan]
  private let ordered: Bool

  init(style: TextStyle = .init(), spans: [TextSpan] = []) {
    base = Foreground(
      color: style.color, underline: style.underline, strikethrough: style.strikethrough)
    self.spans = spans
    ordered = zip(spans, spans.dropFirst()).allSatisfy {
      $0.range.upperBound <= $1.range.lowerBound
    }
  }

  func matches(style: TextStyle, spans: [TextSpan]) -> Bool {
    base.color == style.color && base.underline == style.underline
      && base.strikethrough == style.strikethrough && self.spans == spans
  }

  func foreground(at offset: Int) -> Foreground {
    var result = base
    guard !spans.isEmpty else { return result }
    var start = 0
    if ordered {
      var end = spans.count
      while start < end {
        let mid = start + (end - start) / 2
        if spans[mid].range.upperBound <= offset { start = mid + 1 } else { end = mid }
      }
    }
    for i in start..<spans.count {
      let span = spans[i]
      if ordered && span.range.lowerBound > offset { break }
      guard span.range.contains(offset) else { continue }
      result.color = span.color ?? result.color
      result.underline = span.underline ?? result.underline
      result.strikethrough = span.strikethrough ?? result.strikethrough
    }
    return result
  }

  func hasSameForeground(as other: Self) -> Bool {
    base == other.base && spans.count == other.spans.count
      && zip(spans, other.spans).allSatisfy {
        $0.color == $1.color && $0.underline == $1.underline && $0.strikethrough == $1.strikethrough
      }
  }
}

extension ShapedParagraph {
  func repainted(style: TextStyle, spans: [TextSpan]) -> Self {
    guard !paint.matches(style: style, spans: spans) else { return self }
    let next = TextPaint(style: style, spans: spans)
    var result = self
    result.paint = next
    if !paint.hasSameForeground(as: next) {
      for i in runs.indices {
        let foreground = next.foreground(at: runs[i].textRange.lowerBound)
        result.runs[i].color = foreground.color
        result.runs[i].underline = foreground.underline
        result.runs[i].strikethrough = foreground.strikethrough
      }
    }
    return result
  }
}

extension TextLayout {
  func repainted(style: TextStyle, spans: [TextSpan]) -> Self {
    guard !paint.matches(style: style, spans: spans) else { return self }
    let next = TextPaint(style: style, spans: spans)
    var result = self
    result.paint = next
    if !paint.hasSameForeground(as: next) {
      for i in lines.indices {
        for j in lines[i].glyphs.indices {
          var glyph = lines[i].glyphs[j]
          let foreground = next.foreground(at: glyph.cluster)
          glyph.color = foreground.color
          if !glyph.isSynthetic {
            glyph.flags &= ~6
            if foreground.underline { glyph.flags |= 2 }
            if foreground.strikethrough { glyph.flags |= 4 }
          }
          result.lines[i].glyphs[j] = glyph
        }
      }
    }
    for i in inlineFragments.indices {
      let fragment = inlineFragments[i]
      result.inlineFragments[i].apply(
        spans[fragment.spanIndex].background, line: lines[fragment.lineIndex])
    }
    return result
  }
}
