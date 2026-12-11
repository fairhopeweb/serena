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

  package let locale: LocaleID
  package let numeric: NumericStyle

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
      case "it": return "ora"
      case "pt": return "agora"
      case "nl": return "nu"
      case "pl": return "teraz"
      case "ja": return "\u{4ECA}"
      case "zh": return "\u{73B0}\u{5728}"
      case "ko": return "\u{C9C0}\u{AE08}"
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
      case ("it", -1): return "ieri"
      case ("it", 0): return "oggi"
      case ("it", 1): return "domani"
      case ("pt", -1): return "ontem"
      case ("pt", 0): return "hoje"
      case ("pt", 1): return "amanh\u{00E3}"
      case ("nl", -1): return "gisteren"
      case ("nl", 0): return "vandaag"
      case ("nl", 1): return "morgen"
      case ("ja", -1): return "\u{6628}\u{65E5}"
      case ("ja", 0): return "\u{4ECA}\u{65E5}"
      case ("ja", 1): return "\u{660E}\u{65E5}"
      case ("zh", -1): return "\u{6628}\u{5929}"
      case ("zh", 0): return "\u{4ECA}\u{5929}"
      case ("zh", 1): return "\u{660E}\u{5929}"
      case ("ko", -1): return "\u{C5B4}\u{C81C}"
      case ("ko", 0): return "\u{C624}\u{B298}"
      case ("ko", 1): return "\u{B0B4}\u{C77C}"
      case ("ar", -1): return "\u{0623}\u{0645}\u{0633}"
      case ("ar", 0): return "\u{0627}\u{0644}\u{064A}\u{0648}\u{0645}"
      case ("ar", 1): return "\u{063A}\u{062F}\u{064B}\u{0627}"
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
    case "it":
      return italianUnit(unit, singular: singular)
    case "pt":
      return portugueseUnit(unit, singular: singular)
    case "nl":
      return dutchUnit(unit, singular: singular)
    case "ja":
      return cjkUnit(unit, isJapanese: true)
    case "zh":
      return cjkUnit(unit, isJapanese: false)
    case "ko":
      return koreanUnit(unit)
    case "ru":
      return russianUnit(unit, category: category)
    case "pl":
      return polishUnit(unit, category: category)
    case "ar":
      return arabicUnit(unit, category: category)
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

  private static func italianUnit(_ unit: RelativeTimeUnit, singular: Bool) -> String {
    switch unit {
    case .second: return singular ? "secondo" : "secondi"
    case .minute: return singular ? "minuto" : "minuti"
    case .hour: return singular ? "ora" : "ore"
    case .day: return singular ? "giorno" : "giorni"
    case .week: return singular ? "settimana" : "settimane"
    case .month: return singular ? "mese" : "mesi"
    case .year: return singular ? "anno" : "anni"
    }
  }

  private static func portugueseUnit(_ unit: RelativeTimeUnit, singular: Bool) -> String {
    switch unit {
    case .second: return singular ? "segundo" : "segundos"
    case .minute: return singular ? "minuto" : "minutos"
    case .hour: return singular ? "hora" : "horas"
    case .day: return singular ? "dia" : "dias"
    case .week: return singular ? "semana" : "semanas"
    case .month: return singular ? "m\u{00EA}s" : "meses"
    case .year: return singular ? "ano" : "anos"
    }
  }

  private static func dutchUnit(_ unit: RelativeTimeUnit, singular: Bool) -> String {
    switch unit {
    case .second: return singular ? "seconde" : "seconden"
    case .minute: return singular ? "minuut" : "minuten"
    case .hour: return "uur"
    case .day: return singular ? "dag" : "dagen"
    case .week: return singular ? "week" : "weken"
    case .month: return singular ? "maand" : "maanden"
    case .year: return "jaar"
    }
  }

  private static func koreanUnit(_ unit: RelativeTimeUnit) -> String {
    switch unit {
    case .second: return "\u{CD08}"
    case .minute: return "\u{BD84}"
    case .hour: return "\u{C2DC}\u{AC04}"
    case .day: return "\u{C77C}"
    case .week: return "\u{C8FC}"
    case .month: return "\u{AC1C}\u{C6D4}"
    case .year: return "\u{B144}"
    }
  }

  private static func arabicUnit(_ unit: RelativeTimeUnit, category: PluralCategory) -> String {
    switch (unit, category) {
    case (.second, .two): return "\u{062B}\u{0627}\u{0646}\u{064A}\u{062A}\u{064A}\u{0646}"
    case (.second, .few): return "\u{062B}\u{0648}\u{0627}\u{0646}"
    case (.second, _): return "\u{062B}\u{0627}\u{0646}\u{064A}\u{0629}"
    case (.minute, .two): return "\u{062F}\u{0642}\u{064A}\u{0642}\u{062A}\u{064A}\u{0646}"
    case (.minute, .few): return "\u{062F}\u{0642}\u{0627}\u{0626}\u{0642}"
    case (.minute, _): return "\u{062F}\u{0642}\u{064A}\u{0642}\u{0629}"
    case (.hour, .two): return "\u{0633}\u{0627}\u{0639}\u{062A}\u{064A}\u{0646}"
    case (.hour, .few): return "\u{0633}\u{0627}\u{0639}\u{0627}\u{062A}"
    case (.hour, _): return "\u{0633}\u{0627}\u{0639}\u{0629}"
    case (.day, .two): return "\u{064A}\u{0648}\u{0645}\u{064A}\u{0646}"
    case (.day, .few): return "\u{0623}\u{064A}\u{0627}\u{0645}"
    case (.day, .many): return "\u{064A}\u{0648}\u{0645}\u{064B}\u{0627}"
    case (.day, _): return "\u{064A}\u{0648}\u{0645}"
    case (.week, .two): return "\u{0623}\u{0633}\u{0628}\u{0648}\u{0639}\u{064A}\u{0646}"
    case (.week, .few): return "\u{0623}\u{0633}\u{0627}\u{0628}\u{064A}\u{0639}"
    case (.week, .many): return "\u{0623}\u{0633}\u{0628}\u{0648}\u{0639}\u{064B}\u{0627}"
    case (.week, _): return "\u{0623}\u{0633}\u{0628}\u{0648}\u{0639}"
    case (.month, .two): return "\u{0634}\u{0647}\u{0631}\u{064A}\u{0646}"
    case (.month, .few): return "\u{0623}\u{0634}\u{0647}\u{0631}"
    case (.month, .many): return "\u{0634}\u{0647}\u{0631}\u{064B}\u{0627}"
    case (.month, _): return "\u{0634}\u{0647}\u{0631}"
    case (.year, .two): return "\u{0633}\u{0646}\u{062A}\u{064A}\u{0646}"
    case (.year, .few): return "\u{0633}\u{0646}\u{0648}\u{0627}\u{062A}"
    case (.year, _): return "\u{0633}\u{0646}\u{0629}"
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
