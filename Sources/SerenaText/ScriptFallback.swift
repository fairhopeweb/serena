/// Normalized CJK regional preference extracted from a BCP-47 locale tag.
package enum CJKLocalePreference: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case simplifiedChinese = 0
  case traditionalChinese = 1
  case japanese = 2
  case korean = 3

  package static func resolve(from locale: String?) -> CJKLocalePreference {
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
package enum SystemFontFastPaths {
  /// Ordered candidate filenames for a generic design alias or well-known OS font family.
  package static func familyCandidates(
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
  package static func scriptFallbackCandidates(
    for script: UnicodeScript,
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
  package static func preferredCJKTokens(for locale: String?) -> [String] {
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
    for script: UnicodeScript,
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
    case .hiragana, .katakana:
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
    default:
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
    for script: UnicodeScript,
    cjk: CJKLocalePreference
  ) -> [String] {
    switch script {
    case .emoji:
      return ["NotoColorEmoji.ttf", "DejaVuSans.ttf"]
    case .han, .hiragana, .katakana, .hangul:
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
    default:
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
    for script: UnicodeScript,
    cjk: CJKLocalePreference
  ) -> [String] {
    switch script {
    case .emoji:
      return ["seguiemj.ttf", "seguisym.ttf"]
    case .han, .hiragana, .katakana:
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
