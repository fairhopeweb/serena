extension CodeTokenizer {
  internal static func scanNextToken(
    bytes: [UInt8],
    from idx: Int,
    language: CodeLanguage
  ) -> (SyntaxTokenKind, Int) {
    let b = bytes[idx]

    if Self.isASCIIWhitespace(b) {
      var end = idx + 1
      while end < bytes.count && Self.isASCIIWhitespace(bytes[end]) { end += 1 }
      return (.plain, end)
    }
    if let commentEnd = Self.scanComment(bytes: bytes, from: idx, language: language) {
      return (.comment, commentEnd)
    }
    if let attrEnd = Self.scanAttribute(bytes: bytes, from: idx, language: language) {
      return (.attribute, attrEnd)
    }
    if let stringEnd = Self.scanString(bytes: bytes, from: idx, language: language) {
      return (.string, stringEnd)
    }
    if Self.isDigit(b) {
      return (.number, Self.scanNumber(bytes: bytes, from: idx))
    }
    if Self.isIdentStart(b) {
      let end = Self.scanIdentifier(bytes: bytes, from: idx)
      let word = String(decoding: bytes[idx..<end], as: UTF8.self)
      return (Self.classifyWord(word, language: language), end)
    }
    if Self.isPunctuation(b) {
      return (.punctuation, idx + 1)
    }
    if Self.isOperatorByte(b) {
      var end = idx + 1
      while end < bytes.count && Self.isOperatorByte(bytes[end])
        && !Self.startsSlashComment(bytes: bytes, at: end, language: language)
      {
        end += 1
      }
      return (.operator, end)
    }

    var end = idx + 1
    while end < bytes.count && bytes[end] >= 0x80 {
      end += 1
    }
    return (.plain, end)
  }

  internal static func tokenizeMarkdownLine(_ bytes: [UInt8]) -> [SyntaxToken] {
    var tokens: [SyntaxToken] = []
    var pendingPlain: Range<Int>?
    var idx = 0
    while idx < bytes.count && Self.isASCIIWhitespace(bytes[idx]) { idx += 1 }
    if idx > 0 {
      Self.recordToken(
        kind: .plain,
        start: 0,
        end: idx,
        bytes: bytes,
        pendingPlain: &pendingPlain,
        into: &tokens
      )
    }
    if idx < bytes.count && bytes[idx] == 0x23 {
      Self.recordToken(
        kind: .keyword,
        start: idx,
        end: bytes.count,
        bytes: bytes,
        pendingPlain: &pendingPlain,
        into: &tokens
      )
      return tokens
    }
    if idx < bytes.count && bytes[idx] == 0x3E {
      Self.recordToken(
        kind: .comment,
        start: idx,
        end: bytes.count,
        bytes: bytes,
        pendingPlain: &pendingPlain,
        into: &tokens
      )
      return tokens
    }
    while idx < bytes.count {
      if bytes[idx] == 0x60 {
        var end = idx + 1
        while end < bytes.count && bytes[end] != 0x60 { end += 1 }
        if end < bytes.count { end += 1 }
        Self.recordToken(
          kind: .string,
          start: idx,
          end: end,
          bytes: bytes,
          pendingPlain: &pendingPlain,
          into: &tokens
        )
        idx = end
      } else {
        var end = idx + 1
        while end < bytes.count && bytes[end] != 0x60 { end += 1 }
        Self.recordToken(
          kind: .plain,
          start: idx,
          end: end,
          bytes: bytes,
          pendingPlain: &pendingPlain,
          into: &tokens
        )
        idx = end
      }
    }
    Self.flushPlain(&pendingPlain, bytes: bytes, into: &tokens)
    return tokens
  }

  private static func startsSlashComment(
    bytes: [UInt8],
    at idx: Int,
    language: CodeLanguage
  ) -> Bool {
    guard language == .swift || language == .rust || language == .typescript else {
      return false
    }
    guard idx + 1 < bytes.count && bytes[idx] == 0x2F else { return false }
    return bytes[idx + 1] == 0x2F || bytes[idx + 1] == 0x2A
  }

  private static func scanComment(
    bytes: [UInt8],
    from idx: Int,
    language: CodeLanguage
  ) -> Int? {
    let b = bytes[idx]
    if (language == .swift || language == .rust || language == .typescript)
      && b == 0x2F && idx + 1 < bytes.count
    {
      if bytes[idx + 1] == 0x2F {
        return bytes.count
      }
      if bytes[idx + 1] == 0x2A {
        var cursor = idx + 2
        while cursor + 1 < bytes.count {
          if bytes[cursor] == 0x2A && bytes[cursor + 1] == 0x2F {
            return cursor + 2
          }
          cursor += 1
        }
        return bytes.count
      }
    }
    if language == .shell && b == 0x23 {
      return bytes.count
    }
    return nil
  }

  private static func scanAttribute(
    bytes: [UInt8],
    from idx: Int,
    language: CodeLanguage
  ) -> Int? {
    let b = bytes[idx]
    if (language == .swift || language == .typescript) && b == 0x40 {
      let next = idx + 1
      if next < bytes.count && Self.isIdentStart(bytes[next]) {
        return Self.scanIdentifier(bytes: bytes, from: next)
      }
      return nil
    }
    if language == .rust && b == 0x23 {
      var cursor = idx + 1
      if cursor < bytes.count && bytes[cursor] == 0x21 { cursor += 1 }
      guard cursor < bytes.count && bytes[cursor] == 0x5B else { return nil }
      var depth = 0
      while cursor < bytes.count {
        if bytes[cursor] == 0x5B { depth += 1 }
        if bytes[cursor] == 0x5D {
          depth -= 1
          cursor += 1
          if depth <= 0 { return cursor }
          continue
        }
        cursor += 1
      }
      return bytes.count
    }
    if language == .rust && b == 0x27 && idx + 1 < bytes.count && Self.isIdentStart(bytes[idx + 1])
    {
      let identEnd = Self.scanIdentifier(bytes: bytes, from: idx + 1)
      if identEnd < bytes.count && bytes[identEnd] == 0x27 && identEnd == idx + 2 {
        return nil
      }
      return identEnd
    }
    if language == .shell && b == 0x24 && idx + 1 < bytes.count {
      if bytes[idx + 1] == 0x7B {
        var cursor = idx + 2
        while cursor < bytes.count && bytes[cursor] != 0x7D { cursor += 1 }
        return cursor < bytes.count ? cursor + 1 : bytes.count
      }
      if Self.isIdentStart(bytes[idx + 1]) {
        return Self.scanIdentifier(bytes: bytes, from: idx + 1)
      }
    }
    return nil
  }

  private static func scanString(
    bytes: [UInt8],
    from idx: Int,
    language: CodeLanguage
  ) -> Int? {
    let quote = bytes[idx]
    let isSupportedQuote: Bool
    switch quote {
    case 0x22:
      isSupportedQuote = true
    case 0x27:
      isSupportedQuote = language == .typescript || language == .shell || language == .rust
    case 0x60:
      isSupportedQuote = language == .typescript
    default:
      isSupportedQuote = false
    }
    guard isSupportedQuote else { return nil }

    var cursor = idx + 1
    while cursor < bytes.count {
      let c = bytes[cursor]
      if c == 0x5C && cursor + 1 < bytes.count && !(language == .shell && quote == 0x27) {
        cursor += 2
        continue
      }
      if c == quote {
        return cursor + 1
      }
      cursor += 1
    }
    return bytes.count
  }

  private static func scanNumber(bytes: [UInt8], from idx: Int) -> Int {
    var end = idx + 1
    if bytes[idx] == 0x30 && end < bytes.count {
      let prefix = bytes[end]
      if prefix == 0x78 || prefix == 0x58 || prefix == 0x62 || prefix == 0x42
        || prefix == 0x6F || prefix == 0x4F
      {
        end += 1
        while end < bytes.count && (Self.isHexDigit(bytes[end]) || bytes[end] == 0x5F) {
          end += 1
        }
        return end
      }
    }
    while end < bytes.count && (Self.isDigit(bytes[end]) || bytes[end] == 0x5F) {
      end += 1
    }
    if end + 1 < bytes.count && bytes[end] == 0x2E && Self.isDigit(bytes[end + 1]) {
      end += 1
      while end < bytes.count && (Self.isDigit(bytes[end]) || bytes[end] == 0x5F) {
        end += 1
      }
    }
    if end < bytes.count && (bytes[end] == 0x65 || bytes[end] == 0x45) {
      var expCursor = end + 1
      if expCursor < bytes.count && (bytes[expCursor] == 0x2B || bytes[expCursor] == 0x2D) {
        expCursor += 1
      }
      if expCursor < bytes.count && Self.isDigit(bytes[expCursor]) {
        end = expCursor + 1
        while end < bytes.count && (Self.isDigit(bytes[end]) || bytes[end] == 0x5F) {
          end += 1
        }
      }
    }
    return end
  }

  private static func classifyWord(_ word: String, language: CodeLanguage) -> SyntaxTokenKind {
    switch language {
    case .swift:
      if Self.swiftKeywords.contains(word) { return .keyword }
      return Self.isPascalCaseType(word) ? .type : .plain
    case .rust:
      if Self.rustKeywords.contains(word) { return .keyword }
      if Self.rustBuiltinTypes.contains(word) || Self.isPascalCaseType(word) { return .type }
      return .plain
    case .typescript:
      if Self.tsKeywords.contains(word) { return .keyword }
      return Self.isPascalCaseType(word) ? .type : .plain
    case .json:
      return Self.jsonKeywords.contains(word) ? .keyword : .plain
    case .shell:
      return Self.shellKeywords.contains(word) ? .keyword : .plain
    case .markdown, .plain:
      return .plain
    }
  }

  private static func isPascalCaseType(_ word: String) -> Bool {
    guard let first = word.utf8.first, first >= 0x41 && first <= 0x5A else {
      return false
    }
    return true
  }
}

extension CodeTokenizer {
  private static func scanIdentifier(bytes: [UInt8], from idx: Int) -> Int {
    var end = idx + 1
    while end < bytes.count && Self.isIdentContinue(bytes[end]) { end += 1 }
    return end
  }

  private static func isASCIIWhitespace(_ b: UInt8) -> Bool {
    b == 0x20 || b == 0x09 || b == 0x0D
  }

  private static func isDigit(_ b: UInt8) -> Bool {
    b >= 0x30 && b <= 0x39
  }

  private static func isHexDigit(_ b: UInt8) -> Bool {
    Self.isDigit(b) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
  }

  private static func isIdentStart(_ b: UInt8) -> Bool {
    (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F
  }

  private static func isIdentContinue(_ b: UInt8) -> Bool {
    Self.isIdentStart(b) || Self.isDigit(b)
  }

  private static func isPunctuation(_ b: UInt8) -> Bool {
    switch b {
    case 0x28, 0x29, 0x2C, 0x2E, 0x3A, 0x3B, 0x5B, 0x5D, 0x7B, 0x7D:
      return true
    default:
      return false
    }
  }

  private static func isOperatorByte(_ b: UInt8) -> Bool {
    switch b {
    case 0x21, 0x25, 0x26, 0x2A, 0x2B, 0x2D, 0x2F, 0x3C, 0x3D, 0x3E, 0x3F, 0x5E, 0x7C, 0x7E:
      return true
    default:
      return false
    }
  }
}
