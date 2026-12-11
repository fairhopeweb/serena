extension CodeTokenizer {
  // MARK: - Markdown (with Fenced Code Sub-Language State)

  internal static func scanMarkdownLine(
    bytes: [UInt8],
    state: inout LineLexState,
    stepBudget: StepBudget,
    hitBudget: inout Bool
  ) -> [SyntaxToken] {
    var idx = 0
    while idx < bytes.count && Self.isASCIIWhitespace(bytes[idx]) { idx += 1 }

    if idx + 2 < bytes.count && (bytes[idx] == 0x60 || bytes[idx] == 0x7E)
      && bytes[idx + 1] == bytes[idx] && bytes[idx + 2] == bytes[idx]
    {
      let fenceChar = bytes[idx]
      if state.mode == .markdownFence && state.delimiter == fenceChar {
        state = .initial
      } else if state.mode == .normal {
        var infoStart = idx + 3
        while infoStart < bytes.count && bytes[infoStart] == fenceChar { infoStart += 1 }
        let infoText = String(decoding: bytes[infoStart..<bytes.count], as: UTF8.self)
        let subLang = CodeLanguage.fromInfoString(infoText)
        state = LineLexState(
          mode: .markdownFence, nestingDepth: 3, delimiter: fenceChar,
          subLanguageTag: subLang.compactTag
        )
      }
      return [
        SyntaxToken(
          kind: .attribute,
          text: String(decoding: bytes, as: UTF8.self),
          byteRange: 0..<bytes.count
        )
      ]
    }

    if state.mode == .markdownFence {
      let subLang = CodeLanguage.fromCompactTag(state.subLanguageTag)
      if subLang == .plain || subLang == .markdown {
        return [
          SyntaxToken(
            kind: .string,
            text: String(decoding: bytes, as: UTF8.self),
            byteRange: 0..<bytes.count
          )
        ]
      }
      var subState = LineLexState.initial
      let subGrammar = CodeLanguageGrammar.grammar(for: subLang)
      return Self.scanLine(
        bytes: bytes, language: subLang, grammar: subGrammar,
        state: &subState, stepBudget: stepBudget, hitBudget: &hitBudget
      )
    }

    return Self.scanMarkdownProseLine(
      bytes: bytes, leadingEnd: idx, stepBudget: stepBudget, hitBudget: &hitBudget
    )
  }

  private static func scanMarkdownProseLine(
    bytes: [UInt8],
    leadingEnd: Int,
    stepBudget: StepBudget,
    hitBudget: inout Bool
  ) -> [SyntaxToken] {
    var tokens: [SyntaxToken] = []
    var pendingPlain: Range<Int>?
    var idx = leadingEnd
    if idx > 0 {
      Self.recordToken(
        kind: .plain, start: 0, end: idx, bytes: bytes,
        pendingPlain: &pendingPlain, into: &tokens
      )
    }
    if idx < bytes.count && (bytes[idx] == 0x23 || bytes[idx] == 0x3E) {
      let kind: SyntaxTokenKind = bytes[idx] == 0x23 ? .keyword : .comment
      Self.recordToken(
        kind: kind, start: idx, end: bytes.count, bytes: bytes,
        pendingPlain: &pendingPlain, into: &tokens
      )
      return tokens
    }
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
      if bytes[idx] == 0x60 {
        var end = idx + 1
        while end < bytes.count && bytes[end] != 0x60 { end += 1 }
        if end < bytes.count { end += 1 }
        Self.recordToken(
          kind: .string, start: idx, end: end, bytes: bytes,
          pendingPlain: &pendingPlain, into: &tokens
        )
        idx = end
      } else {
        var end = idx + 1
        while end < bytes.count && bytes[end] != 0x60 { end += 1 }
        Self.recordToken(
          kind: .plain, start: idx, end: end, bytes: bytes,
          pendingPlain: &pendingPlain, into: &tokens
        )
        idx = end
      }
    }
    Self.flushPlain(&pendingPlain, bytes: bytes, into: &tokens)
    return tokens
  }

  // MARK: - HTML & XML Markup

  internal static func scanMarkupLine(
    bytes: [UInt8],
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
      let (kind, nextIdx) = Self.scanNextMarkupToken(bytes: bytes, from: idx, state: &state)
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

  private static func scanNextMarkupToken(
    bytes: [UInt8],
    from idx: Int,
    state: inout LineLexState
  ) -> (SyntaxTokenKind, Int) {
    if state.mode == .blockComment {
      return (.comment, Self.scanHTMLCommentClose(bytes: bytes, from: idx, state: &state))
    }
    if state.mode == .xmlTag {
      return Self.scanInsideXMLTag(bytes: bytes, from: idx, state: &state)
    }
    if bytes[idx] == 0x3C {
      if idx + 3 < bytes.count && bytes[idx + 1] == 0x21 && bytes[idx + 2] == 0x2D
        && bytes[idx + 3] == 0x2D
      {
        state = LineLexState(mode: .blockComment, nestingDepth: 1)
        return (.comment, Self.scanHTMLCommentClose(bytes: bytes, from: idx + 4, state: &state))
      }
      state = LineLexState(mode: .xmlTag)
      var tagEnd = idx + 1
      if tagEnd < bytes.count
        && (bytes[tagEnd] == 0x2F || bytes[tagEnd] == 0x21 || bytes[tagEnd] == 0x3F)
      {
        tagEnd += 1
      }
      while tagEnd < bytes.count && Self.isMarkupIdent(bytes[tagEnd]) { tagEnd += 1 }
      return (.keyword, tagEnd)
    }
    var end = idx + 1
    while end < bytes.count && bytes[end] != 0x3C { end += 1 }
    return (.plain, end)
  }

  private static func scanHTMLCommentClose(
    bytes: [UInt8],
    from idx: Int,
    state: inout LineLexState
  ) -> Int {
    var cursor = idx
    while cursor + 2 < bytes.count {
      if bytes[cursor] == 0x2D && bytes[cursor + 1] == 0x2D && bytes[cursor + 2] == 0x3E {
        state = .initial
        return cursor + 3
      }
      cursor += 1
    }
    return bytes.count
  }

  private static func scanInsideXMLTag(
    bytes: [UInt8],
    from idx: Int,
    state: inout LineLexState
  ) -> (SyntaxTokenKind, Int) {
    let b = bytes[idx]
    if Self.isASCIIWhitespace(b) {
      var end = idx + 1
      while end < bytes.count && Self.isASCIIWhitespace(bytes[end]) { end += 1 }
      return (.plain, end)
    }
    if b == 0x3E {
      state = .initial
      return (.keyword, idx + 1)
    }
    if (b == 0x2F || b == 0x3F) && idx + 1 < bytes.count && bytes[idx + 1] == 0x3E {
      state = .initial
      return (.keyword, idx + 2)
    }
    if b == 0x22 || b == 0x27 {
      var end = idx + 1
      while end < bytes.count && bytes[end] != b { end += 1 }
      if end < bytes.count { end += 1 }
      return (.string, end)
    }
    if b == 0x3D { return (.operator, idx + 1) }
    if Self.isMarkupIdent(b) {
      var end = idx + 1
      while end < bytes.count && Self.isMarkupIdent(bytes[end]) { end += 1 }
      return (.attribute, end)
    }
    if b >= 0x80 {
      return (.attribute, Self.advanceUTF8Scalar(bytes: bytes, from: idx))
    }
    return (.punctuation, idx + 1)
  }

  internal static func isMarkupIdent(_ b: UInt8) -> Bool {
    Self.isIdentContinue(b) || b == 0x2D || b == 0x3A
  }
}
