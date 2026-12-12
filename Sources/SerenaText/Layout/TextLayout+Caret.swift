/// A logical UTF-8 boundary can occupy two visual positions across a run or line boundary.
package enum TextCaretAffinity: UInt8, BitwiseCopyable, Sendable, Hashable {
  case upstream  // Trailing edge of the preceding logical cluster.
  case downstream  // Leading edge of the following logical cluster.
}

package struct TextCaret: BitwiseCopyable, Sendable, Hashable {
  package var byteOffset: Int
  package var affinity: TextCaretAffinity

  package init(byteOffset: Int, affinity: TextCaretAffinity = .downstream) {
    self.byteOffset = byteOffset
    self.affinity = affinity
  }
}

extension TextLayout {
  /// Orders visual positions by line and then x. Coincident edges compare equal, including
  /// different logical positions occupying the same edge of a bidirectional run.
  package func visuallyPrecedes(_ lhs: TextCaret, _ rhs: TextCaret) -> Bool {
    guard !lines.isEmpty else { return false }
    let leftLine = lineIndex(forByteOffset: clampByteOffset(lhs.byteOffset), affinity: lhs.affinity)
    let rightLine = lineIndex(
      forByteOffset: clampByteOffset(rhs.byteOffset), affinity: rhs.affinity)
    guard leftLine == rightLine else { return leftLine < rightLine }
    let line = lines[leftLine]
    return Self.anchor(for: lhs, in: line).x < Self.anchor(for: rhs, in: line).x
  }

  /// Moves one physical stop, skipping duplicate edges, then crosses the wrapped line boundary.
  package func visualCaret(from caret: TextCaret, movingRight: Bool) -> TextCaret {
    guard !lines.isEmpty else { return TextCaret(byteOffset: 0) }
    let index = lineIndex(
      forByteOffset: clampByteOffset(caret.byteOffset), affinity: caret.affinity)
    let line = lines[index]
    let (origin, x) = Self.anchor(for: caret, in: line)
    let start = movingRight ? origin?.glyphs.lowerBound : origin?.glyphs.last
    for cell in ClusterCursor(line, startingAt: start, reversed: !movingRight)
    where cell.maxX > cell.minX {
      if movingRight {
        if cell.minX > x { return cell.leftCaret }
        if cell.maxX > x { return cell.rightCaret }
      } else {
        if cell.maxX < x { return cell.rightCaret }
        if cell.minX < x { return cell.leftCaret }
      }
    }
    let forward = movingRight == (line.baseDirection == .ltr)
    let target = index + (forward ? 1 : -1)
    guard lines.indices.contains(target) else { return caret }
    return edgeCaret(in: lines[target], right: forward == (lines[target].baseDirection == .rtl))
  }

  package func verticalCaret(
    from caret: TextCaret, movingDown: Bool, preferredX: Float? = nil,
    defaultLineHeight: Float = 16
  ) -> TextCaret {
    guard !lines.isEmpty else { return TextCaret(byteOffset: 0) }
    let index = lineIndex(
      forByteOffset: clampByteOffset(caret.byteOffset), affinity: caret.affinity)
    let target = index + (movingDown ? 1 : -1)
    guard lines.indices.contains(target) else { return caret }
    let x =
      preferredX.flatMap { $0.isFinite ? $0 : nil } ?? Self.anchor(for: caret, in: lines[index]).x
    return hitTestCaret(x: x, in: lines[target])
  }

  package func lineEdgeCaret(from caret: TextCaret, right: Bool) -> TextCaret {
    guard !lines.isEmpty else { return TextCaret(byteOffset: 0) }
    let index = lineIndex(
      forByteOffset: clampByteOffset(caret.byteOffset), affinity: caret.affinity)
    return edgeCaret(in: lines[index], right: right)
  }

  /// Collapse a logical selection to its first or last physical edge, even when discontiguous.
  package func selectionEdgeCaret(for range: Range<Int>, right: Bool) -> TextCaret? {
    guard !lines.isEmpty, !range.isEmpty else { return nil }
    let lower = lineIndex(forByteOffset: clampByteOffset(range.lowerBound))
    let upper = lineIndex(forByteOffset: clampByteOffset(range.upperBound), affinity: .upstream)
    var index = right ? upper : lower
    while index >= lower && index <= upper {
      for cell in ClusterCursor(lines[index], reversed: right)
      where cell.maxX > cell.minX && cell.byteEnd > range.lowerBound
        && cell.byteStart < range.upperBound
      {
        return right ? cell.rightCaret : cell.leftCaret
      }
      index += right ? -1 : 1
    }
    return nil
  }

  private func edgeCaret(in line: TextLine, right: Bool) -> TextCaret {
    for cell in ClusterCursor(line, reversed: right) where cell.maxX > cell.minX {
      return right ? cell.rightCaret : cell.leftCaret
    }
    return TextCaret(byteOffset: line.byteRange.lowerBound)
  }
}
