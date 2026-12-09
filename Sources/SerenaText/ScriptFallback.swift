/// Coarse Unicode script classification driving automatic fallback font selection.
@frozen
public enum FontScript: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case latin = 0
  case cyrillic = 1
  case greek = 2
  case han = 3
  case hiraganaKatakana = 4
  case hangul = 5
  case arabic = 6
  case hebrew = 7
  case devanagari = 8
  case thai = 9
  case emoji = 10
  case symbols = 11
  case other = 12
}

/// Pure-Swift Unicode scalar script classifier and emoji modifier detector.
public enum UnicodeScriptClassifier {
  /// Classifies `scalar` into its primary `FontScript` bucket for fallback font selection.
  public static func classify(_ scalar: Unicode.Scalar) -> FontScript {
    let v = scalar.value
    if isEmojiScalar(v) { return .emoji }
    if let script = classifyAlphabetic(v) { return script }
    if let script = classifyCJK(v) { return script }
    if isSymbolScalar(v) { return .symbols }
    return .other
  }

  /// Returns `true` for emoji joiners, presentation selectors, and Fitzpatrick skin-tone modifiers
  /// (`U+200D` ZWJ, `U+FE0F` VS16, `U+FE0E` VS15, and `U+1F3FB...U+1F3FF`).
  public static func isEmojiModifierOrJoiner(_ scalar: Unicode.Scalar) -> Bool {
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

  private static func classifyAlphabetic(_ v: UInt32) -> FontScript? {
    switch v {
    case 0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x02AF, 0x1D00...0x1DBF,
      0x1E00...0x1EFF, 0x2C60...0x2C7F, 0xA720...0xA7FF, 0xAB30...0xAB6F,
      0xFB00...0xFB06:
      return .latin
    case 0x0370...0x03FF, 0x1F00...0x1FFF:
      return .greek
    case 0x0400...0x052F, 0x1C80...0x1C8F, 0x2DE0...0x2DFF, 0xA640...0xA69F:
      return .cyrillic
    case 0x0590...0x05FF, 0xFB1D...0xFB4F:
      return .hebrew
    case 0x0600...0x06FF, 0x0750...0x077F, 0x0870...0x08FF,
      0xFB50...0xFDFF, 0xFE70...0xFEFF, 0x1EE00...0x1EEFF:
      return .arabic
    case 0x0900...0x097F, 0xA8E0...0xA8FF, 0x11B00...0x11B5F:
      return .devanagari
    case 0x0E00...0x0E7F:
      return .thai
    default:
      return nil
    }
  }

  private static func classifyCJK(_ v: UInt32) -> FontScript? {
    switch v {
    case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF65...0xFF9F, 0x1B000...0x1B16F:
      return .hiraganaKatakana
    case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F,
      0xAC00...0xD7AF, 0xD7B0...0xD7FF, 0xFFA0...0xFFDC:
      return .hangul
    case 0x2E80...0x2FDF, 0x3000...0x303F, 0x31C0...0x31EF, 0x3400...0x4DBF,
      0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F, 0x30000...0x323AF:
      return .han
    default:
      return nil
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

/// Normalized CJK regional preference extracted from a BCP-47 locale tag.
public enum CJKLocalePreference: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case simplifiedChinese = 0
  case traditionalChinese = 1
  case japanese = 2
  case korean = 3

  public static func resolve(from locale: String?) -> CJKLocalePreference {
    guard let locale, !locale.isEmpty else { return .simplifiedChinese }
    let lower = String(locale.lowercased().map { $0 == "_" ? "-" : $0 })
    if lower.hasPrefix("ja") { return .japanese }
    if lower.hasPrefix("ko") { return .korean }
    if lower.contains("hant") || lower.hasPrefix("zh-tw")
      || lower.hasPrefix("zh-hk") || lower.hasPrefix("zh-mo")
    {
      return .traditionalChinese
    }
    return .simplifiedChinese
  }
}

/// Direct OS fast-path candidate filenames checked before full directory indexing so standard
/// system fonts, emoji, and CJK scripts resolve in `< 1 ms`.
public enum SystemFontFastPaths {
  /// Ordered candidate filenames for a generic design alias or well-known OS font family.
  public static func familyCandidates(
    forNormalizedFamily family: String,
    weight: FontWeight = .regular,
    style: FontStyle = .normal
  ) -> [String] {
    #if canImport(Darwin)
      return macOSFamilyCandidates(for: family, weight: weight, style: style)
    #elseif os(Windows)
      return windowsFamilyCandidates(for: family)
    #else
      return linuxFamilyCandidates(for: family)
    #endif
  }

  /// Ordered candidate filenames for per-script missing-glyph fallback on the current OS.
  public static func scriptFallbackCandidates(
    for script: FontScript,
    locale: String? = nil
  ) -> [String] {
    let cjkPref = CJKLocalePreference.resolve(from: locale)
    #if canImport(Darwin)
      return macOSScriptCandidates(for: script, cjk: cjkPref)
    #elseif os(Windows)
      return windowsScriptCandidates(for: script, cjk: cjkPref)
    #else
      return linuxScriptCandidates(for: script, cjk: cjkPref)
    #endif
  }

  /// Ordered CJK region tags (`"jp"`, `"kr"`, `"tc"`, `"sc"`) for ranking `.ttc` faces or
  /// directory-indexed CJK families according to `locale`.
  public static func preferredCJKTokens(for locale: String?) -> [String] {
    switch CJKLocalePreference.resolve(from: locale) {
    case .japanese:
      return ["jp", "hiragino", "gothic", "mincho", "ja", "sc", "tc", "kr"]
    case .korean:
      return ["kr", "korean", "gothicneo", "malgun", "applegothic", "ko", "sc", "jp"]
    case .traditionalChinese:
      return ["tc", "hant", "hk", "tw", "msjh", "heiti", "sc", "jp"]
    case .simplifiedChinese:
      return ["sc", "hans", "gb", "cn", "msyh", "heiti", "tc", "jp"]
    }
  }

  private static func macOSFamilyCandidates(
    for family: String,
    weight: FontWeight,
    style: FontStyle
  ) -> [String] {
    let wantItalic = style != .normal
    let wantBold = weight >= .semiBold
    switch family {
    case "system", "system-ui", "sans-serif", "ui-sans-serif", "sf pro", "sfns", ".sf ns":
      return wantItalic
        ? ["SFNSItalic.ttf", "SFNS.ttf", "HelveticaNeue.ttc", "Helvetica.ttc", "Arial.ttf"]
        : ["SFNS.ttf", "HelveticaNeue.ttc", "Helvetica.ttc", "Arial.ttf"]
    case "serif", "ui-serif", "new york", "newyork":
      return wantItalic
        ? [
          "NewYorkItalic.ttf", "NewYork.ttf", "Georgia Italic.ttf",
          "Georgia.ttf", "Times.ttc", "Times New Roman.ttf",
        ]
        : ["NewYork.ttf", "Georgia.ttf", "Times.ttc", "Times New Roman.ttf"]
    case "ui-rounded", "rounded", "sf pro rounded", "sfnsrounded":
      return ["SFNSRounded.ttf", "SFCompactRounded.ttf", "Arial Rounded Bold.ttf", "SFNS.ttf"]
    case "monospace", "ui-monospace", "sf mono", "sfnsmono":
      return wantItalic
        ? ["SFNSMonoItalic.ttf", "SFNSMono.ttf", "Menlo.ttc", "Courier.ttc", "Courier New.ttf"]
        : ["SFNSMono.ttf", "Menlo.ttc", "Courier.ttc", "Courier New.ttf"]
    case "emoji", "apple color emoji":
      return ["Apple Color Emoji.ttc"]
    case "menlo":
      return ["Menlo.ttc"]
    case "georgia":
      if wantBold && wantItalic {
        return ["Georgia Bold Italic.ttf", "Georgia Bold.ttf", "Georgia.ttf"]
      }
      if wantBold { return ["Georgia Bold.ttf", "Georgia.ttf"] }
      if wantItalic { return ["Georgia Italic.ttf", "Georgia.ttf"] }
      return ["Georgia.ttf"]
    case "helvetica neue", "helveticaneue":
      return ["HelveticaNeue.ttc"]
    case "helvetica":
      return ["Helvetica.ttc"]
    case "times", "times new roman":
      return ["Times.ttc", "Times New Roman.ttf"]
    case "courier":
      return ["Courier.ttc"]
    case "courier new":
      return ["Courier New.ttf", "Courier.ttc"]
    case "arial":
      return wantBold ? ["Arial Bold.ttf", "Arial.ttf"] : ["Arial.ttf"]
    case "apple symbols":
      return ["Apple Symbols.ttf"]
    default:
      return []
    }
  }

  private static func macOSScriptCandidates(
    for script: FontScript,
    cjk: CJKLocalePreference
  ) -> [String] {
    switch script {
    case .emoji:
      return ["Apple Color Emoji.ttc", "Apple Symbols.ttf"]
    case .han:
      switch cjk {
      case .japanese:
        return [
          "ヒラギノ角ゴシック W3.ttc", "Hiragino Sans GB.ttc",
          "STHeiti Medium.ttc", "STHeiti Light.ttc", "AppleSDGothicNeo.ttc",
        ]
      case .korean:
        return [
          "AppleSDGothicNeo.ttc", "Hiragino Sans GB.ttc",
          "ヒラギノ角ゴシック W3.ttc", "STHeiti Medium.ttc",
        ]
      case .traditionalChinese:
        return [
          "STHeiti Medium.ttc", "Hiragino Sans GB.ttc",
          "ヒラギノ角ゴシック W3.ttc", "STHeiti Light.ttc",
        ]
      case .simplifiedChinese:
        return [
          "Hiragino Sans GB.ttc", "STHeiti Medium.ttc",
          "ヒラギノ角ゴシック W3.ttc", "STHeiti Light.ttc", "AppleSDGothicNeo.ttc",
        ]
      }
    case .hiraganaKatakana:
      return ["ヒラギノ角ゴシック W3.ttc", "AquaKana.ttc", "Hiragino Sans GB.ttc"]
    case .hangul:
      return ["AppleSDGothicNeo.ttc", "AppleGothic.ttf"]
    case .arabic:
      return ["GeezaPro.ttc", "SFArabic.ttf", "ArialHB.ttc"]
    case .hebrew:
      return ["ArialHB.ttc", "SFHebrew.ttf"]
    case .devanagari:
      return ["Kohinoor.ttc", "DevanagariMT.ttc", "Devanagari Sangam MN.ttc"]
    case .thai:
      return ["Thonburi.ttc", "Ayuthaya.ttf"]
    case .symbols:
      return ["Apple Symbols.ttf", "SFNS.ttf", "LucidaGrande.ttc", "HelveticaNeue.ttc"]
    case .latin, .cyrillic, .greek, .other:
      return ["SFNS.ttf", "HelveticaNeue.ttc", "Helvetica.ttc", "Arial.ttf", "LucidaGrande.ttc"]
    }
  }

  private static func linuxFamilyCandidates(for family: String) -> [String] {
    switch family {
    case "system", "system-ui", "sans-serif", "ui-sans-serif", "ui-rounded", "rounded":
      return ["DejaVuSans.ttf", "LiberationSans-Regular.ttf", "NotoSans-Regular.ttf"]
    case "serif", "ui-serif":
      return ["DejaVuSerif.ttf", "LiberationSerif-Regular.ttf", "NotoSerif-Regular.ttf"]
    case "monospace", "ui-monospace":
      return ["DejaVuSansMono.ttf", "LiberationMono-Regular.ttf", "NotoSansMono-Regular.ttf"]
    case "emoji", "noto color emoji":
      return ["NotoColorEmoji.ttf"]
    default:
      return []
    }
  }

  private static func linuxScriptCandidates(
    for script: FontScript,
    cjk: CJKLocalePreference
  ) -> [String] {
    switch script {
    case .emoji:
      return ["NotoColorEmoji.ttf", "DejaVuSans.ttf"]
    case .han, .hiraganaKatakana, .hangul:
      let regional: String
      switch cjk {
      case .japanese: regional = "NotoSansJP-Regular.otf"
      case .korean: regional = "NotoSansKR-Regular.otf"
      case .traditionalChinese: regional = "NotoSansTC-Regular.otf"
      case .simplifiedChinese: regional = "NotoSansSC-Regular.otf"
      }
      return ["NotoSansCJK-Regular.ttc", regional, "DejaVuSans.ttf"]
    case .arabic:
      return ["NotoNaskhArabic-Regular.ttf", "NotoSansArabic-Regular.ttf", "DejaVuSans.ttf"]
    case .hebrew:
      return ["NotoSansHebrew-Regular.ttf", "DejaVuSans.ttf"]
    case .devanagari:
      return ["NotoSansDevanagari-Regular.ttf", "DejaVuSans.ttf"]
    case .thai:
      return ["NotoSansThai-Regular.ttf", "DejaVuSans.ttf"]
    case .symbols, .latin, .cyrillic, .greek, .other:
      return ["DejaVuSans.ttf", "LiberationSans-Regular.ttf", "NotoSans-Regular.ttf"]
    }
  }

  private static func windowsFamilyCandidates(for family: String) -> [String] {
    switch family {
    case "system", "system-ui", "sans-serif", "ui-sans-serif", "ui-rounded", "rounded":
      return ["segoeui.ttf", "arial.ttf"]
    case "serif", "ui-serif", "georgia":
      return ["georgia.ttf", "times.ttf"]
    case "monospace", "ui-monospace":
      return ["consola.ttf", "cour.ttf"]
    case "emoji", "segoe ui emoji":
      return ["seguiemj.ttf"]
    default:
      return []
    }
  }

  private static func windowsScriptCandidates(
    for script: FontScript,
    cjk: CJKLocalePreference
  ) -> [String] {
    switch script {
    case .emoji:
      return ["seguiemj.ttf", "seguisym.ttf"]
    case .han, .hiraganaKatakana:
      switch cjk {
      case .japanese: return ["YuGothR.ttc", "meiryo.ttc", "msyh.ttc"]
      case .korean: return ["malgun.ttf", "msyh.ttc"]
      case .traditionalChinese: return ["msjh.ttc", "msyh.ttc"]
      case .simplifiedChinese: return ["msyh.ttc", "simsun.ttc"]
      }
    case .hangul:
      return ["malgun.ttf", "msyh.ttc"]
    case .symbols:
      return ["seguisym.ttf", "segoeui.ttf"]
    default:
      return ["segoeui.ttf", "arial.ttf", "seguisym.ttf"]
    }
  }
}
