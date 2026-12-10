private import SerenaCore

extension CodeTokenizer {
  // MARK: - CSS / SCSS

  internal static func scanCSSLine(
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
      let (kind, nextIdx) = Self.scanNextCSSToken(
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

  private static func scanNextCSSToken(
    bytes: [UInt8],
    from idx: Int,
    grammar: LanguageGrammar,
    state: inout LineLexState
  ) -> (SyntaxTokenKind, Int) {
    if state.mode == .blockComment {
      let end = Self.continueBlockComment(bytes: bytes, from: idx, style: .cStyle, state: &state)
      return (.comment, end)
    }
    let b = bytes[idx]
    if Self.isASCIIWhitespace(b) {
      var end = idx + 1
      while end < bytes.count && Self.isASCIIWhitespace(bytes[end]) { end += 1 }
      return (.plain, end)
    }
    if let end = Self.scanBlockCommentStart(
      bytes: bytes, from: idx, style: .cStyle, state: &state)
    {
      return (.comment, end)
    }
    if Self.startsLineComment(bytes: bytes, at: idx, style: grammar.lineComment) {
      return (.comment, bytes.count)
    }
    if (b == 0x40 || b == 0x24) && idx + 1 < bytes.count && Self.isMarkupIdent(bytes[idx + 1]) {
      var end = idx + 2
      while end < bytes.count && Self.isMarkupIdent(bytes[end]) { end += 1 }
      return (.attribute, end)
    }
    if b == 0x23 && idx + 1 < bytes.count && Self.isHexDigit(bytes[idx + 1]) {
      var end = idx + 2
      while end < bytes.count && Self.isHexDigit(bytes[end]) { end += 1 }
      return (.number, end)
    }
    if let end = Self.scanStringStart(
      bytes: bytes, from: idx, strings: grammar.strings, state: &state)
    {
      return (.string, end)
    }
    if Self.isDigit(b) {
      var end = Self.scanNumber(bytes: bytes, from: idx)
      while end < bytes.count && (Self.isIdentStart(bytes[end]) || bytes[end] == 0x25) { end += 1 }
      return (.number, end)
    }
    if Self.isIdentStart(b) || b == 0x2D {
      var end = idx + 1
      while end < bytes.count && (Self.isIdentContinue(bytes[end]) || bytes[end] == 0x2D) {
        end += 1
      }
      let word = String(decoding: bytes[idx..<end], as: UTF8.self)
      let isProp = end < bytes.count && bytes[end] == 0x3A
      return (isProp ? .type : (grammar.keywords.contains(word) ? .keyword : .plain), end)
    }
    if b >= 0x80 {
      return (.plain, Self.advanceUTF8Scalar(bytes: bytes, from: idx))
    }
    return (Self.isPunctuation(b) ? .punctuation : .operator, idx + 1)
  }

  // MARK: - YAML / TOML / INI

  internal static func scanConfigLine(
    bytes: [UInt8],
    grammar: LanguageGrammar,
    state: inout LineLexState,
    stepBudget: StepBudget,
    hitBudget: inout Bool
  ) -> [SyntaxToken] {
    if state.mode == .multilineString {
      return Self.scanStandardLine(
        bytes: bytes, grammar: grammar, state: &state, stepBudget: stepBudget,
        hitBudget: &hitBudget
      )
    }
    var idx = 0
    while idx < bytes.count && Self.isASCIIWhitespace(bytes[idx]) { idx += 1 }
    if idx < bytes.count && bytes[idx] == 0x5B
      && (grammar.specialMode == .toml || grammar.specialMode == .ini)
    {
      var tokens: [SyntaxToken] = []
      var pendingPlain: Range<Int>?
      if idx > 0 {
        Self.recordToken(
          kind: .plain, start: 0, end: idx, bytes: bytes,
          pendingPlain: &pendingPlain, into: &tokens
        )
      }
      Self.recordToken(
        kind: .attribute, start: idx, end: bytes.count, bytes: bytes,
        pendingPlain: &pendingPlain, into: &tokens
      )
      return tokens
    }
    return Self.scanStandardLine(
      bytes: bytes, grammar: grammar, state: &state, stepBudget: stepBudget,
      hitBudget: &hitBudget
    )
  }

  // MARK: - Diff, CSV, & Regex

  internal static func scanDiffLine(bytes: [UInt8]) -> [SyntaxToken] {
    let text = String(decoding: bytes, as: UTF8.self)
    let range = 0..<bytes.count
    let kind: SyntaxTokenKind
    if text.hasPrefix("+++") || text.hasPrefix("---") || text.hasPrefix("diff ")
      || text.hasPrefix("index ")
    {
      kind = .attribute
    } else if text.hasPrefix("@@") {
      kind = .keyword
    } else if bytes[0] == 0x2B {
      kind = .string
    } else if bytes[0] == 0x2D {
      kind = .operator
    } else {
      kind = .plain
    }
    return [SyntaxToken(kind: kind, text: text, byteRange: range)]
  }

  internal static func scanCSVLine(
    bytes: [UInt8],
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
      let b = bytes[idx]
      if b == 0x2C || b == 0x09 {
        Self.recordToken(
          kind: .punctuation, start: idx, end: idx + 1, bytes: bytes,
          pendingPlain: &pendingPlain, into: &tokens
        )
        idx += 1
      } else if b == 0x22 {
        var end = idx + 1
        while end < bytes.count {
          if bytes[end] == 0x22 {
            if end + 1 < bytes.count && bytes[end + 1] == 0x22 {
              end += 2
              continue
            }
            end += 1
            break
          }
          end += 1
        }
        Self.recordToken(
          kind: .string, start: idx, end: end, bytes: bytes,
          pendingPlain: &pendingPlain, into: &tokens
        )
        idx = end
      } else {
        var end = idx + 1
        while end < bytes.count && bytes[end] != 0x2C && bytes[end] != 0x09 { end += 1 }
        let field = String(decoding: bytes[idx..<end], as: UTF8.self).trimmingASCIIWhitespace()
        let kind: SyntaxTokenKind = (!field.isEmpty && Double(field) != nil) ? .number : .plain
        Self.recordToken(
          kind: kind, start: idx, end: end, bytes: bytes,
          pendingPlain: &pendingPlain, into: &tokens
        )
        idx = end
      }
    }
    Self.flushPlain(&pendingPlain, bytes: bytes, into: &tokens)
    return tokens
  }

  internal static func scanRegexLine(
    bytes: [UInt8],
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
      let (kind, end) = Self.scanNextRegexToken(bytes: bytes, from: idx)
      Self.recordToken(
        kind: kind, start: idx, end: end, bytes: bytes,
        pendingPlain: &pendingPlain, into: &tokens
      )
      idx = end
    }
    Self.flushPlain(&pendingPlain, bytes: bytes, into: &tokens)
    return tokens
  }

  private static func scanNextRegexToken(bytes: [UInt8], from idx: Int) -> (SyntaxTokenKind, Int) {
    let b = bytes[idx]
    if b == 0x5C && idx + 1 < bytes.count {
      return (.attribute, Self.advanceUTF8Scalar(bytes: bytes, from: idx + 1))
    }
    if b == 0x5B {
      var end = idx + 1
      while end < bytes.count && bytes[end] != 0x5D {
        if bytes[end] == 0x5C && end + 1 < bytes.count {
          end = Self.advanceUTF8Scalar(bytes: bytes, from: end + 1)
        } else {
          end = Self.advanceUTF8Scalar(bytes: bytes, from: end)
        }
      }
      return (.type, end < bytes.count ? end + 1 : end)
    }
    if b == 0x7B {
      var end = idx + 1
      while end < bytes.count && bytes[end] != 0x7D { end += 1 }
      return (.number, end < bytes.count ? end + 1 : end)
    }
    if b == 0x5E || b == 0x24 || b == 0x2A || b == 0x2B || b == 0x3F || b == 0x7C {
      return (.operator, idx + 1)
    }
    if b == 0x28 || b == 0x29 { return (.keyword, idx + 1) }
    return (.string, Self.advanceUTF8Scalar(bytes: bytes, from: idx))
  }
}
