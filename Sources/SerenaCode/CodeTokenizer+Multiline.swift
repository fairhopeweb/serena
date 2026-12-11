extension CodeTokenizer {
  // MARK: - Line & Block Comments

  internal static func startsLineComment(
    bytes: [UInt8],
    at idx: Int,
    style: LineCommentStyle
  ) -> Bool {
    let b = bytes[idx]
    switch style {
    case .none: return false
    case .doubleSlash: return b == 0x2F && idx + 1 < bytes.count && bytes[idx + 1] == 0x2F
    case .hash: return b == 0x23
    case .doubleDash: return b == 0x2D && idx + 1 < bytes.count && bytes[idx + 1] == 0x2D
    case .semicolon: return b == 0x3B
    case .percent: return b == 0x25
    case .hashOrSemicolon: return b == 0x23 || b == 0x3B
    case .doubleSlashOrHash:
      return b == 0x23 || (b == 0x2F && idx + 1 < bytes.count && bytes[idx + 1] == 0x2F)
    }
  }

  internal static func startsAnyComment(
    bytes: [UInt8],
    at idx: Int,
    grammar: LanguageGrammar
  ) -> Bool {
    if Self.startsLineComment(bytes: bytes, at: idx, style: grammar.lineComment) { return true }
    guard idx + 1 < bytes.count else { return false }
    let a = bytes[idx]
    let b = bytes[idx + 1]
    switch grammar.blockComment {
    case .cStyle, .nestedCStyle: return a == 0x2F && b == 0x2A
    case .haskell: return a == 0x7B && b == 0x2D
    case .ocaml: return a == 0x28 && b == 0x2A
    case .powershell: return a == 0x3C && b == 0x23
    case .julia: return a == 0x23 && b == 0x3D
    case .lua: return a == 0x2D && b == 0x2D && idx + 3 < bytes.count && bytes[idx + 2] == 0x5B
    case .html, .none: return false
    }
  }

  internal static func scanBlockCommentStart(
    bytes: [UInt8],
    from idx: Int,
    style: BlockCommentStyle,
    state: inout LineLexState
  ) -> Int? {
    guard idx + 1 < bytes.count else { return nil }
    let a = bytes[idx]
    let b = bytes[idx + 1]
    switch style {
    case .none, .html: return nil
    case .cStyle, .nestedCStyle:
      guard a == 0x2F && b == 0x2A else { return nil }
      state = LineLexState(mode: .blockComment, nestingDepth: 1)
      return Self.continueBlockComment(bytes: bytes, from: idx + 2, style: style, state: &state)
    case .haskell:
      guard a == 0x7B && b == 0x2D else { return nil }
      state = LineLexState(mode: .blockComment, nestingDepth: 1)
      return Self.continueBlockComment(bytes: bytes, from: idx + 2, style: style, state: &state)
    case .ocaml:
      guard a == 0x28 && b == 0x2A else { return nil }
      state = LineLexState(mode: .blockComment, nestingDepth: 1)
      return Self.continueBlockComment(bytes: bytes, from: idx + 2, style: style, state: &state)
    case .powershell:
      guard a == 0x3C && b == 0x23 else { return nil }
      state = LineLexState(mode: .blockComment, nestingDepth: 1)
      return Self.continueBlockComment(bytes: bytes, from: idx + 2, style: style, state: &state)
    case .julia:
      guard a == 0x23 && b == 0x3D else { return nil }
      state = LineLexState(mode: .blockComment, nestingDepth: 1)
      return Self.continueBlockComment(bytes: bytes, from: idx + 2, style: style, state: &state)
    case .lua:
      guard a == 0x2D && b == 0x2D,
        let (eqCount, bodyStart) = Self.matchLuaLongBracketOpen(bytes: bytes, at: idx + 2)
      else { return nil }
      state = LineLexState(mode: .blockComment, nestingDepth: UInt16(clamping: eqCount))
      return Self.continueBlockComment(bytes: bytes, from: bodyStart, style: .lua, state: &state)
    }
  }

  internal static func continueBlockComment(
    bytes: [UInt8],
    from idx: Int,
    style: BlockCommentStyle,
    state: inout LineLexState
  ) -> Int {
    if style == .lua {
      return Self.scanLuaLongBracketClose(
        bytes: bytes, from: idx, eqCount: Int(state.nestingDepth), state: &state
      )
    }
    let (open0, open1, close0, close1, nested): (UInt8, UInt8, UInt8, UInt8, Bool)
    switch style {
    case .cStyle: (open0, open1, close0, close1, nested) = (0x2F, 0x2A, 0x2A, 0x2F, false)
    case .nestedCStyle: (open0, open1, close0, close1, nested) = (0x2F, 0x2A, 0x2A, 0x2F, true)
    case .haskell: (open0, open1, close0, close1, nested) = (0x7B, 0x2D, 0x2D, 0x7D, true)
    case .ocaml: (open0, open1, close0, close1, nested) = (0x28, 0x2A, 0x2A, 0x29, true)
    case .powershell: (open0, open1, close0, close1, nested) = (0x3C, 0x23, 0x23, 0x3E, false)
    case .julia: (open0, open1, close0, close1, nested) = (0x23, 0x3D, 0x3D, 0x23, true)
    case .html, .lua, .none:
      state = .initial
      return bytes.count
    }

    var depth = max(Int(state.nestingDepth), 1)
    var cursor = idx
    while cursor + 1 < bytes.count {
      if nested && bytes[cursor] == open0 && bytes[cursor + 1] == open1 {
        depth += 1
        cursor += 2
        continue
      }
      if bytes[cursor] == close0 && bytes[cursor + 1] == close1 {
        depth -= 1
        cursor += 2
        if depth <= 0 {
          state = .initial
          return cursor
        }
        continue
      }
      cursor += 1
    }
    state.nestingDepth = UInt16(clamping: depth)
    return bytes.count
  }

  // MARK: - Multiline & Single-Line Strings

  internal static func scanStringStart(
    bytes: [UInt8],
    from idx: Int,
    strings: StringStyleFlags,
    state: inout LineLexState
  ) -> Int? {
    if let end = Self.scanMultilineStringStart(
      bytes: bytes, from: idx, strings: strings, state: &state)
    {
      return end
    }
    let b = bytes[idx]
    let singleLineQuote =
      (b == 0x22 && strings.contains(.doubleQuote))
      || (b == 0x27 && strings.contains(.singleQuote))
      || (b == 0x60 && strings.contains(.backtick))
    guard singleLineQuote else { return nil }

    let disableEscape = b == 0x27 && strings.contains(.noEscapeSingle)
    var cursor = idx + 1
    while cursor < bytes.count {
      let c = bytes[cursor]
      if !disableEscape && c == 0x5C && cursor + 1 < bytes.count {
        cursor = Self.advanceUTF8Scalar(bytes: bytes, from: cursor + 1)
        continue
      }
      if c == b { return cursor + 1 }
      cursor += 1
    }
    return bytes.count
  }

  private static func scanMultilineStringStart(
    bytes: [UInt8],
    from idx: Int,
    strings: StringStyleFlags,
    state: inout LineLexState
  ) -> Int? {
    let b = bytes[idx]
    if strings.contains(.rustRaw) && b == 0x72 {
      var cursor = idx + 1
      var hashes = 0
      while cursor < bytes.count && bytes[cursor] == 0x23 {
        hashes += 1
        cursor += 1
      }
      if cursor < bytes.count && bytes[cursor] == 0x22 {
        state = LineLexState(
          mode: .multilineString, nestingDepth: UInt16(clamping: hashes), delimiter: 0x72
        )
        return Self.continueMultilineString(
          bytes: bytes, from: cursor + 1, strings: strings, state: &state
        )
      }
    }
    if strings.contains(.luaLongBracket),
      let (eqCount, bodyStart) = Self.matchLuaLongBracketOpen(bytes: bytes, at: idx)
    {
      state = LineLexState(
        mode: .multilineString, nestingDepth: UInt16(clamping: eqCount), delimiter: 0x5B
      )
      return Self.continueMultilineString(
        bytes: bytes, from: bodyStart, strings: strings, state: &state
      )
    }
    if strings.contains(.nixIndented) && b == 0x27 && idx + 1 < bytes.count
      && bytes[idx + 1] == 0x27
    {
      state = LineLexState(mode: .multilineString, nestingDepth: 2, delimiter: 0x27)
      return Self.continueMultilineString(
        bytes: bytes, from: idx + 2, strings: strings, state: &state
      )
    }
    if ((b == 0x22 && strings.contains(.tripleDouble))
      || (b == 0x27 && strings.contains(.tripleSingle)))
      && idx + 2 < bytes.count && bytes[idx + 1] == b && bytes[idx + 2] == b
    {
      state = LineLexState(mode: .multilineString, nestingDepth: 3, delimiter: b)
      return Self.continueMultilineString(
        bytes: bytes, from: idx + 3, strings: strings, state: &state
      )
    }
    if b == 0x60 && strings.contains(.multilineBacktick) {
      state = LineLexState(mode: .multilineString, nestingDepth: 1, delimiter: 0x60)
      return Self.continueMultilineString(
        bytes: bytes, from: idx + 1, strings: strings, state: &state
      )
    }
    return nil
  }

  internal static func continueMultilineString(
    bytes: [UInt8],
    from idx: Int,
    strings: StringStyleFlags,
    state: inout LineLexState
  ) -> Int {
    _ = strings
    if state.delimiter == 0x5B {
      return Self.scanLuaLongBracketClose(
        bytes: bytes, from: idx, eqCount: Int(state.nestingDepth), state: &state
      )
    }
    if state.delimiter == 0x72 {
      let hashes = Int(state.nestingDepth)
      var cursor = idx
      while cursor < bytes.count {
        if bytes[cursor] == 0x22 {
          var matched = 0
          while matched < hashes && cursor + 1 + matched < bytes.count
            && bytes[cursor + 1 + matched] == 0x23
          {
            matched += 1
          }
          if matched == hashes {
            state = .initial
            return cursor + 1 + hashes
          }
        }
        cursor += 1
      }
      return bytes.count
    }

    let delim = state.delimiter
    let count = max(Int(state.nestingDepth), 1)
    var cursor = idx
    while cursor < bytes.count {
      if bytes[cursor] == 0x5C && cursor + 1 < bytes.count && count != 2 {
        cursor = Self.advanceUTF8Scalar(bytes: bytes, from: cursor + 1)
        continue
      }
      if bytes[cursor] == delim {
        var matched = 1
        while matched < count && cursor + matched < bytes.count
          && bytes[cursor + matched] == delim
        {
          matched += 1
        }
        if matched == count {
          state = .initial
          return cursor + count
        }
      }
      cursor += 1
    }
    return bytes.count
  }

  private static func matchLuaLongBracketOpen(bytes: [UInt8], at idx: Int) -> (Int, Int)? {
    guard idx < bytes.count && bytes[idx] == 0x5B else { return nil }
    var cursor = idx + 1
    var eqCount = 0
    while cursor < bytes.count && bytes[cursor] == 0x3D {
      eqCount += 1
      cursor += 1
    }
    guard cursor < bytes.count && bytes[cursor] == 0x5B else { return nil }
    return (eqCount, cursor + 1)
  }

  private static func scanLuaLongBracketClose(
    bytes: [UInt8],
    from idx: Int,
    eqCount: Int,
    state: inout LineLexState
  ) -> Int {
    var cursor = idx
    while cursor < bytes.count {
      if bytes[cursor] == 0x5D {
        var matched = 0
        while matched < eqCount && cursor + 1 + matched < bytes.count
          && bytes[cursor + 1 + matched] == 0x3D
        {
          matched += 1
        }
        if matched == eqCount && cursor + 1 + matched < bytes.count
          && bytes[cursor + 1 + matched] == 0x5D
        {
          state = .initial
          return cursor + 2 + matched
        }
      }
      cursor += 1
    }
    return bytes.count
  }
}
