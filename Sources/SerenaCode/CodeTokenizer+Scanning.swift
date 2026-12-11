private import SerenaCore

extension CodeTokenizer {
  internal static func scanLine(
    bytes: [UInt8],
    language: CodeLanguage,
    grammar: LanguageGrammar,
    state: inout LineLexState,
    stepBudget: StepBudget,
    hitBudget: inout Bool
  ) -> [SyntaxToken] {
    switch grammar.specialMode {
    case .markdown:
      return Self.scanMarkdownLine(
        bytes: bytes, state: &state, stepBudget: stepBudget, hitBudget: &hitBudget
      )
    case .markup:
      return Self.scanMarkupLine(
        bytes: bytes, state: &state, stepBudget: stepBudget, hitBudget: &hitBudget
      )
    case .diff:
      return Self.scanDiffLine(bytes: bytes)
    case .csv:
      return Self.scanCSVLine(bytes: bytes, stepBudget: stepBudget, hitBudget: &hitBudget)
    case .regex:
      return Self.scanRegexLine(bytes: bytes, stepBudget: stepBudget, hitBudget: &hitBudget)
    case .css:
      return Self.scanCSSLine(
        bytes: bytes, grammar: grammar, state: &state, stepBudget: stepBudget,
        hitBudget: &hitBudget
      )
    case .yaml, .toml, .ini:
      return Self.scanConfigLine(
        bytes: bytes, grammar: grammar, state: &state, stepBudget: stepBudget,
        hitBudget: &hitBudget
      )
    case .dockerfile, .makefile, .standard:
      return Self.scanStandardLine(
        bytes: bytes, grammar: grammar, state: &state, stepBudget: stepBudget,
        hitBudget: &hitBudget
      )
    }
  }

  internal static func scanStandardLine(
    bytes: [UInt8],
    grammar: LanguageGrammar,
    state: inout LineLexState,
    stepBudget: StepBudget,
    hitBudget: inout Bool
  ) -> [SyntaxToken] {
    var tokens: [SyntaxToken] = []
    var pendingPlain: Range<Int>?
    var idx = 0
    var steps = 0

    while idx < bytes.count {
      if steps >= stepBudget.maxSteps {
        hitBudget = true
        Self.recordToken(
          kind: .plain, start: idx, end: bytes.count, bytes: bytes,
          pendingPlain: &pendingPlain, into: &tokens
        )
        break
      }
      steps += 1

      if state.mode == .blockComment {
        let nextIdx = Self.continueBlockComment(
          bytes: bytes, from: idx, style: grammar.blockComment, state: &state
        )
        let bounded = min(max(nextIdx, idx + 1), bytes.count)
        Self.recordToken(
          kind: .comment, start: idx, end: bounded, bytes: bytes,
          pendingPlain: &pendingPlain, into: &tokens
        )
        idx = bounded
        continue
      }

      if state.mode == .multilineString {
        let nextIdx = Self.continueMultilineString(
          bytes: bytes, from: idx, strings: grammar.strings, state: &state
        )
        let bounded = min(max(nextIdx, idx + 1), bytes.count)
        Self.recordToken(
          kind: .string, start: idx, end: bounded, bytes: bytes,
          pendingPlain: &pendingPlain, into: &tokens
        )
        idx = bounded
        continue
      }

      let (kind, nextIdx) = Self.scanNextStandardToken(
        bytes: bytes, from: idx, grammar: grammar, state: &state
      )
      let bounded = min(max(nextIdx, idx + 1), bytes.count)
      Self.recordToken(
        kind: kind, start: idx, end: bounded, bytes: bytes,
        pendingPlain: &pendingPlain, into: &tokens
      )
      idx = bounded
    }
    Self.flushPlain(&pendingPlain, bytes: bytes, into: &tokens)
    return tokens
  }

  private static func scanNextStandardToken(
    bytes: [UInt8],
    from idx: Int,
    grammar: LanguageGrammar,
    state: inout LineLexState
  ) -> (SyntaxTokenKind, Int) {
    let b = bytes[idx]
    if Self.isASCIIWhitespace(b) {
      var end = idx + 1
      while end < bytes.count && Self.isASCIIWhitespace(bytes[end]) { end += 1 }
      return (.plain, end)
    }
    if let end = Self.scanBlockCommentStart(
      bytes: bytes, from: idx, style: grammar.blockComment, state: &state)
    {
      return (.comment, end)
    }
    if Self.startsLineComment(bytes: bytes, at: idx, style: grammar.lineComment) {
      return (.comment, bytes.count)
    }
    if let end = Self.scanAttribute(bytes: bytes, from: idx, flags: grammar.attributes) {
      return (.attribute, end)
    }
    if let end = Self.scanStringStart(
      bytes: bytes, from: idx, strings: grammar.strings, state: &state)
    {
      return (.string, end)
    }
    if Self.isDigit(b) {
      return (.number, Self.scanNumber(bytes: bytes, from: idx))
    }
    if Self.isIdentStart(b) {
      let end = Self.scanIdentifier(bytes: bytes, from: idx)
      let word = String(decoding: bytes[idx..<end], as: UTF8.self)
      if grammar.specialMode == .makefile && end < bytes.count && bytes[end] == 0x3A {
        return (.attribute, end)
      }
      return (Self.classifyWord(word, grammar: grammar), end)
    }
    if Self.isPunctuation(b) {
      return (.punctuation, idx + 1)
    }
    if Self.isOperatorByte(b) {
      var end = idx + 1
      while end < bytes.count && Self.isOperatorByte(bytes[end])
        && !Self.startsAnyComment(bytes: bytes, at: end, grammar: grammar)
      {
        end += 1
      }
      return (.operator, end)
    }
    var end = Self.advanceUTF8Scalar(bytes: bytes, from: idx)
    while end < bytes.count && bytes[end] >= 0x80 {
      end = Self.advanceUTF8Scalar(bytes: bytes, from: end)
    }
    return (.plain, end)
  }

  /// Advances past one UTF-8 scalar starting at `idx`, skipping continuation bytes (`0x80...0xBF`).
  internal static func advanceUTF8Scalar(bytes: [UInt8], from idx: Int) -> Int {
    var end = idx + 1
    while end < bytes.count && (bytes[end] & 0xC0) == 0x80 {
      end += 1
    }
    return end
  }

  private static func scanAttribute(
    bytes: [UInt8],
    from idx: Int,
    flags: AttributeStyleFlags
  ) -> Int? {
    let b = bytes[idx]
    if (flags.contains(.atIdent) && b == 0x40) || (flags.contains(.hashDirective) && b == 0x23) {
      let next = idx + 1
      if next < bytes.count && Self.isIdentStart(bytes[next]) {
        return Self.scanIdentifier(bytes: bytes, from: next)
      }
    }
    if flags.contains(.rustAttr) && b == 0x23 {
      return Self.scanRustAttribute(bytes: bytes, from: idx)
    }
    if flags.contains(.rustLifetime) && b == 0x27 && idx + 1 < bytes.count
      && Self.isIdentStart(bytes[idx + 1])
    {
      let identEnd = Self.scanIdentifier(bytes: bytes, from: idx + 1)
      if identEnd < bytes.count && bytes[identEnd] == 0x27 && identEnd == idx + 2 {
        return nil
      }
      return identEnd
    }
    if flags.contains(.dollarVar) && b == 0x24 && idx + 1 < bytes.count {
      let next = bytes[idx + 1]
      if next == 0x7B || next == 0x28 {
        let close: UInt8 = next == 0x7B ? 0x7D : 0x29
        var cursor = idx + 2
        while cursor < bytes.count && bytes[cursor] != close { cursor += 1 }
        return cursor < bytes.count ? cursor + 1 : bytes.count
      }
      if Self.isIdentStart(next) {
        return Self.scanIdentifier(bytes: bytes, from: idx + 1)
      }
    }
    if flags.contains(.colonAtom) && b == 0x3A && idx + 1 < bytes.count
      && Self.isIdentStart(bytes[idx + 1])
    {
      return Self.scanIdentifier(bytes: bytes, from: idx + 1)
    }
    return nil
  }

  private static func scanRustAttribute(bytes: [UInt8], from idx: Int) -> Int? {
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

  internal static func scanNumber(bytes: [UInt8], from idx: Int) -> Int {
    var end = idx + 1
    if bytes[idx] == 0x30 && end < bytes.count {
      let p = bytes[end]
      if p == 0x78 || p == 0x58 || p == 0x62 || p == 0x42 || p == 0x6F || p == 0x4F {
        end += 1
        while end < bytes.count && (Self.isHexDigit(bytes[end]) || bytes[end] == 0x5F) { end += 1 }
        return end
      }
    }
    while end < bytes.count && (Self.isDigit(bytes[end]) || bytes[end] == 0x5F) { end += 1 }
    if end + 1 < bytes.count && bytes[end] == 0x2E && Self.isDigit(bytes[end + 1]) {
      end += 1
      while end < bytes.count && (Self.isDigit(bytes[end]) || bytes[end] == 0x5F) { end += 1 }
    }
    if end < bytes.count && (bytes[end] == 0x65 || bytes[end] == 0x45) {
      var exp = end + 1
      if exp < bytes.count && (bytes[exp] == 0x2B || bytes[exp] == 0x2D) { exp += 1 }
      if exp < bytes.count && Self.isDigit(bytes[exp]) {
        end = exp + 1
        while end < bytes.count && (Self.isDigit(bytes[end]) || bytes[end] == 0x5F) { end += 1 }
      }
    }
    return end
  }

  internal static func classifyWord(_ word: String, grammar: LanguageGrammar) -> SyntaxTokenKind {
    let probe = grammar.caseInsensitiveKeywords ? word.lowercasedASCII() : word
    if grammar.keywords.contains(probe) { return .keyword }
    if grammar.builtinTypes.contains(probe) || grammar.builtinTypes.contains(word) { return .type }
    if grammar.pascalCaseIsType, let first = word.utf8.first, first >= 0x41 && first <= 0x5A {
      return .type
    }
    return .plain
  }

  internal static func scanIdentifier(bytes: [UInt8], from idx: Int) -> Int {
    var end = idx + 1
    while end < bytes.count && Self.isIdentContinue(bytes[end]) { end += 1 }
    return end
  }

  internal static func isASCIIWhitespace(_ b: UInt8) -> Bool {
    b == 0x20 || b == 0x09 || b == 0x0D
  }

  internal static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }

  internal static func isHexDigit(_ b: UInt8) -> Bool {
    Self.isDigit(b) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
  }

  internal static func isIdentStart(_ b: UInt8) -> Bool {
    (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F
  }

  internal static func isIdentContinue(_ b: UInt8) -> Bool {
    Self.isIdentStart(b) || Self.isDigit(b)
  }

  internal static func isPunctuation(_ b: UInt8) -> Bool {
    switch b {
    case 0x28, 0x29, 0x2C, 0x2E, 0x3A, 0x3B, 0x5B, 0x5D, 0x7B, 0x7D: return true
    default: return false
    }
  }

  internal static func isOperatorByte(_ b: UInt8) -> Bool {
    switch b {
    case 0x21, 0x25, 0x26, 0x2A, 0x2B, 0x2D, 0x2F, 0x3C, 0x3D, 0x3E, 0x3F, 0x5E, 0x7C, 0x7E:
      return true
    default: return false
    }
  }
}
