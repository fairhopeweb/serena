/// Unified Unicode UAX #24 script and fallback bucket identifier used for OpenType shaping
/// (`openTypeTag`) and automatic system fallback font selection.
@frozen
package enum UnicodeScript: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case common = 0
  case inherited = 1
  case latin = 2
  case greek = 3
  case cyrillic = 4
  case arabic = 5
  case hebrew = 6
  case syriac = 7
  case thaana = 8
  case nko = 9
  case mandaic = 10
  case devanagari = 11
  case bengali = 12
  case gurmukhi = 13
  case gujarati = 14
  case oriya = 15
  case tamil = 16
  case telugu = 17
  case kannada = 18
  case malayalam = 19
  case sinhala = 20
  case thai = 21
  case lao = 22
  case tibetan = 23
  case myanmar = 24
  case georgian = 25
  case armenian = 26
  case ethiopic = 27
  case hangul = 28
  case hiragana = 29
  case katakana = 30
  case han = 31
  case bopomofo = 32
  case khmer = 33
  case emoji = 34
  case symbols = 35
  case unknown = 36

  /// Four-byte OpenType script tag (`DFLT`, `latn`, `arab`, `deva`, `hani`, etc.).
  @inlinable
  package var openTypeTag: UInt32 {
    switch self {
    case .common, .inherited, .emoji, .symbols, .unknown: return 0x4446_4C54  // 'DFLT'
    case .latin: return 0x6C61_746E  // 'latn'
    case .greek: return 0x6772_656B  // 'grek'
    case .cyrillic: return 0x6379_726C  // 'cyrl'
    case .arabic: return 0x6172_6162  // 'arab'
    case .hebrew: return 0x6865_6272  // 'hebr'
    case .syriac: return 0x7379_7263  // 'syrc'
    case .thaana: return 0x7468_6161  // 'thaa'
    case .nko: return 0x6E6B_6F20  // 'nko '
    case .mandaic: return 0x6D61_6E64  // 'mand'
    case .devanagari: return 0x6465_7661  // 'deva'
    case .bengali: return 0x6265_6E67  // 'beng'
    case .gurmukhi: return 0x6775_7275  // 'guru'
    case .gujarati: return 0x6775_6A72  // 'gujr'
    case .oriya: return 0x6F72_7961  // 'orya'
    case .tamil: return 0x7461_6D6C  // 'taml'
    case .telugu: return 0x7465_6C75  // 'telu'
    case .kannada: return 0x6B6E_6461  // 'knda'
    case .malayalam: return 0x6D6C_796D  // 'mlym'
    case .sinhala: return 0x7369_6E68  // 'sinh'
    case .thai: return 0x7468_6169  // 'thai'
    case .lao: return 0x6C61_6F20  // 'lao '
    case .tibetan: return 0x7469_6274  // 'tibt'
    case .myanmar: return 0x6D79_6D72  // 'mymr'
    case .georgian: return 0x6765_6F72  // 'geor'
    case .armenian: return 0x6172_6D6E  // 'armn'
    case .ethiopic: return 0x6574_6869  // 'ethi'
    case .hangul: return 0x6861_6E67  // 'hang'
    case .hiragana, .katakana: return 0x6B61_6E61  // 'kana'
    case .han: return 0x6861_6E69  // 'hani'
    case .bopomofo: return 0x626F_706F  // 'bopo'
    case .khmer: return 0x6B68_6D72  // 'khmr'
    }
  }

  /// `true` for cursive joining scripts requiring `ArabicShaping` positional masks.
  @inlinable
  package var usesArabicJoining: Bool {
    self == .arabic || self == .syriac || self == .nko || self == .mandaic
  }

  /// `true` when this script inherits its resolved run script from adjacent characters.
  @inlinable
  package var isNeutral: Bool {
    self == .common || self == .inherited
  }

  /// Splits `text` into contiguous UAX #24 script runs, resolving `.common` and `.inherited`
  /// scalars (punctuation, digits, combining marks) to their neighboring concrete script.
  package static func splitScriptRuns(in text: String) -> [ScriptRun] {
    guard !text.isEmpty else { return [] }
    var rawScripts: [UnicodeScript] = []
    var byteStarts: [Int] = []
    var byteEnds: [Int] = []
    rawScripts.reserveCapacity(text.unicodeScalars.count)
    byteStarts.reserveCapacity(text.unicodeScalars.count)
    byteEnds.reserveCapacity(text.unicodeScalars.count)

    var offset = 0
    var firstConcrete: UnicodeScript?
    for scalar in text.unicodeScalars {
      let sc = Self.of(scalar)
      if firstConcrete == nil && !sc.isNeutral {
        firstConcrete = sc
      }
      let w = UTF8.width(scalar)
      rawScripts.append(sc)
      byteStarts.append(offset)
      offset += w
      byteEnds.append(offset)
    }

    var resolved = firstConcrete ?? .common
    var runs: [ScriptRun] = []
    var runStart = 0
    var runScript = rawScripts[0].isNeutral ? resolved : rawScripts[0]
    resolved = runScript

    for idx in 1..<rawScripts.count {
      let current = rawScripts[idx]
      let effective = current.isNeutral ? resolved : current
      if effective != runScript {
        let range = byteStarts[runStart]..<byteEnds[idx - 1]
        runs.append(ScriptRun(byteRange: range, script: runScript))
        runStart = idx
        runScript = effective
      }
      if !current.isNeutral {
        resolved = current
      }
    }
    let finalRange = byteStarts[runStart]..<byteEnds[rawScripts.count - 1]
    runs.append(ScriptRun(byteRange: finalRange, script: runScript))
    return runs
  }

  /// Returns the Unicode UAX #24 `UnicodeScript` property of `scalar`.
  package static func of(_ scalar: Unicode.Scalar) -> UnicodeScript {
    let v = scalar.value
    if let alpha = alphabeticScript(v) { return alpha }
    if let southEast = southAndEastAsianScript(v) { return southEast }
    if isInheritedScalar(v) { return .inherited }
    return .common
  }

  private static func alphabeticScript(_ v: UInt32) -> UnicodeScript? {
    switch v {
    case 0x0041...0x005A, 0x0061...0x007A, 0x00AA, 0x00BA, 0x00C0...0x00D6,
      0x00D8...0x00F6, 0x00F8...0x02B8, 0x1D00...0x1DBF, 0x1E00...0x1EFF,
      0x2C60...0x2C7F, 0xA720...0xA7FF, 0xAB30...0xAB6F, 0xFB00...0xFB06:
      return .latin
    case 0x0370...0x03FF, 0x1F00...0x1FFF: return .greek
    case 0x0400...0x052F, 0x1C80...0x1C8F, 0x2DE0...0x2DFF, 0xA640...0xA69F: return .cyrillic
    case 0x0530...0x058F, 0xFB13...0xFB17: return .armenian
    case 0x0590...0x05FF, 0xFB1D...0xFB4F: return .hebrew
    case 0x0600...0x063F, 0x0641...0x064A, 0x0656...0x06FF, 0x0750...0x077F,
      0x0870...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF, 0x1EE00...0x1EEFF:
      return .arabic
    case 0x0700...0x074F: return .syriac
    case 0x0780...0x07BF: return .thaana
    case 0x07C0...0x07FF: return .nko
    case 0x0840...0x085F: return .mandaic
    case 0x10A0...0x10FF, 0x1C90...0x1CBF, 0x2D00...0x2D2F: return .georgian
    case 0x1200...0x139F, 0x2D80...0x2DDF, 0xAB00...0xAB2F: return .ethiopic
    default: return nil
    }
  }

  private static func southAndEastAsianScript(_ v: UInt32) -> UnicodeScript? {
    switch v {
    case 0x0900...0x097F, 0xA8E0...0xA8FF, 0x11B00...0x11B5F: return .devanagari
    case 0x0980...0x09FF: return .bengali
    case 0x0A00...0x0A7F: return .gurmukhi
    case 0x0A80...0x0AFF: return .gujarati
    case 0x0B00...0x0B7F: return .oriya
    case 0x0B80...0x0BFF: return .tamil
    case 0x0C00...0x0C7F: return .telugu
    case 0x0C80...0x0CFF: return .kannada
    case 0x0D00...0x0D7F: return .malayalam
    case 0x0D80...0x0DFF: return .sinhala
    case 0x0E00...0x0E7F: return .thai
    case 0x0E80...0x0EFF: return .lao
    case 0x0F00...0x0FFF: return .tibetan
    case 0x1000...0x109F, 0xAA60...0xAA7F: return .myanmar
    case 0x1780...0x17FF, 0x19E0...0x19FF: return .khmer
    case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F,
      0xAC00...0xD7AF, 0xD7B0...0xD7FF, 0xFFA0...0xFFDC:
      return .hangul
    case 0x3040...0x309F, 0x1B001...0x1B11F: return .hiragana
    case 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF65...0xFF9F: return .katakana
    case 0x3100...0x312F, 0x31A0...0x31BF: return .bopomofo
    case 0x2E80...0x2FDF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
      0xF900...0xFAFF, 0x20000...0x2FA1F, 0x30000...0x323AF:
      return .han
    default: return nil
    }
  }

  private static func isInheritedScalar(_ v: UInt32) -> Bool {
    switch v {
    case 0x0300...0x036F, 0x0485...0x0486, 0x064B...0x0655, 0x1AB0...0x1AFF,
      0x1DC0...0x1DFF, 0x200C...0x200D, 0x20D0...0x20FF, 0xFE00...0xFE0F,
      0xFE20...0xFE2F, 0xE0100...0xE01EF:
      return true
    default:
      return false
    }
  }
}

/// Contiguous UTF-8 byte range sharing a single resolved `UnicodeScript`.
package struct ScriptRun: Sendable, Equatable, Hashable {
  package var byteRange: Range<Int>
  package var script: UnicodeScript

  package init(byteRange: Range<Int>, script: UnicodeScript) {
    self.byteRange = byteRange
    self.script = script
  }
}

/// Pure-Swift Unicode scalar script classifier and emoji modifier detector for fallback fonts.
package enum UnicodeScriptClassifier {
  /// Classifies `scalar` into its primary `UnicodeScript` bucket for fallback font selection.
  package static func classify(_ scalar: Unicode.Scalar) -> UnicodeScript {
    let v = scalar.value
    if isEmojiScalar(v) { return .emoji }
    let script = UnicodeScript.of(scalar)
    if !script.isNeutral { return script }
    if (0x3000...0x303F).contains(v) || (0x31C0...0x31EF).contains(v) { return .han }
    if isSymbolScalar(v) { return .symbols }
    return .common
  }

  /// Returns `true` for emoji joiners, presentation selectors, and Fitzpatrick skin-tone modifiers
  /// (`U+200D` ZWJ, `U+FE0F` VS16, `U+FE0E` VS15, and `U+1F3FB...U+1F3FF`).
  package static func isEmojiModifierOrJoiner(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x200D, 0xFE0E, 0xFE0F, 0x1F3FB...0x1F3FF:
      return true
    default:
      return false
    }
  }

  /// Returns `true` for non-rendering control, format, or variation selector scalars that should
  /// not trigger system fallback font lookups on `.notdef`.
  internal static func isIgnorableFallbackScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x0000...0x0020, 0x007F...0x00A0, 0x00AD,
      0x200B...0x200F, 0x2028...0x202E, 0x2060...0x206F,
      0xFE00...0xFE0F, 0xFEFF, 0xE0100...0xE01EF:
      return true
    default:
      return false
    }
  }

  private static func isEmojiScalar(_ v: UInt32) -> Bool {
    switch v {
    case 0x203C, 0x2049, 0x20E3, 0x231A...0x231B, 0x23E9...0x23F3, 0x23F8...0x23FA,
      0x25AA...0x25AB, 0x25B6, 0x25C0, 0x25FB...0x25FE, 0x2600...0x27BF,
      0x2934...0x2935, 0x2B05...0x2B07, 0x2B1B...0x2B1C, 0x2B50, 0x2B55,
      0x3030, 0x303D, 0x3297, 0x3299, 0x1F004, 0x1F0CF, 0x1F170...0x1F251,
      0x1F1E6...0x1F1FF, 0x1F300...0x1FAFF:
      return true
    default:
      return false
    }
  }

  private static func isSymbolScalar(_ v: UInt32) -> Bool {
    switch v {
    case 0x20A0...0x20CF, 0x2100...0x21FF, 0x2200...0x23FF, 0x2500...0x25FF,
      0x27C0...0x27FF, 0x2900...0x2AFF, 0x2B00...0x2BFF, 0x1D400...0x1D7FF:
      return true
    default:
      return false
    }
  }
}
