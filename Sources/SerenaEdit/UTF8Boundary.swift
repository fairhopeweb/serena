/// Pure-Swift UTF-8 byte boundary, grapheme cluster, word, and line navigation utilities.
///
/// All offsets are UTF-8 byte offsets into `String.utf8`. Every boundary operation is guaranteed
/// never to split a multi-byte UTF-8 Unicode scalar, grapheme cluster (ZWJ emoji, combining marks),
/// or CRLF line ending.
package enum UTF8Boundary {
  private enum CharCategory: Equatable {
    case newline
    case whitespace
    case word
    case punctuation
  }

  /// Clamps `offset` to `0...text.utf8.count` and snaps to a valid UTF-8 Unicode scalar boundary.
  package static func snapToScalar(
    in text: String,
    offset: Int,
    roundUp: Bool = false
  ) -> Int {
    let utf8 = text.utf8
    let total = utf8.count
    if offset <= 0 {
      return 0
    }
    if offset >= total {
      return total
    }
    var pos = offset
    var idx = utf8.index(utf8.startIndex, offsetBy: pos)
    if (utf8[idx] & 0xC0) != 0x80 {
      return pos
    }
    if roundUp {
      while pos < total && (utf8[idx] & 0xC0) == 0x80 {
        pos += 1
        idx = utf8.index(after: idx)
      }
      return pos
    }
    while pos > 0 && (utf8[idx] & 0xC0) == 0x80 {
      pos -= 1
      idx = utf8.index(before: idx)
    }
    return pos
  }

  /// Clamps `offset` to `0...text.utf8.count` and snaps to a valid extended grapheme boundary.
  package static func snapToGrapheme(
    in text: String,
    offset: Int,
    roundUp: Bool = false
  ) -> Int {
    let utf8 = text.utf8
    let total = utf8.count
    let scalarPos = snapToScalar(in: text, offset: offset, roundUp: roundUp)
    if scalarPos <= 0 {
      return 0
    }
    if scalarPos >= total {
      return total
    }
    let idx = utf8.index(utf8.startIndex, offsetBy: scalarPos)
    let nextIdx = text.index(after: idx)
    let startIdx = text.index(before: nextIdx)
    let startPos = utf8.distance(from: utf8.startIndex, to: startIdx)
    if startPos == scalarPos {
      return scalarPos
    }
    if roundUp {
      return utf8.distance(from: utf8.startIndex, to: nextIdx)
    }
    return startPos
  }

  /// Returns the UTF-8 byte offset of the grapheme cluster immediately preceding `offset`.
  /// When `offset` lands strictly mid-grapheme, returns the start of that grapheme cluster.
  package static func previousGrapheme(before offset: Int, in text: String) -> Int {
    let total = text.utf8.count
    let clamped = min(max(offset, 0), total)
    guard clamped > 0 else { return 0 }
    let snapped = snapToGrapheme(in: text, offset: clamped, roundUp: false)
    if snapped < clamped {
      return snapped
    }
    guard snapped > 0 else { return 0 }
    let utf8 = text.utf8
    let idx = utf8.index(utf8.startIndex, offsetBy: snapped)
    let prev = text.index(before: idx)
    return utf8.distance(from: utf8.startIndex, to: prev)
  }

  /// Returns the UTF-8 byte offset immediately after the grapheme cluster at `offset`.
  package static func nextGrapheme(after offset: Int, in text: String) -> Int {
    let total = text.utf8.count
    let snapped = snapToGrapheme(in: text, offset: offset, roundUp: false)
    guard snapped < total else { return total }
    let utf8 = text.utf8
    let idx = utf8.index(utf8.startIndex, offsetBy: snapped)
    let next = text.index(after: idx)
    return utf8.distance(from: utf8.startIndex, to: next)
  }

  /// Returns the UTF-8 byte offset of the start of the line containing `offset`.
  package static func lineStart(for offset: Int, in text: String) -> Int {
    let utf8 = text.utf8
    var cur = snapToGrapheme(in: text, offset: offset, roundUp: false)
    while cur > 0 {
      let prev = previousGrapheme(before: cur, in: text)
      let idx = utf8.index(utf8.startIndex, offsetBy: prev)
      if text[idx].isNewline {
        return cur
      }
      cur = prev
    }
    return 0
  }

  /// Returns the UTF-8 byte offset of the end of the line containing `offset` (before line break).
  package static func lineEnd(for offset: Int, in text: String) -> Int {
    let utf8 = text.utf8
    let total = utf8.count
    var cur = snapToGrapheme(in: text, offset: offset, roundUp: false)
    while cur < total {
      let idx = utf8.index(utf8.startIndex, offsetBy: cur)
      if text[idx].isNewline {
        return cur
      }
      cur = nextGrapheme(after: cur, in: text)
    }
    return total
  }

  /// Moves left by one word (skipping horizontal spaces, stopping at word/punctuation/line runs).
  package static func previousWord(before offset: Int, in text: String) -> Int {
    let utf8 = text.utf8
    var cur = snapToGrapheme(in: text, offset: offset, roundUp: false)
    guard cur > 0 else { return 0 }

    let startCur = cur
    while cur > 0 {
      let prev = previousGrapheme(before: cur, in: text)
      let ch = text[utf8.index(utf8.startIndex, offsetBy: prev)]
      if categorize(ch) == .whitespace {
        cur = prev
      } else {
        break
      }
    }
    guard cur > 0 else { return 0 }

    let firstPrev = previousGrapheme(before: cur, in: text)
    let firstKind = categorize(text[utf8.index(utf8.startIndex, offsetBy: firstPrev)])
    if firstKind == .newline {
      return cur < startCur ? cur : firstPrev
    }
    cur = firstPrev
    while cur > 0 {
      let prev = previousGrapheme(before: cur, in: text)
      let kind = categorize(text[utf8.index(utf8.startIndex, offsetBy: prev)])
      if kind == firstKind {
        cur = prev
      } else {
        break
      }
    }
    return cur
  }

  /// Moves right by one word (skipping horizontal spaces, advancing across word/punctuation runs).
  package static func nextWord(after offset: Int, in text: String) -> Int {
    let utf8 = text.utf8
    let total = utf8.count
    var cur = snapToGrapheme(in: text, offset: offset, roundUp: false)
    guard cur < total else { return total }

    let startCur = cur
    while cur < total {
      let ch = text[utf8.index(utf8.startIndex, offsetBy: cur)]
      if categorize(ch) == .whitespace {
        cur = nextGrapheme(after: cur, in: text)
      } else {
        break
      }
    }
    guard cur < total else { return total }

    let firstKind = categorize(text[utf8.index(utf8.startIndex, offsetBy: cur)])
    if firstKind == .newline {
      return cur > startCur ? cur : nextGrapheme(after: cur, in: text)
    }
    cur = nextGrapheme(after: cur, in: text)
    while cur < total {
      let kind = categorize(text[utf8.index(utf8.startIndex, offsetBy: cur)])
      if kind == firstKind {
        cur = nextGrapheme(after: cur, in: text)
      } else {
        break
      }
    }
    return cur
  }

  /// Extracts a UTF-8 byte range safely (clamping endpoints to scalar boundaries).
  package static func slice(_ text: String, range: Range<Int>) -> String {
    let lo = snapToScalar(in: text, offset: range.lowerBound, roundUp: false)
    let hi = snapToScalar(in: text, offset: max(range.upperBound, lo), roundUp: false)
    guard lo < hi else { return "" }
    let utf8 = text.utf8
    let startIdx = utf8.index(utf8.startIndex, offsetBy: lo)
    let endIdx = utf8.index(utf8.startIndex, offsetBy: hi)
    return String(text[startIdx..<endIdx])
  }

  /// Replaces a UTF-8 byte range in `text`, clamping endpoints to scalar boundaries.
  package static func replace(
    in text: inout String,
    range: Range<Int>,
    with replacement: String
  ) {
    let lo = snapToScalar(in: text, offset: range.lowerBound, roundUp: false)
    let hi = snapToScalar(in: text, offset: max(range.upperBound, lo), roundUp: false)
    let utf8 = text.utf8
    let startIdx = utf8.index(utf8.startIndex, offsetBy: lo)
    let endIdx = utf8.index(utf8.startIndex, offsetBy: hi)
    text.replaceSubrange(startIdx..<endIdx, with: replacement)
  }

  /// Counts line breaks in `text`, treating `\r\n`, `\n`, and lone `\r` each as a single break.
  package static func lineBreakCount(in text: String) -> Int {
    lineBreakCount(in: text.utf8)
  }

  /// Returns the 0-based paragraph index containing UTF-8 byte `offset`.
  package static func paragraphIndex(of offset: Int, in text: String) -> Int {
    let clamped = snapToGrapheme(in: text, offset: offset, roundUp: false)
    guard clamped > 0 else { return 0 }
    let utf8 = text.utf8
    let endIdx = utf8.index(utf8.startIndex, offsetBy: clamped)
    return lineBreakCount(in: utf8[..<endIdx])
  }

  private static func lineBreakCount<Bytes: Sequence<UInt8>>(in bytes: Bytes) -> Int {
    var count = 0
    var prevWasCR = false
    for byte in bytes {
      if byte == 0x0D {
        count += 1
        prevWasCR = true
      } else if byte == 0x0A {
        if !prevWasCR {
          count += 1
        }
        prevWasCR = false
      } else {
        prevWasCR = false
      }
    }
    return count
  }

  private static func categorize(_ ch: Character) -> CharCategory {
    if ch.isNewline {
      return .newline
    }
    if ch.isWhitespace {
      return .whitespace
    }
    if ch.isLetter || ch.isNumber || ch == "_" {
      return .word
    }
    return .punctuation
  }
}
