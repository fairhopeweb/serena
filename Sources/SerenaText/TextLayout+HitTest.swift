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

  private struct ClusterCell {
    var byteStart: Int
    var byteEnd: Int
    var minX: Float
    var maxX: Float
    var direction: TextDirection

    var midX: Float { minX + (maxX - minX) * 0.5 }
    var leadingEdgeX: Float { direction == .rtl ? maxX : minX }
    var trailingEdgeX: Float { direction == .rtl ? minX : maxX }
    var leftEdgeByteOffset: Int { direction == .rtl ? byteEnd : byteStart }
    var rightEdgeByteOffset: Int { direction == .rtl ? byteStart : byteEnd }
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
    var topY: Float = 0.0
    var matchedLine: TextLine?
    for line in lines {
      let lineH = Self.sanitizedLineHeight(line.lineHeight, fallback: safeDefaultH)
      if point.y >= topY && point.y < topY + lineH {
        matchedLine = line
        break
      }
      topY += lineH
    }
    guard let line = matchedLine else {
      return nil
    }
    let cells = Self.buildClusterCells(for: line)
    for cell in cells {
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
    guard point.x.isFinite && point.y.isFinite, !lines.isEmpty else {
      return 0
    }
    let safeDefaultH =
      (defaultLineHeight.isFinite && defaultLineHeight > 0.0) ? defaultLineHeight : 16.0
    let line = lines[lineIndex(forY: point.y, defaultLineHeight: safeDefaultH)]
    let allCells = Self.buildClusterCells(for: line)
    guard !allCells.isEmpty else {
      return clampByteOffset(line.byteRange.lowerBound)
    }
    let positiveCells = allCells.filter { $0.maxX > $0.minX }
    let cells = positiveCells.isEmpty ? allCells : positiveCells
    var lineMinX = cells[0].minX
    var lineMaxX = cells[0].maxX
    for cell in cells.dropFirst() {
      lineMinX = min(lineMinX, cell.minX)
      lineMaxX = max(lineMaxX, cell.maxX)
    }
    if point.x < lineMinX {
      let edge = baseDirection == .rtl ? line.byteRange.upperBound : line.byteRange.lowerBound
      return clampByteOffset(edge)
    }
    if point.x >= lineMaxX {
      let edge = baseDirection == .rtl ? line.byteRange.lowerBound : line.byteRange.upperBound
      return clampByteOffset(edge)
    }
    for idx in 0..<cells.count {
      let cell = cells[idx]
      guard point.x < cell.maxX else { continue }
      if idx > 0 && point.x < cell.minX {
        let prev = cells[idx - 1]
        let distPrev = point.x - prev.maxX
        let distCell = cell.minX - point.x
        let chosen = distPrev <= distCell ? prev.rightEdgeByteOffset : cell.leftEdgeByteOffset
        return clampByteOffset(chosen)
      }
      let offset = point.x < cell.midX ? cell.leftEdgeByteOffset : cell.rightEdgeByteOffset
      return clampByteOffset(offset)
    }
    let fallback = baseDirection == .rtl ? line.byteRange.lowerBound : line.byteRange.upperBound
    return clampByteOffset(fallback)
  }

  /// Returns the visual caret rectangle `(x, y, caretWidth, lineHeight)` for any UTF-8 byte offset
  /// clamped to `0...utf8ByteCount`.
  package func caretRect(
    forByteOffset offset: Int,
    caretWidth: Float = 1.5,
    defaultLineHeight: Float = 16.0
  ) -> TextRect {
    let safeCaretWidth = (caretWidth.isFinite && caretWidth >= 0.0) ? caretWidth : 1.5
    let safeDefaultH =
      (defaultLineHeight.isFinite && defaultLineHeight > 0.0) ? defaultLineHeight : 16.0
    guard !lines.isEmpty else {
      return TextRect(x: 0.0, y: 0.0, width: safeCaretWidth, height: safeDefaultH)
    }
    let clamped = clampByteOffset(offset)
    let idx = lineIndex(forByteOffset: clamped)
    let line = lines[idx]
    let topY = lineTopY(at: idx, defaultLineHeight: safeDefaultH)
    let lineH = Self.sanitizedLineHeight(line.lineHeight, fallback: safeDefaultH)
    let xPos = Self.caretX(forByteOffset: clamped, in: line)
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
      let cells = Self.buildClusterCells(for: line)
      if cells.isEmpty {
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
          cells: cells,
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
    let clamped = clampByteOffset(offset)
    return lines[lineIndex(forByteOffset: clamped)].byteRange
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
  private func clampByteOffset(_ offset: Int) -> Int {
    let upper = max(utf8ByteCount, lines.map(\.byteRange.upperBound).max() ?? 0)
    return min(max(offset, 0), max(upper, 0))
  }

  private func lineIndex(forY y: Float, defaultLineHeight: Float) -> Int {
    if y < 0.0 { return 0 }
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

  private func lineIndex(forByteOffset offset: Int) -> Int {
    for idx in 0..<lines.count {
      let range = lines[idx].byteRange
      if range.isEmpty {
        if offset == range.lowerBound { return idx }
      } else if range.contains(offset) {
        return idx
      }
    }
    for idx in stride(from: lines.count - 1, through: 0, by: -1)
    where offset >= lines[idx].byteRange.lowerBound {
      return idx
    }
    return 0
  }

  private func lineTopY(at index: Int, defaultLineHeight: Float) -> Float {
    var topY: Float = 0.0
    for idx in 0..<index {
      topY += Self.sanitizedLineHeight(lines[idx].lineHeight, fallback: defaultLineHeight)
    }
    return topY
  }

  private static func sanitizedLineHeight(_ value: Float, fallback: Float) -> Float {
    (value.isFinite && value > 0.0) ? value : fallback
  }

  private static func buildClusterCells(for line: TextLine) -> [ClusterCell] {
    guard !line.glyphs.isEmpty else { return [] }
    var cells: [ClusterCell] = []
    cells.reserveCapacity(line.glyphs.count)

    var idx = 0
    while idx < line.glyphs.count {
      let first = line.glyphs[idx]
      let cluster = first.cluster
      let dir = first.direction
      var totalBytes = Int(first.byteLength)
      var minX = Float.greatestFiniteMagnitude
      var maxX = -Float.greatestFiniteMagnitude
      var hasAdvance = false
      let fallbackX = first.x.isFinite ? first.x : 0.0

      var endIdx = idx
      while endIdx < line.glyphs.count
        && line.glyphs[endIdx].cluster == cluster
        && line.glyphs[endIdx].direction == dir
      {
        let g = line.glyphs[endIdx]
        if endIdx > idx {
          totalBytes += Int(g.byteLength)
        }
        let gx = g.x.isFinite ? g.x : fallbackX
        let adv = (g.advance.isFinite && g.advance >= 0.0) ? g.advance : 0.0
        if adv > 0.0 {
          minX = min(minX, gx)
          maxX = max(maxX, gx + adv)
          hasAdvance = true
        }
        endIdx += 1
      }

      if totalBytes > 0 {
        let cellMinX = hasAdvance ? minX : fallbackX
        let cellMaxX = hasAdvance ? maxX : fallbackX
        cells.append(
          ClusterCell(
            byteStart: cluster,
            byteEnd: cluster + totalBytes,
            minX: cellMinX,
            maxX: cellMaxX,
            direction: dir
          )
        )
      }
      idx = endIdx
    }
    return cells
  }

  private static func caretX(forByteOffset offset: Int, in line: TextLine) -> Float {
    let cells = Self.buildClusterCells(for: line)
    guard !cells.isEmpty else {
      return line.originX.isFinite ? line.originX : 0.0
    }
    if let match = cells.first(where: { offset >= $0.byteStart && offset < $0.byteEnd }) {
      return match.leadingEdgeX
    }
    var bestTrailing: ClusterCell?
    for cell in cells where cell.byteEnd <= offset {
      if let current = bestTrailing {
        if cell.byteEnd >= current.byteEnd {
          bestTrailing = cell
        }
      } else {
        bestTrailing = cell
      }
    }
    if let trailing = bestTrailing {
      return trailing.trailingEdgeX
    }
    var earliest = cells[0]
    for cell in cells.dropFirst() where cell.byteStart < earliest.byteStart {
      earliest = cell
    }
    return earliest.leadingEdgeX
  }

  private static func appendLineSelectionRects(
    cells: [ClusterCell],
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
