/// Pure-Swift locale-aware decimal, integer, currency, and percent number formatter with zero ICU
/// or `Foundation.NumberFormatter` dependencies.
public struct DecimalFormatter: Sendable, Equatable {
  /// High-level numeric formatting style.
  @frozen
  public enum Style: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
    case decimal = 0
    case integer = 1
    case currency = 2
    case percent = 3
  }

  /// Locale-specific numeric punctuation and digit-grouping parameters.
  package struct Symbols: Sendable, Equatable {
    package let decimalSeparator: String
    package let groupingSeparator: String
    package let minusSign: String
    package let percentSign: String
    package let percentSpace: String
    package let primaryGroupSize: Int
    package let secondaryGroupSize: Int
    package let currencySuffix: Bool

    package init(
      decimalSeparator: String,
      groupingSeparator: String,
      minusSign: String = "-",
      percentSign: String = "%",
      percentSpace: String = "",
      primaryGroupSize: Int = 3,
      secondaryGroupSize: Int = 3,
      currencySuffix: Bool = false
    ) {
      self.decimalSeparator = decimalSeparator
      self.groupingSeparator = groupingSeparator
      self.minusSign = minusSign
      self.percentSign = percentSign
      self.percentSpace = percentSpace
      self.primaryGroupSize = primaryGroupSize
      self.secondaryGroupSize = secondaryGroupSize
      self.currencySuffix = currencySuffix
    }
  }

  package let locale: LocaleID
  package let style: Style
  package let currencyCode: String
  package let minimumFractionDigits: Int
  package let maximumFractionDigits: Int
  package let usesGroupingSeparator: Bool

  public init(
    locale: LocaleID = .enUS,
    style: Style = .decimal,
    currencyCode: String = "USD",
    minimumFractionDigits: Int? = nil,
    maximumFractionDigits: Int? = nil,
    usesGroupingSeparator: Bool = true
  ) {
    self.locale = locale
    self.style = style
    let upperCode = Self.uppercasedASCII(currencyCode)
    self.currencyCode = upperCode.isEmpty ? "USD" : upperCode
    let defaultMin: Int
    let defaultMax: Int
    switch style {
    case .decimal:
      defaultMin = 0
      defaultMax = 3
    case .integer:
      defaultMin = 0
      defaultMax = 0
    case .currency:
      let frac = Self.zeroDecimalCurrencies.contains(self.currencyCode) ? 0 : 2
      defaultMin = frac
      defaultMax = frac
    case .percent:
      defaultMin = 0
      defaultMax = 0
    }
    let resolvedMin = min(max(minimumFractionDigits ?? defaultMin, 0), 9)
    let resolvedMax = min(
      max(maximumFractionDigits ?? max(defaultMax, resolvedMin), resolvedMin), 9
    )
    self.minimumFractionDigits = resolvedMin
    self.maximumFractionDigits = resolvedMax
    self.usesGroupingSeparator = usesGroupingSeparator
  }

  /// Resolves locale-specific punctuation and grouping rules.
  package static func symbols(for locale: LocaleID) -> Symbols {
    if (locale.language == "en" && locale.region == "IN") || locale.language == "hi" {
      return Symbols(
        decimalSeparator: ".",
        groupingSeparator: ",",
        primaryGroupSize: 3,
        secondaryGroupSize: 2,
        currencySuffix: false
      )
    }
    if locale.language == "de" && locale.region == "CH" {
      return Symbols(
        decimalSeparator: ".",
        groupingSeparator: "\u{2019}",
        percentSpace: "\u{00A0}",
        currencySuffix: false
      )
    }
    switch locale.language {
    case "de", "es", "it", "nl", "da", "tr", "vi", "id", "ro", "el", "hr", "sr":
      let suffix = locale.language != "nl" && !(locale.language == "es" && locale.region == "MX")
      return Symbols(
        decimalSeparator: ",",
        groupingSeparator: ".",
        percentSpace: locale.language == "de" ? "\u{00A0}" : "",
        currencySuffix: suffix
      )
    case "pt":
      return Symbols(
        decimalSeparator: ",",
        groupingSeparator: ".",
        currencySuffix: locale.region == "PT"
      )
    case "fr":
      return Symbols(
        decimalSeparator: ",",
        groupingSeparator: "\u{202F}",
        percentSpace: "\u{00A0}",
        currencySuffix: true
      )
    case "ru", "uk", "pl", "cs", "sk", "sv", "fi", "no", "nb", "nn", "lt", "lv", "bg":
      return Symbols(
        decimalSeparator: ",",
        groupingSeparator: "\u{00A0}",
        percentSpace: "\u{00A0}",
        currencySuffix: true
      )
    case "ar":
      return Symbols(
        decimalSeparator: ".",
        groupingSeparator: ",",
        percentSpace: "",
        currencySuffix: true
      )
    default:
      return Symbols(decimalSeparator: ".", groupingSeparator: ",", currencySuffix: false)
    }
  }

  /// Formats a signed integer using the configured locale and style.
  public func format(_ value: Int) -> String {
    if style == .integer {
      let symbols = Self.symbols(for: locale)
      let isNeg = value < 0
      let mag: UInt64 = value == Int.min ? UInt64(Int.max) + 1 : UInt64(isNeg ? -value : value)
      let grouped = Self.groupDigits(String(mag), symbols: symbols, enabled: usesGroupingSeparator)
      return isNeg ? symbols.minusSign + grouped : grouped
    }
    return format(Double(value))
  }

  /// Formats a floating-point value using the configured locale and style.
  public func format(_ value: Double) -> String {
    if value.isNaN { return "NaN" }
    let symbols = Self.symbols(for: locale)
    if value.isInfinite {
      return value < 0 ? symbols.minusSign + "\u{221E}" : "\u{221E}"
    }

    let scaledValue = style == .percent ? value * 100.0 : value
    if scaledValue.isInfinite {
      return scaledValue < 0 ? symbols.minusSign + "\u{221E}" : "\u{221E}"
    }
    let (isNeg, intPart, fracString) = Self.decomposeDecimal(
      scaledValue,
      minFraction: minimumFractionDigits,
      maxFraction: maximumFractionDigits
    )
    let groupedInt = Self.groupDigits(intPart, symbols: symbols, enabled: usesGroupingSeparator)
    var core = groupedInt
    if !fracString.isEmpty {
      core.append(symbols.decimalSeparator)
      core.append(fracString)
    }

    switch style {
    case .decimal, .integer:
      return isNeg ? symbols.minusSign + core : core
    case .percent:
      let body = core + symbols.percentSpace + symbols.percentSign
      return isNeg ? symbols.minusSign + body : body
    case .currency:
      let symbol = Self.currencySymbol(for: currencyCode)
      let prefix = isNeg ? symbols.minusSign : ""
      if symbols.currencySuffix {
        return "\(prefix)\(core)\u{00A0}\(symbol)"
      }
      let needsSpace = symbol == currencyCode
      return needsSpace ? "\(prefix)\(symbol)\u{00A0}\(core)" : "\(prefix)\(symbol)\(core)"
    }
  }

  // MARK: - Helpers

  private static let zeroDecimalCurrencies: Set<String> = [
    "CLP", "HUF", "ISK", "JPY", "KRW", "TWD", "VND",
  ]

  private static func currencySymbol(for code: String) -> String {
    switch code {
    case "USD": return "$"
    case "EUR": return "\u{20AC}"
    case "GBP": return "\u{00A3}"
    case "JPY", "CNY": return "\u{00A5}"
    case "KRW": return "\u{20A9}"
    case "INR": return "\u{20B9}"
    case "CAD": return "CA$"
    case "AUD": return "A$"
    case "RUB": return "\u{20BD}"
    case "PLN": return "z\u{0142}"
    case "SEK", "NOK", "DKK": return "kr"
    case "BRL": return "R$"
    case "TRY": return "\u{20BA}"
    case "ILS": return "\u{20AA}"
    default: return code
    }
  }

  private static func decomposeDecimal(
    _ value: Double,
    minFraction: Int,
    maxFraction: Int
  ) -> (isNegative: Bool, intDigits: String, fracDigits: String) {
    let isNeg = value < 0.0
    let absVal = abs(value)
    var scale: Double = 1.0
    for _ in 0..<maxFraction { scale *= 10.0 }

    let roundedScaled = (absVal * scale).rounded()
    if roundedScaled == 0.0 {
      let zeros = minFraction > 0 ? String(repeating: "0", count: minFraction) : ""
      return (false, "0", zeros)
    }

    if roundedScaled >= 9e17 || !roundedScaled.isFinite {
      let intStr = Self.formatUnsignedLarge(absVal.rounded())
      let isPlainDigits = Self.isASCIIUnsignedInteger(intStr)
      let zeros =
        (isPlainDigits && minFraction > 0) ? String(repeating: "0", count: minFraction) : ""
      return (isNeg, intStr, zeros)
    }

    var intScale: UInt64 = 1
    for _ in 0..<maxFraction { intScale *= 10 }
    let scaledInt = UInt64(roundedScaled)
    let intPart = scaledInt / intScale
    let fracPart = scaledInt % intScale

    if maxFraction == 0 {
      return (isNeg, String(intPart), "")
    }
    var fracChars = Array(String(fracPart))
    if fracChars.count < maxFraction {
      fracChars.insert(contentsOf: repeatElement("0", count: maxFraction - fracChars.count), at: 0)
    }
    while fracChars.count > minFraction && fracChars.last == "0" {
      fracChars.removeLast()
    }
    return (isNeg, String(intPart), String(fracChars))
  }

  private static func formatUnsignedLarge(_ value: Double) -> String {
    if value >= 0.0 && value < Double(UInt64.max) {
      return String(UInt64(value))
    }
    return String(value)
  }

  private static func isASCIIUnsignedInteger(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
  }

  private static func groupDigits(_ digits: String, symbols: Symbols, enabled: Bool) -> String {
    guard enabled && digits.count > symbols.primaryGroupSize && Self.isASCIIUnsignedInteger(digits)
    else { return digits }
    let chars = Array(digits)
    var chunks: [String] = []
    var end = chars.count
    var groupSize = max(symbols.primaryGroupSize, 1)
    while end > 0 {
      let start = max(end - groupSize, 0)
      chunks.append(String(chars[start..<end]))
      end = start
      groupSize = max(symbols.secondaryGroupSize, 1)
    }
    return chunks.reversed().joined(separator: symbols.groupingSeparator)
  }

  private static func uppercasedASCII(_ s: String) -> String {
    var out: [UInt8] = []
    out.reserveCapacity(s.utf8.count)
    for b in s.utf8 {
      out.append((b >= 0x61 && b <= 0x7A) ? b - 32 : b)
    }
    return String(decoding: out, as: UTF8.self)
  }
}

/// Pure-Swift CLDR list formatter supporting `.conjunction`, `.disjunction`, and `.unit` lists.
public struct ListFormatter: Sendable, Equatable {
  @frozen
  public enum Style: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
    case conjunction = 0
    case disjunction = 1
    case unit = 2
  }

  private struct Pattern {
    let pair: String
    let start: String
    let middle: String
    let end: String
  }

  package let locale: LocaleID
  package let style: Style

  public init(locale: LocaleID = .enUS, style: Style = .conjunction) {
    self.locale = locale
    self.style = style
  }

  /// Joins `items` into a grammatically localized list string.
  public func format(_ items: [String]) -> String {
    guard !items.isEmpty else { return "" }
    if items.count == 1 { return items[0] }
    let pattern = Self.pattern(for: locale, style: style)
    if items.count == 2 {
      return Self.apply(pattern.pair, items[0], items[1])
    }
    var acc = Self.apply(pattern.start, items[0], items[1])
    if items.count > 3 {
      for idx in 2..<(items.count - 1) {
        acc = Self.apply(pattern.middle, acc, items[idx])
      }
    }
    return Self.apply(pattern.end, acc, items[items.count - 1])
  }

  private static func apply(_ template: String, _ a: String, _ b: String) -> String {
    I18nContext.interpolate(template, arguments: ["0": a, "1": b])
  }

  private static func pattern(for locale: LocaleID, style: Style) -> Pattern {
    switch style {
    case .unit:
      switch locale.language {
      case "ja", "zh":
        return Pattern(pair: "{0}{1}", start: "{0}{1}", middle: "{0}{1}", end: "{0}{1}")
      default:
        return Pattern(pair: "{0}, {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0}, {1}")
      }
    case .conjunction:
      return conjunctionPattern(for: locale)
    case .disjunction:
      return disjunctionPattern(for: locale)
    }
  }

  private static func conjunctionPattern(for locale: LocaleID) -> Pattern {
    switch locale.language {
    case "en":
      let end = locale.region == "GB" ? "{0} and {1}" : "{0}, and {1}"
      return Pattern(pair: "{0} and {1}", start: "{0}, {1}", middle: "{0}, {1}", end: end)
    case "de":
      return Pattern(pair: "{0} und {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} und {1}")
    case "fr":
      return Pattern(pair: "{0} et {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} et {1}")
    case "es":
      return Pattern(pair: "{0} y {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} y {1}")
    case "it":
      return Pattern(pair: "{0} e {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} e {1}")
    case "pt":
      return Pattern(pair: "{0} e {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} e {1}")
    case "nl":
      return Pattern(pair: "{0} en {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} en {1}")
    case "ru", "uk":
      return Pattern(
        pair: "{0} \u{0438} {1}",
        start: "{0}, {1}",
        middle: "{0}, {1}",
        end: "{0} \u{0438} {1}"
      )
    case "pl":
      return Pattern(pair: "{0} i {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} i {1}")
    case "ja", "zh":
      return Pattern(
        pair: "{0}\u{3001}{1}",
        start: "{0}\u{3001}{1}",
        middle: "{0}\u{3001}{1}",
        end: "{0}\u{3001}{1}"
      )
    case "ko":
      return Pattern(
        pair: "{0} \u{BC0F} {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} \u{BC0F} {1}"
      )
    case "ar":
      return Pattern(
        pair: "{0} \u{0648}{1}",
        start: "{0}\u{060C} {1}",
        middle: "{0}\u{060C} {1}",
        end: "{0}\u{060C} \u{0648}{1}"
      )
    default:
      return Pattern(pair: "{0}, {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0}, {1}")
    }
  }

  private static func disjunctionPattern(for locale: LocaleID) -> Pattern {
    switch locale.language {
    case "en":
      let end = locale.region == "GB" ? "{0} or {1}" : "{0}, or {1}"
      return Pattern(pair: "{0} or {1}", start: "{0}, {1}", middle: "{0}, {1}", end: end)
    case "de":
      return Pattern(
        pair: "{0} oder {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} oder {1}")
    case "fr":
      return Pattern(pair: "{0} ou {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} ou {1}")
    case "es":
      return Pattern(pair: "{0} o {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} o {1}")
    case "it":
      return Pattern(pair: "{0} o {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} o {1}")
    case "pt":
      return Pattern(pair: "{0} ou {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} ou {1}")
    case "nl":
      return Pattern(pair: "{0} of {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} of {1}")
    case "ru":
      return Pattern(
        pair: "{0} \u{0438}\u{043B}\u{0438} {1}",
        start: "{0}, {1}",
        middle: "{0}, {1}",
        end: "{0} \u{0438}\u{043B}\u{0438} {1}"
      )
    case "pl":
      return Pattern(pair: "{0} lub {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} lub {1}")
    case "ja":
      return Pattern(
        pair: "{0}\u{307E}\u{305F}\u{306F}{1}",
        start: "{0}\u{3001}{1}",
        middle: "{0}\u{3001}{1}",
        end: "{0}\u{3001}\u{307E}\u{305F}\u{306F}{1}"
      )
    case "zh":
      return Pattern(
        pair: "{0}\u{6216}{1}",
        start: "{0}\u{3001}{1}",
        middle: "{0}\u{3001}{1}",
        end: "{0}\u{6216}{1}"
      )
    case "ar":
      return Pattern(
        pair: "{0} \u{0623}\u{0648} {1}",
        start: "{0}\u{060C} {1}",
        middle: "{0}\u{060C} {1}",
        end: "{0}\u{060C} \u{0623}\u{0648} {1}"
      )
    default:
      return Pattern(pair: "{0} / {1}", start: "{0}, {1}", middle: "{0}, {1}", end: "{0} / {1}")
    }
  }
}
