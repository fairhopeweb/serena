/// Axis-aligned rectangle in local text-layout coordinates (origin top-left, y-down).
@frozen
package struct TextRect: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var x: Float
  package var y: Float
  package var width: Float
  package var height: Float

  @inlinable
  package init(x: Float, y: Float, width: Float, height: Float) {
    self.x = x.isFinite ? x : 0.0
    self.y = y.isFinite ? y : 0.0
    self.width = (width.isFinite && width >= 0.0) ? width : 0.0
    self.height = (height.isFinite && height >= 0.0) ? height : 0.0
  }

  @inlinable package static var zero: Self { Self(x: 0, y: 0, width: 0, height: 0) }
  @inlinable package var minX: Float { x }
  @inlinable package var minY: Float { y }
  @inlinable package var maxX: Float { x + width }
  @inlinable package var maxY: Float { y + height }
  @inlinable package var isEmpty: Bool { width <= 0.0 || height <= 0.0 }
}

/// Interactive hit-testing, caret placement, visual selection geometry, and word/line selection.
extension TextLayout {
  private static let emptyLineSelectionWidth: Float = 4.0

  struct ClusterCell {
    var byteStart: Int
    var byteEnd: Int
    var minX: Float
    var maxX: Float
    var direction: TextDirection
    var glyphs: Range<Int>

    var midX: Float { minX + (maxX - minX) * 0.5 }
    var leadingEdgeX: Float { direction == .rtl ? maxX : minX }
    var trailingEdgeX: Float { direction == .rtl ? minX : maxX }
    var leadingCaret: TextCaret { TextCaret(byteOffset: byteStart) }
    var trailingCaret: TextCaret { TextCaret(byteOffset: byteEnd, affinity: .upstream) }
    var leftCaret: TextCaret { direction == .rtl ? trailingCaret : leadingCaret }
    var rightCaret: TextCaret { direction == .rtl ? leadingCaret : trailingCaret }
  }

  private enum WordClass: Equatable {
    case word
    case whitespace
    case newline
    case punctuation
  }

  /// Returns the UTF-8 byte start offset of the glyph cluster strictly containing `point`, or `nil`
  /// when `point` falls outside every line or glyph box (used for glyph-accurate inline link hits).
  package func characterByteOffset(
    at point: SIMD2<Float>,
    defaultLineHeight: Float = 16.0
  ) -> Int? {
    guard point.x.isFinite && point.y.isFinite, !lines.isEmpty else {
      return nil
    }
    let safeDefaultH =
      (defaultLineHeight.isFinite && defaultLineHeight > 0.0) ? defaultLineHeight : 16.0
    let index = lineIndex(forY: point.y, defaultLineHeight: safeDefaultH)
    let line = lines[index]
    let top = lineTopY(at: index, defaultLineHeight: safeDefaultH)
    guard point.y >= top,
      point.y < top + Self.sanitizedLineHeight(line.lineHeight, fallback: safeDefaultH)
    else { return nil }
    for cell in ClusterCursor(line) {
      guard cell.maxX > cell.minX else { continue }
      if point.x >= cell.minX && point.x < cell.maxX {
        return clampByteOffset(cell.byteStart)
      }
    }
    return nil
  }

  /// Maps local `(x, y)` in text-layout coordinates to the closest valid UTF-8 cluster byte offset
  /// in `0...utf8ByteCount`.
  package func hitTest(point: SIMD2<Float>, defaultLineHeight: Float = 16.0) -> Int {
    hitTestCaret(point: point, defaultLineHeight: defaultLineHeight).byteOffset
  }

  package func hitTestCaret(point: SIMD2<Float>, defaultLineHeight: Float = 16) -> TextCaret {
    guard point.x.isFinite && point.y.isFinite, !lines.isEmpty else {
      return TextCaret(byteOffset: 0)
    }
    let safeDefaultH =
      (defaultLineHeight.isFinite && defaultLineHeight > 0.0) ? defaultLineHeight : 16.0
    let line = lines[lineIndex(forY: point.y, defaultLineHeight: safeDefaultH)]
    return hitTestCaret(x: point.x, in: line)
  }

  func hitTestCaret(x: Float, in line: TextLine) -> TextCaret {
    var previous: ClusterCell?
    for cell in ClusterCursor(line) where cell.maxX > cell.minX {
      if x < cell.minX {
        if let previous, x - previous.maxX <= cell.minX - x { return previous.rightCaret }
        return cell.leftCaret
      }
      if x < cell.maxX { return x < cell.midX ? cell.leftCaret : cell.rightCaret }
      previous = cell
    }
    return previous?.rightCaret ?? TextCaret(byteOffset: line.byteRange.lowerBound)
  }

  /// Returns the visual caret rectangle `(x, y, caretWidth, lineHeight)` for any UTF-8 byte offset
  /// clamped to `0...utf8ByteCount`.
  package func caretRect(
    forByteOffset offset: Int,
    caretWidth: Float = 1.5,
    defaultLineHeight: Float = 16.0
  ) -> TextRect {
    caretRect(
      for: TextCaret(byteOffset: offset), caretWidth: caretWidth,
      defaultLineHeight: defaultLineHeight)
  }

  package func caretRect(
    for caret: TextCaret, caretWidth: Float = 1.5, defaultLineHeight: Float = 16
  ) -> TextRect {
    let safeCaretWidth = (caretWidth.isFinite && caretWidth >= 0.0) ? caretWidth : 1.5
    let safeDefaultH =
      (defaultLineHeight.isFinite && defaultLineHeight > 0.0) ? defaultLineHeight : 16.0
    guard !lines.isEmpty else {
      return TextRect(x: 0.0, y: 0.0, width: safeCaretWidth, height: safeDefaultH)
    }
    let clamped = clampByteOffset(caret.byteOffset)
    let idx = lineIndex(forByteOffset: clamped, affinity: caret.affinity)
    let line = lines[idx]
    let topY = lineTopY(at: idx, defaultLineHeight: safeDefaultH)
    let lineH = Self.sanitizedLineHeight(line.lineHeight, fallback: safeDefaultH)
    let xPos = Self.anchor(for: caret, in: line).x
    return TextRect(x: xPos, y: topY, width: safeCaretWidth, height: lineH)
  }

  /// Returns contiguous visual selection highlight rectangles per covered line, splitting cleanly
  /// across non-contiguous mixed LTR/RTL runs and marking covered empty lines with a narrow bar.
  package func selectionRects(
    for range: Range<Int>,
    defaultLineHeight: Float = 16.0
  ) -> [TextRect] {
    let safeDefaultH =
      (defaultLineHeight.isFinite && defaultLineHeight > 0.0) ? defaultLineHeight : 16.0
    let start = clampByteOffset(range.lowerBound)
    let end = clampByteOffset(range.upperBound)
    guard start < end, !lines.isEmpty else { return [] }

    var rects: [TextRect] = []
    var topY: Float = 0.0
    for line in lines {
      let lineH = Self.sanitizedLineHeight(line.lineHeight, fallback: safeDefaultH)
      var cursor = ClusterCursor(line)
      if cursor.next() == nil {
        let pos = line.byteRange.lowerBound
        if start <= pos && pos < end {
          let xPos = line.originX.isFinite ? line.originX : 0.0
          rects.append(
            TextRect(
              x: xPos,
              y: topY,
              width: Self.emptyLineSelectionWidth,
              height: lineH
            )
          )
        }
      } else {
        Self.appendLineSelectionRects(
          cells: ClusterCursor(line),
          selectionStart: start,
          selectionEnd: end,
          topY: topY,
          lineHeight: lineH,
          into: &rects
        )
      }
      topY += lineH
    }
    return rects
  }

  /// Returns the UTF-8 byte range of the laid-out line containing `offset` (for triple-click).
  package func lineRange(atByteOffset offset: Int) -> Range<Int> {
    guard !lines.isEmpty else { return 0..<0 }
    return lineRange(for: TextCaret(byteOffset: offset))
  }

  package func lineRange(for caret: TextCaret) -> Range<Int> {
    guard !lines.isEmpty else { return 0..<0 }
    let clamped = clampByteOffset(caret.byteOffset)
    return lines[lineIndex(forByteOffset: clamped, affinity: caret.affinity)].byteRange
  }

  /// Returns the UTF-8 word byte range at `offset` in `text` (for double-click word selection).
  ///
  /// Groups alphanumeric/underscore runs, punctuation/symbol runs, or horizontal whitespace runs
  /// on extended grapheme cluster boundaries so multi-byte UTF-8 scalars and ZWJ emoji never split.
  package static func wordRange(atByteOffset offset: Int, in text: String) -> Range<Int> {
    let utf8 = text.utf8
    let totalBytes = utf8.count
    guard totalBytes > 0 else { return 0..<0 }

    let clamped = min(max(offset, 0), totalBytes)
    let clusterStart: String.Index
    if clamped >= totalBytes {
      clusterStart = text.index(before: text.endIndex)
    } else {
      clusterStart = Self.graphemeStartIndex(atUTF8Offset: clamped, in: text)
    }

    let kind = Self.classifyWordCharacter(text[clusterStart])
    var runStart = clusterStart
    var runEnd = text.index(after: clusterStart)
    if kind != .newline {
      while runStart > text.startIndex {
        let prev = text.index(before: runStart)
        if Self.classifyWordCharacter(text[prev]) != kind { break }
        runStart = prev
      }
      while runEnd < text.endIndex {
        if Self.classifyWordCharacter(text[runEnd]) != kind { break }
        runEnd = text.index(after: runEnd)
      }
    }

    let startByte = utf8.distance(from: utf8.startIndex, to: runStart)
    let endByte = utf8.distance(from: utf8.startIndex, to: runEnd)
    return startByte..<endByte
  }
}

extension TextLayout {
  func clampByteOffset(_ offset: Int) -> Int {
    min(max(offset, 0), utf8ByteCount)
  }

  private func lineIndex(forY y: Float, defaultLineHeight: Float) -> Int {
    if y < 0.0 { return 0 }
    if indexedHeights { return precedingLine { $0.topY <= y } }
    var topY: Float = 0.0
    for idx in 0..<lines.count {
      let lineH = Self.sanitizedLineHeight(lines[idx].lineHeight, fallback: defaultLineHeight)
      let bottomY = topY + lineH
      if y < bottomY {
        return idx
      }
      topY = bottomY
    }
    return lines.count - 1
  }

  func lineIndex(forByteOffset offset: Int, affinity: TextCaretAffinity = .downstream) -> Int {
    let index = precedingLine { $0.byteRange.lowerBound <= offset }
    if affinity == .upstream && index > 0 && lines[index - 1].byteRange.upperBound == offset {
      return index - 1
    }
    return index
  }

  private func precedingLine(_ predicate: (TextLine) -> Bool) -> Int {
    var low = 0
    var high = lines.count
    while low < high {
      let mid = (low + high) / 2
      if predicate(lines[mid]) { low = mid + 1 } else { high = mid }
    }
    return max(low - 1, 0)
  }

  func lineTopY(at index: Int, defaultLineHeight: Float) -> Float {
    if indexedHeights { return lines[index].topY }
    var topY: Float = 0.0
    for idx in 0..<index {
      topY += Self.sanitizedLineHeight(lines[idx].lineHeight, fallback: defaultLineHeight)
    }
    return topY
  }

  static func sanitizedLineHeight(_ value: Float, fallback: Float) -> Float {
    (value.isFinite && value > 0.0) ? value : fallback
  }

  private static func appendLineSelectionRects(
    cells: ClusterCursor,
    selectionStart: Int,
    selectionEnd: Int,
    topY: Float,
    lineHeight: Float,
    into out: inout [TextRect]
  ) {
    var activeMinX: Float?
    var activeMaxX: Float = 0.0
    for cell in cells {
      let overlaps = cell.byteStart < selectionEnd && cell.byteEnd > selectionStart
      if overlaps {
        if let curMin = activeMinX {
          activeMinX = min(curMin, cell.minX)
          activeMaxX = max(activeMaxX, cell.maxX)
        } else {
          activeMinX = cell.minX
          activeMaxX = cell.maxX
        }
      } else if let curMin = activeMinX {
        let width = max(activeMaxX - curMin, 0.0)
        if width > 0.0 {
          out.append(TextRect(x: curMin, y: topY, width: width, height: lineHeight))
        }
        activeMinX = nil
      }
    }
    if let curMin = activeMinX {
      let width = max(activeMaxX - curMin, 0.0)
      if width > 0.0 {
        out.append(TextRect(x: curMin, y: topY, width: width, height: lineHeight))
      }
    }
  }

  private static func graphemeStartIndex(atUTF8Offset offset: Int, in text: String) -> String.Index
  {
    let utf8 = text.utf8
    var rawIdx = utf8.index(utf8.startIndex, offsetBy: offset)
    while rawIdx > utf8.startIndex && rawIdx.samePosition(in: text.unicodeScalars) == nil {
      rawIdx = utf8.index(before: rawIdx)
    }
    let scalarIdx = rawIdx.samePosition(in: text.unicodeScalars) ?? text.unicodeScalars.startIndex
    let clusterEnd = text.index(after: scalarIdx)
    return text.index(before: clusterEnd)
  }

  private static func classifyWordCharacter(_ ch: Character) -> WordClass {
    if ch.isNewline {
      return .newline
    }
    if ch.isWhitespace {
      return .whitespace
    }
    if ch == "_" || ch.isLetter || ch.isNumber {
      return .word
    }
    return .punctuation
  }
}
