internal import SerenaCore

extension MarkdownParser {
  // MARK: - Block Scanning Helpers

  internal static func splitLines(_ source: String) -> [String] {
    var lines: [String] = []
    let bytes = Array(source.utf8)
    var lineStart = 0
    var idx = 0
    while idx < bytes.count {
      if bytes[idx] == 0x0A {
        let lineEnd = (idx > lineStart && bytes[idx - 1] == 0x0D) ? (idx - 1) : idx
        lines.append(String(decoding: bytes[lineStart..<lineEnd], as: UTF8.self))
        lineStart = idx + 1
      } else if bytes[idx] == 0x0D {
        lines.append(String(decoding: bytes[lineStart..<idx], as: UTF8.self))
        if idx + 1 < bytes.count && bytes[idx + 1] == 0x0A {
          idx += 1
        }
        lineStart = idx + 1
      }
      idx += 1
    }
    if lineStart <= bytes.count {
      lines.append(String(decoding: bytes[lineStart..<bytes.count], as: UTF8.self))
    }
    return lines
  }

  internal static func parseOpeningFence(
    _ line: String
  ) -> (char: UInt8, count: Int, language: String?)? {
    let bytes = Array(line.utf8)
    var idx = 0
    while idx < bytes.count && idx < 3 && bytes[idx] == 0x20 { idx += 1 }
    guard idx < bytes.count && (bytes[idx] == 0x60 || bytes[idx] == 0x7E) else {
      return nil
    }
    let ch = bytes[idx]
    var end = idx
    while end < bytes.count && bytes[end] == ch { end += 1 }
    let count = end - idx
    guard count >= 3 else { return nil }
    let info = String(decoding: bytes[end..<bytes.count], as: UTF8.self).trimmingASCIIWhitespace()
    if ch == 0x60 && info.contains("`") {
      return nil
    }
    return (ch, count, info.isEmpty ? nil : info)
  }

  internal static func isClosingFence(_ line: String, char: UInt8, minCount: Int) -> Bool {
    let bytes = Array(line.utf8)
    var idx = 0
    while idx < bytes.count && idx < 3 && bytes[idx] == 0x20 { idx += 1 }
    var end = idx
    while end < bytes.count && bytes[end] == char { end += 1 }
    guard end - idx >= minCount else { return false }
    while end < bytes.count {
      if bytes[end] != 0x20 && bytes[end] != 0x09 { return false }
      end += 1
    }
    return true
  }

  internal static func parseHeading(_ trimmed: String) -> (Int, String)? {
    let bytes = Array(trimmed.utf8)
    var level = 0
    while level < bytes.count && level < 6 && bytes[level] == 0x23 { level += 1 }
    guard level > 0 else { return nil }
    if level < bytes.count && bytes[level] != 0x20 && bytes[level] != 0x09 {
      return nil
    }
    var contentEnd = bytes.count
    while contentEnd > level && (bytes[contentEnd - 1] == 0x20 || bytes[contentEnd - 1] == 0x09) {
      contentEnd -= 1
    }
    var trailHash = contentEnd
    while trailHash > level && bytes[trailHash - 1] == 0x23 { trailHash -= 1 }
    if trailHash < contentEnd && trailHash > level && bytes[trailHash - 1] == 0x20 {
      contentEnd = trailHash
    }
    let body = String(decoding: bytes[level..<contentEnd], as: UTF8.self).trimmingASCIIWhitespace()
    return (level, body)
  }

  internal static func isHorizontalRule(_ trimmed: String) -> Bool {
    let bytes = Array(trimmed.utf8)
    guard bytes.count >= 3 else { return false }
    let first = bytes[0]
    guard first == 0x2D || first == 0x2A || first == 0x5F else { return false }
    var count = 0
    for b in bytes {
      if b == first {
        count += 1
      } else if b != 0x20 && b != 0x09 {
        return false
      }
    }
    return count >= 3
  }

  internal static func parseBlockquoteLine(_ line: String) -> String? {
    let bytes = Array(line.utf8)
    var idx = 0
    while idx < bytes.count && idx < 3 && bytes[idx] == 0x20 { idx += 1 }
    guard idx < bytes.count && bytes[idx] == 0x3E else { return nil }
    idx += 1
    if idx < bytes.count && bytes[idx] == 0x20 { idx += 1 }
    return String(decoding: bytes[idx..<bytes.count], as: UTF8.self).trimmingASCIIWhitespace()
  }

  internal static func parseBulletItem(_ trimmed: String) -> String? {
    let bytes = Array(trimmed.utf8)
    guard bytes.count >= 2 else { return nil }
    let marker = bytes[0]
    guard
      (marker == 0x2D || marker == 0x2A || marker == 0x2B)
        && (bytes[1] == 0x20 || bytes[1] == 0x09)
    else {
      return nil
    }
    return String(decoding: bytes[2..<bytes.count], as: UTF8.self).trimmingASCIIWhitespace()
  }

  internal static func parseOrderedItem(_ trimmed: String) -> (Int, String)? {
    let bytes = Array(trimmed.utf8)
    var digitEnd = 0
    while digitEnd < bytes.count && digitEnd < 9
      && bytes[digitEnd] >= 0x30 && bytes[digitEnd] <= 0x39
    {
      digitEnd += 1
    }
    guard digitEnd > 0 && digitEnd + 1 < bytes.count else { return nil }
    let sep = bytes[digitEnd]
    guard
      (sep == 0x2E || sep == 0x29)
        && (bytes[digitEnd + 1] == 0x20 || bytes[digitEnd + 1] == 0x09)
    else {
      return nil
    }
    let digits = String(decoding: bytes[0..<digitEnd], as: UTF8.self)
    guard let index = Int(digits) else { return nil }
    let rest = String(decoding: bytes[(digitEnd + 2)..<bytes.count], as: UTF8.self)
      .trimmingASCIIWhitespace()
    return (index, rest)
  }

  // MARK: - Inline Scanning Helpers (Guaranteed O(n))

  internal static func scanInlineToken(
    bytes: [UInt8],
    from idx: Int,
    state: inout InlineScanState
  ) -> (MarkdownInline, Int)? {
    switch bytes[idx] {
    case 0x60:
      return Self.parseCodeSpan(bytes: bytes, from: idx, state: &state)
    case 0x2A, 0x5F:
      return Self.parseEmphasis(bytes: bytes, from: idx, state: &state)
    case 0x5B:
      return Self.parseLink(bytes: bytes, from: idx, state: &state)
    default:
      return nil
    }
  }

  internal static func isEscapableASCII(_ b: UInt8) -> Bool {
    switch b {
    case 0x21...0x2F, 0x3A...0x40, 0x5B...0x60, 0x7B...0x7E:
      return true
    default:
      return false
    }
  }

  private static func parseCodeSpan(
    bytes: [UInt8],
    from idx: Int,
    state: inout InlineScanState
  ) -> (MarkdownInline, Int)? {
    guard idx < state.noBacktickFrom else { return nil }
    var cursor = idx + 1
    while cursor < bytes.count && bytes[cursor] != 0x60 { cursor += 1 }
    guard cursor < bytes.count else {
      state.noBacktickFrom = idx
      return nil
    }
    guard cursor > idx + 1 else { return nil }
    let code = String(decoding: bytes[(idx + 1)..<cursor], as: UTF8.self)
    return (.code(code), cursor + 1)
  }

  private static func parseEmphasis(
    bytes: [UInt8],
    from idx: Int,
    state: inout InlineScanState
  ) -> (MarkdownInline, Int)? {
    let delim = bytes[idx]
    let isStar = delim == 0x2A
    if idx + 1 < bytes.count && bytes[idx + 1] == delim {
      let watermark = isStar ? state.noDoubleStarFrom : state.noDoubleUnderFrom
      if idx < watermark {
        var cursor = idx + 2
        while cursor + 1 < bytes.count {
          if bytes[cursor] == delim && bytes[cursor + 1] == delim {
            if cursor > idx + 2 {
              let content = String(decoding: bytes[(idx + 2)..<cursor], as: UTF8.self)
              return (.bold(content), cursor + 2)
            }
            return nil
          }
          cursor += 1
        }
        if isStar {
          state.noDoubleStarFrom = idx
        } else {
          state.noDoubleUnderFrom = idx
        }
      }
      return nil
    }

    if !isStar && idx > 0 && Self.isAlphaNum(bytes[idx - 1]) {
      return nil
    }
    let watermark = isStar ? state.noSingleStarFrom : state.noSingleUnderFrom
    guard idx < watermark else { return nil }
    var cursor = idx + 1
    while cursor < bytes.count {
      if bytes[cursor] == delim {
        if !isStar && cursor + 1 < bytes.count && Self.isAlphaNum(bytes[cursor + 1]) {
          cursor += 1
          continue
        }
        if cursor > idx + 1 {
          let content = String(decoding: bytes[(idx + 1)..<cursor], as: UTF8.self)
          return (.italic(content), cursor + 1)
        }
        return nil
      }
      cursor += 1
    }
    if isStar {
      state.noSingleStarFrom = idx
    } else {
      state.noSingleUnderFrom = idx
    }
    return nil
  }

  private static func parseLink(
    bytes: [UInt8],
    from idx: Int,
    state: inout InlineScanState
  ) -> (MarkdownInline, Int)? {
    guard idx < state.noLinkCloseFrom else { return nil }
    var closeBracket = idx + 1
    while closeBracket < bytes.count {
      if bytes[closeBracket] == 0x5D { break }
      if bytes[closeBracket] == 0x5B { return nil }
      closeBracket += 1
    }
    guard closeBracket < bytes.count else {
      state.noLinkCloseFrom = idx
      return nil
    }
    guard closeBracket + 1 < bytes.count && bytes[closeBracket + 1] == 0x28 else {
      return nil
    }
    // A failed outer link may contain a complete inner link. Skip only unmatched
    // openings, not the whole suffix, when the inline scanner visits it again.
    let opening = closeBracket + 1
    while let next = state.unclosedURLParens.last, next < opening {
      state.unclosedURLParens.removeLast()
    }
    guard state.unclosedURLParens.last != opening else { return nil }
    var closeParen = opening + 1
    var nested: [Int] = []
    while closeParen < bytes.count {
      let c = bytes[closeParen]
      if c == 0x28 {
        nested.append(closeParen)
      } else if c == 0x29 {
        if nested.isEmpty { break }
        nested.removeLast()
      } else if c == 0x0A || c == 0x0D {
        break
      }
      closeParen += 1
    }
    guard closeParen < bytes.count && bytes[closeParen] == 0x29 else {
      nested.reverse()
      state.unclosedURLParens = nested
      return nil
    }

    let label = String(decoding: bytes[(idx + 1)..<closeBracket], as: UTF8.self)
    let rawURL = String(decoding: bytes[(closeBracket + 2)..<closeParen], as: UTF8.self)
    if let safeURL = Self.sanitizeURL(rawURL) {
      let resolvedLabel = label.isEmpty ? safeURL : label
      return (.link(label: resolvedLabel, url: safeURL), closeParen + 1)
    }
    return (.text(label), closeParen + 1)
  }

  private static func isAlphaNum(_ b: UInt8) -> Bool {
    (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
  }
}
