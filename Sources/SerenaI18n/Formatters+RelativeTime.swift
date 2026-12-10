/// Time unit supported by `RelativeTimeFormatter`.
@frozen
public enum RelativeTimeUnit: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case second = 0
  case minute = 1
  case hour = 2
  case day = 3
  case week = 4
  case month = 5
  case year = 6
}

/// Pure-Swift CLDR relative time formatter supporting past and future offsets across major locales.
public struct RelativeTimeFormatter: Sendable, Equatable {
  /// Controls whether natural words like `"yesterday"` / `"tomorrow"` are used for `-1`/`0`/`+1`.
  @frozen
  public enum NumericStyle: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
    case always = 0
    case auto = 1
  }

  public let locale: LocaleID
  public let numeric: NumericStyle

  public init(locale: LocaleID = .enUS, numeric: NumericStyle = .auto) {
    self.locale = locale
    self.numeric = numeric
  }

  /// Formats an integer `value` offset (negative = past, positive = future, `0` = now/current).
  public func format(_ value: Int, unit: RelativeTimeUnit) -> String {
    if numeric == .auto, let named = Self.namedRelative(value: value, unit: unit, locale: locale) {
      return named
    }
    let absValue = value == Int.min ? Int.max : abs(value)
    let category = PluralRules.select(absValue, locale: locale, type: .cardinal)
    let countStr = DecimalFormatter(locale: locale, style: .integer).format(absValue)
    let unitName = Self.localizedUnit(unit, category: category, locale: locale)
    let pattern = Self.directionPattern(isPast: value < 0, locale: locale)
    return I18nContext.interpolate(pattern, arguments: ["0": countStr, "u": unitName])
  }

  private static func directionPattern(isPast: Bool, locale: LocaleID) -> String {
    switch locale.language {
    case "de": return isPast ? "vor {0} {u}" : "in {0} {u}"
    case "fr": return isPast ? "il y a {0} {u}" : "dans {0} {u}"
    case "es": return isPast ? "hace {0} {u}" : "dentro de {0} {u}"
    case "it": return isPast ? "{0} {u} fa" : "tra {0} {u}"
    case "pt": return isPast ? "h\u{00E1} {0} {u}" : "em {0} {u}"
    case "nl": return isPast ? "{0} {u} geleden" : "over {0} {u}"
    case "ru":
      return isPast
        ? "{0} {u} \u{043D}\u{0430}\u{0437}\u{0430}\u{0434}"
        : "\u{0447}\u{0435}\u{0440}\u{0435}\u{0437} {0} {u}"
    case "pl": return isPast ? "{0} {u} temu" : "za {0} {u}"
    case "ja": return isPast ? "{0}{u}\u{524D}" : "{0}{u}\u{5F8C}"
    case "zh": return isPast ? "{0}{u}\u{524D}" : "{0}{u}\u{540E}"
    case "ko": return isPast ? "{0}{u} \u{C804}" : "{0}{u} \u{D6C4}"
    case "ar":
      return isPast
        ? "\u{0642}\u{0628}\u{0644} {0} {u}"
        : "\u{062E}\u{0644}\u{0627}\u{0644} {0} {u}"
    default: return isPast ? "{0} {u} ago" : "in {0} {u}"
    }
  }

  private static func namedRelative(
    value: Int,
    unit: RelativeTimeUnit,
    locale: LocaleID
  ) -> String? {
    guard value >= -1 && value <= 1 else { return nil }
    if unit == .second && value == 0 {
      switch locale.language {
      case "de": return "jetzt"
      case "fr": return "maintenant"
      case "es": return "ahora"
      case "ja": return "\u{4ECA}"
      case "zh": return "\u{73B0}\u{5728}"
      case "ru": return "\u{0441}\u{0435}\u{0439}\u{0447}\u{0430}\u{0441}"
      case "ar": return "\u{0627}\u{0644}\u{0622}\u{0646}"
      default: return "now"
      }
    }
    if unit == .day {
      switch (locale.language, value) {
      case ("en", -1): return "yesterday"
      case ("en", 0): return "today"
      case ("en", 1): return "tomorrow"
      case ("de", -1): return "gestern"
      case ("de", 0): return "heute"
      case ("de", 1): return "morgen"
      case ("fr", -1): return "hier"
      case ("fr", 0): return "aujourd\u{2019}hui"
      case ("fr", 1): return "demain"
      case ("es", -1): return "ayer"
      case ("es", 0): return "hoy"
      case ("es", 1): return "ma\u{00F1}ana"
      case ("ja", -1): return "\u{6628}\u{65E5}"
      case ("ja", 0): return "\u{4ECA}\u{65E5}"
      case ("ja", 1): return "\u{660E}\u{65E5}"
      case ("zh", -1): return "\u{6628}\u{5929}"
      case ("zh", 0): return "\u{4ECA}\u{5929}"
      case ("zh", 1): return "\u{660E}\u{5929}"
      default: return nil
      }
    }
    return nil
  }

  private static func localizedUnit(
    _ unit: RelativeTimeUnit,
    category: PluralCategory,
    locale: LocaleID
  ) -> String {
    let singular = category == .one
    switch locale.language {
    case "de":
      return germanUnit(unit, singular: singular)
    case "fr":
      return frenchUnit(unit, singular: singular)
    case "es":
      return spanishUnit(unit, singular: singular)
    case "ja":
      return cjkUnit(unit, isJapanese: true)
    case "zh":
      return cjkUnit(unit, isJapanese: false)
    case "ru":
      return russianUnit(unit, category: category)
    case "pl":
      return polishUnit(unit, category: category)
    default:
      return englishUnit(unit, singular: singular)
    }
  }

  private static func englishUnit(_ unit: RelativeTimeUnit, singular: Bool) -> String {
    switch unit {
    case .second: return singular ? "second" : "seconds"
    case .minute: return singular ? "minute" : "minutes"
    case .hour: return singular ? "hour" : "hours"
    case .day: return singular ? "day" : "days"
    case .week: return singular ? "week" : "weeks"
    case .month: return singular ? "month" : "months"
    case .year: return singular ? "year" : "years"
    }
  }

  private static func germanUnit(_ unit: RelativeTimeUnit, singular: Bool) -> String {
    switch unit {
    case .second: return singular ? "Sekunde" : "Sekunden"
    case .minute: return singular ? "Minute" : "Minuten"
    case .hour: return singular ? "Stunde" : "Stunden"
    case .day: return singular ? "Tag" : "Tagen"
    case .week: return singular ? "Woche" : "Wochen"
    case .month: return singular ? "Monat" : "Monaten"
    case .year: return singular ? "Jahr" : "Jahren"
    }
  }

  private static func frenchUnit(_ unit: RelativeTimeUnit, singular: Bool) -> String {
    switch unit {
    case .second: return singular ? "seconde" : "secondes"
    case .minute: return singular ? "minute" : "minutes"
    case .hour: return singular ? "heure" : "heures"
    case .day: return singular ? "jour" : "jours"
    case .week: return singular ? "semaine" : "semaines"
    case .month: return "mois"
    case .year: return singular ? "an" : "ans"
    }
  }

  private static func spanishUnit(_ unit: RelativeTimeUnit, singular: Bool) -> String {
    switch unit {
    case .second: return singular ? "segundo" : "segundos"
    case .minute: return singular ? "minuto" : "minutos"
    case .hour: return singular ? "hora" : "horas"
    case .day: return singular ? "d\u{00ED}a" : "d\u{00ED}as"
    case .week: return singular ? "semana" : "semanas"
    case .month: return singular ? "mes" : "meses"
    case .year: return singular ? "a\u{00F1}o" : "a\u{00F1}os"
    }
  }

  private static func cjkUnit(_ unit: RelativeTimeUnit, isJapanese: Bool) -> String {
    switch unit {
    case .second: return "\u{79D2}"
    case .minute: return isJapanese ? "\u{5206}" : "\u{5206}\u{949F}"
    case .hour: return isJapanese ? "\u{6642}\u{9593}" : "\u{5C0F}\u{65F6}"
    case .day: return isJapanese ? "\u{65E5}" : "\u{5929}"
    case .week: return isJapanese ? "\u{9031}\u{9593}" : "\u{5468}"
    case .month: return isJapanese ? "\u{304B}\u{6708}" : "\u{4E2A}\u{6708}"
    case .year: return "\u{5E74}"
    }
  }

  private static func russianUnit(_ unit: RelativeTimeUnit, category: PluralCategory) -> String {
    switch (unit, category) {
    case (.second, .one): return "\u{0441}\u{0435}\u{043A}\u{0443}\u{043D}\u{0434}\u{0443}"
    case (.second, .few): return "\u{0441}\u{0435}\u{043A}\u{0443}\u{043D}\u{0434}\u{044B}"
    case (.second, _): return "\u{0441}\u{0435}\u{043A}\u{0443}\u{043D}\u{0434}"
    case (.minute, .one): return "\u{043C}\u{0438}\u{043D}\u{0443}\u{0442}\u{0443}"
    case (.minute, .few): return "\u{043C}\u{0438}\u{043D}\u{0443}\u{0442}\u{044B}"
    case (.minute, _): return "\u{043C}\u{0438}\u{043D}\u{0443}\u{0442}"
    case (.hour, .one): return "\u{0447}\u{0430}\u{0441}"
    case (.hour, .few): return "\u{0447}\u{0430}\u{0441}\u{0430}"
    case (.hour, _): return "\u{0447}\u{0430}\u{0441}\u{043E}\u{0432}"
    case (.day, .one): return "\u{0434}\u{0435}\u{043D}\u{044C}"
    case (.day, .few): return "\u{0434}\u{043D}\u{044F}"
    case (.day, _): return "\u{0434}\u{043D}\u{0435}\u{0439}"
    case (.week, .one): return "\u{043D}\u{0435}\u{0434}\u{0435}\u{043B}\u{044E}"
    case (.week, .few): return "\u{043D}\u{0435}\u{0434}\u{0435}\u{043B}\u{0438}"
    case (.week, _): return "\u{043D}\u{0435}\u{0434}\u{0435}\u{043B}\u{044C}"
    case (.month, .one): return "\u{043C}\u{0435}\u{0441}\u{044F}\u{0446}"
    case (.month, .few): return "\u{043C}\u{0435}\u{0441}\u{044F}\u{0446}\u{0430}"
    case (.month, _): return "\u{043C}\u{0435}\u{0441}\u{044F}\u{0446}\u{0435}\u{0432}"
    case (.year, .one): return "\u{0433}\u{043E}\u{0434}"
    case (.year, .few): return "\u{0433}\u{043E}\u{0434}\u{0430}"
    case (.year, _): return "\u{043B}\u{0435}\u{0442}"
    }
  }

  private static func polishUnit(_ unit: RelativeTimeUnit, category: PluralCategory) -> String {
    switch (unit, category) {
    case (.second, .one): return "sekund\u{0119}"
    case (.second, .few): return "sekundy"
    case (.second, _): return "sekund"
    case (.minute, .one): return "minut\u{0119}"
    case (.minute, .few): return "minuty"
    case (.minute, _): return "minut"
    case (.hour, .one): return "godzin\u{0119}"
    case (.hour, .few): return "godziny"
    case (.hour, _): return "godzin"
    case (.day, .one): return "dzie\u{0144}"
    case (.day, _): return "dni"
    case (.week, .one): return "tydzie\u{0144}"
    case (.week, .few): return "tygodnie"
    case (.week, _): return "tygodni"
    case (.month, .one): return "miesi\u{0105}c"
    case (.month, .few): return "miesi\u{0105}ce"
    case (.month, _): return "miesi\u{0119}cy"
    case (.year, .one): return "rok"
    case (.year, .few): return "lata"
    case (.year, _): return "lat"
    }
  }
}
