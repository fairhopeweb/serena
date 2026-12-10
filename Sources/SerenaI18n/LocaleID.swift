private import SerenaCore

/// Canonical BCP-47 locale identifier with pure-Swift parsing, RTL script/language detection,
/// POSIX environment resolution, and RFC 4647 fallback negotiation.
public struct LocaleID: Sendable, Equatable, Hashable, CustomStringConvertible {
  /// Canonical lowercased ISO 639 primary language subtag (e.g. `"en"`, `"zh"`, `"ar"`).
  public let language: String

  /// Optional canonical Title-cased ISO 15924 4-letter script subtag (e.g. `"Hans"`, `"Latn"`).
  public let script: String?

  /// Optional canonical uppercased ISO 3166-1 alpha-2 or 3-digit UN M.49 region subtag
  /// (e.g. `"US"`, `"GB"`, `"419"`).
  public let region: String?

  /// Optional canonical lowercased BCP-47 variant subtags (e.g. `["valencia"]`, `["1996"]`).
  public let variants: [String]

  /// Canonical BCP-47 hyphen-delimited string representation (e.g. `"zh-Hans-CN"`).
  public let identifier: String

  public var description: String { identifier }

  // MARK: - Common Locales

  public static let root = LocaleID(language: "und")
  public static let en = LocaleID(language: "en")
  public static let enUS = LocaleID(language: "en", region: "US")
  public static let enGB = LocaleID(language: "en", region: "GB")
  public static let de = LocaleID(language: "de")
  public static let deDE = LocaleID(language: "de", region: "DE")
  public static let fr = LocaleID(language: "fr")
  public static let frFR = LocaleID(language: "fr", region: "FR")
  public static let es = LocaleID(language: "es")
  public static let it = LocaleID(language: "it")
  public static let pt = LocaleID(language: "pt")
  public static let ptBR = LocaleID(language: "pt", region: "BR")
  public static let nl = LocaleID(language: "nl")
  public static let ru = LocaleID(language: "ru")
  public static let pl = LocaleID(language: "pl")
  public static let cs = LocaleID(language: "cs")
  public static let uk = LocaleID(language: "uk")
  public static let ar = LocaleID(language: "ar")
  public static let he = LocaleID(language: "he")
  public static let ja = LocaleID(language: "ja")
  public static let ko = LocaleID(language: "ko")
  public static let zhHans = LocaleID(language: "zh", script: "Hans")
  public static let zhHant = LocaleID(language: "zh", script: "Hant")
  public static let cy = LocaleID(language: "cy")

  // MARK: - Initializers

  /// Creates a canonical `LocaleID` from explicit subtags.
  public init(
    language: String,
    script: String? = nil,
    region: String? = nil,
    variants: [String] = []
  ) {
    let rawLang = language.trimmingASCIIWhitespace().lowercasedASCII()
    let normLang = Self.canonicalLanguage(rawLang.isEmpty ? "und" : rawLang)
    let normScript = script.flatMap { Self.canonicalScript($0.trimmingASCIIWhitespace()) }
    let normRegion = region.flatMap { Self.canonicalRegion($0.trimmingASCIIWhitespace()) }
    var normVariants: [String] = []
    for variant in variants {
      let lower = variant.trimmingASCIIWhitespace().lowercasedASCII()
      if Self.isValidVariant(lower) && !normVariants.contains(lower) {
        normVariants.append(lower)
      }
    }
    self.language = normLang
    self.script = normScript
    self.region = normRegion
    self.variants = normVariants
    self.identifier = Self.buildIdentifier(
      language: normLang,
      script: normScript,
      region: normRegion,
      variants: normVariants
    )
  }

  /// Parses a BCP-47 locale tag (accepting `-` or `_` separators) into canonical subtags.
  ///
  /// Returns `nil` for empty or syntactically malformed tags.
  public init?(parsing raw: String) {
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return nil }
    let parts = Self.splitSubtags(trimmed)
    guard !parts.isEmpty else { return nil }
    for part in parts {
      if part.isEmpty { return nil }
    }

    let rawLang = parts[0].lowercasedASCII()
    guard Self.isValidLanguage(rawLang) else { return nil }
    let lang = Self.canonicalLanguage(rawLang)

    var idx = 1
    var script: String?
    var region: String?
    var variants: [String] = []

    if idx < parts.count, let parsedScript = Self.canonicalScript(parts[idx]) {
      script = parsedScript
      idx += 1
    }
    if idx < parts.count, let parsedRegion = Self.canonicalRegion(parts[idx]) {
      region = parsedRegion
      idx += 1
    }
    while idx < parts.count {
      let token = parts[idx].lowercasedASCII()
      // Stop parsing before BCP-47 singleton extensions (`-u-...`, `-t-...`, `-x-...`).
      if token.utf8.count == 1 && Self.isASCIIAlphanumeric(token) {
        guard idx + 1 < parts.count else { return nil }
        break
      }
      guard Self.isValidVariant(token) else { return nil }
      if !variants.contains(token) {
        variants.append(token)
      }
      idx += 1
    }

    self.language = lang
    self.script = script
    self.region = region
    self.variants = variants
    self.identifier = Self.buildIdentifier(
      language: lang,
      script: script,
      region: region,
      variants: variants
    )
  }
}

extension LocaleID {
  /// Parses a POSIX locale string such as `"en_US.UTF-8"`, `"sr_RS@latin"`, `"fr_CA"`, or `"C"`.
  public static func parsePOSIX(_ raw: String) -> LocaleID? {
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return nil }
    let upper = Self.uppercasedASCII(trimmed)
    if upper == "C" || upper == "POSIX" || upper.hasPrefix("C.") || upper.hasPrefix("POSIX.") {
      return .enUS
    }

    var base = trimmed
    var modifierScript: String?
    if let atIdx = base.firstIndex(of: "@") {
      let mod = String(base[base.index(after: atIdx)...]).lowercasedASCII()
      base = String(base[..<atIdx])
      switch mod {
      case "latin": modifierScript = "Latn"
      case "cyrillic": modifierScript = "Cyrl"
      case "devanagari": modifierScript = "Deva"
      case "arabic": modifierScript = "Arab"
      default: break
      }
    }
    if let dotIdx = base.firstIndex(of: ".") {
      base = String(base[..<dotIdx])
    }
    guard let parsed = LocaleID(parsing: base) else { return nil }
    if let modifierScript, parsed.script == nil {
      return LocaleID(
        language: parsed.language,
        script: modifierScript,
        region: parsed.region,
        variants: parsed.variants
      )
    }
    return parsed
  }

  // MARK: - Directionality

  /// Whether this locale uses a right-to-left writing system (Arabic, Hebrew, Persian, Urdu, etc.).
  ///
  /// Explicit script subtags take precedence over language defaults (e.g. `"ar-Latn"` is LTR).
  public var isRightToLeft: Bool {
    if let script {
      return Self.rtlScripts.contains(script)
    }
    return Self.rtlLanguages.contains(language)
  }

  // MARK: - System Locale Detection

  /// Resolves the active OS/process locale from `SerenaConfiguration.current` following POSIX
  /// precedence (`LC_ALL`, `LC_MESSAGES`, `LANG`, then `LANGUAGE`), defaulting to `en-US`.
  public static func systemLocale() -> LocaleID {
    for envKey in ["LC_ALL", "LC_MESSAGES", "LANG"] {
      if let raw = SerenaConfiguration.environmentVariable(envKey) {
        let trimmed = raw.trimmingASCIIWhitespace()
        if !trimmed.isEmpty, let parsed = Self.parsePOSIX(trimmed) {
          return parsed
        }
      }
    }
    if let languageList = SerenaConfiguration.environmentVariable("LANGUAGE") {
      for entry in languageList.split(separator: ":") {
        if let parsed = Self.parsePOSIX(String(entry)) {
          return parsed
        }
      }
    }
    return .enUS
  }

  /// Active system locale resolved via `systemLocale()`.
  public static var current: LocaleID { systemLocale() }

  // MARK: - RFC 4647 Fallback & Negotiation

  /// Ordered RFC 4647 lookup fallback chain from most specific to primary language.
  public var fallbackChain: [LocaleID] {
    var chain: [LocaleID] = [self]
    var currentVariants = variants
    while !currentVariants.isEmpty {
      currentVariants.removeLast()
      let candidate = LocaleID(
        language: language,
        script: script,
        region: region,
        variants: currentVariants
      )
      if !chain.contains(candidate) { chain.append(candidate) }
    }
    if region != nil {
      let withoutRegion = LocaleID(language: language, script: script)
      if !chain.contains(withoutRegion) { chain.append(withoutRegion) }
    }
    if script != nil {
      let langOnly = LocaleID(language: language)
      if !chain.contains(langOnly) { chain.append(langOnly) }
    }
    return chain
  }

  /// Negotiates the best matching locale from `available` for `preferred` locales using RFC 4647
  /// lookup fallback chaining followed by script-compatible language matching.
  public static func negotiate(
    preferred: [LocaleID],
    available: [LocaleID],
    defaultLocale: LocaleID = .enUS
  ) -> LocaleID {
    guard !available.isEmpty else { return defaultLocale }
    let availableSet = Set(available)

    // Pass 1: Strict RFC 4647 lookup chain across preferred locales (plus likely script match).
    for pref in preferred {
      for candidate in pref.fallbackChain {
        if availableSet.contains(candidate) {
          return candidate
        }
      }
      if pref.script == nil,
        let inferred = Self.likelyScript(language: pref.language, region: pref.region)
      {
        let withScript = LocaleID(language: pref.language, script: inferred, region: pref.region)
        for candidate in withScript.fallbackChain where availableSet.contains(candidate) {
          return candidate
        }
      }
    }

    // Pass 2: Relaxed same-language + compatible-script fallback across preferred locales.
    for pref in preferred {
      let prefScript = pref.effectiveScript
      if let match = available.first(where: { candidate in
        candidate.language == pref.language
          && (prefScript == nil || candidate.effectiveScript == nil
            || prefScript == candidate.effectiveScript)
      }) {
        return match
      }
    }

    // Pass 3: Match default locale fallback chain, otherwise return defaultLocale.
    for candidate in defaultLocale.fallbackChain where availableSet.contains(candidate) {
      return candidate
    }
    return defaultLocale
  }

  internal var effectiveScript: String? {
    script ?? Self.likelyScript(language: language, region: region)
  }

  // MARK: - Validation & Normalization Helpers

  private static let rtlScripts: Set<String> = [
    "Adlm", "Arab", "Hebr", "Mand", "Mend", "Nkoo", "Rohg", "Samr", "Syrc", "Thaa", "Yezi",
  ]

  private static let rtlLanguages: Set<String> = [
    "ar", "arc", "arz", "azb", "bcc", "bqi", "ckb", "dv", "fa", "glk", "he", "khw", "ks", "ku",
    "lrc", "mzn", "nqo", "pnb", "ps", "sd", "ug", "ur", "yi",
  ]

  private static func canonicalLanguage(_ raw: String) -> String {
    switch raw {
    case "iw": return "he"
    case "in": return "id"
    case "ji": return "yi"
    case "mo": return "ro"
    case "tl": return "fil"
    default: return raw
    }
  }

  private static func likelyScript(language: String, region: String?) -> String? {
    if language == "zh" {
      switch region {
      case "TW", "HK", "MO": return "Hant"
      case "CN", "SG", "MY": return "Hans"
      default: return "Hans"
      }
    }
    if language == "sr" {
      return region == "ME" ? "Latn" : "Cyrl"
    }
    return nil
  }

  private static func splitSubtags(_ raw: String) -> [String] {
    var parts: [String] = []
    var current = ""
    for ch in raw {
      if ch == "-" || ch == "_" {
        parts.append(current)
        current = ""
      } else {
        current.append(ch)
      }
    }
    parts.append(current)
    return parts
  }

  private static func isValidLanguage(_ s: String) -> Bool {
    let count = s.utf8.count
    guard count >= 2 && count <= 3 else { return false }
    return s.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) }
  }

  private static func canonicalScript(_ raw: String) -> String? {
    let bytes = Array(raw.utf8)
    guard bytes.count == 4 else { return nil }
    var out: [UInt8] = []
    out.reserveCapacity(4)
    for (idx, b) in bytes.enumerated() {
      let isUpper = b >= 0x41 && b <= 0x5A
      let isLower = b >= 0x61 && b <= 0x7A
      guard isUpper || isLower else { return nil }
      if idx == 0 {
        out.append(isLower ? b - 32 : b)
      } else {
        out.append(isUpper ? b + 32 : b)
      }
    }
    return String(decoding: out, as: UTF8.self)
  }

  private static func canonicalRegion(_ raw: String) -> String? {
    let bytes = Array(raw.utf8)
    if bytes.count == 2 {
      var out: [UInt8] = []
      out.reserveCapacity(2)
      for b in bytes {
        let isUpper = b >= 0x41 && b <= 0x5A
        let isLower = b >= 0x61 && b <= 0x7A
        guard isUpper || isLower else { return nil }
        out.append(isLower ? b - 32 : b)
      }
      return String(decoding: out, as: UTF8.self)
    }
    if bytes.count == 3, bytes.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
      return raw
    }
    return nil
  }

  private static func isValidVariant(_ s: String) -> Bool {
    let bytes = Array(s.utf8)
    if bytes.count >= 5 && bytes.count <= 8 {
      return isASCIIAlphanumeric(s)
    }
    if bytes.count == 4 {
      return bytes[0] >= 0x30 && bytes[0] <= 0x39 && isASCIIAlphanumeric(s)
    }
    return false
  }

  private static func isASCIIAlphanumeric(_ s: String) -> Bool {
    s.utf8.allSatisfy { b in
      (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }
  }

  private static func uppercasedASCII(_ s: String) -> String {
    var out: [UInt8] = []
    out.reserveCapacity(s.utf8.count)
    for b in s.utf8 {
      out.append((b >= 0x61 && b <= 0x7A) ? b - 32 : b)
    }
    return String(decoding: out, as: UTF8.self)
  }

  private static func buildIdentifier(
    language: String,
    script: String?,
    region: String?,
    variants: [String]
  ) -> String {
    var result = language
    if let script {
      result.append("-")
      result.append(script)
    }
    if let region {
      result.append("-")
      result.append(region)
    }
    for variant in variants {
      result.append("-")
      result.append(variant)
    }
    return result
  }
}
