private import SerenaCore

/// CLDR plural category selected for cardinal or ordinal quantities.
@frozen
public enum PluralCategory: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case zero = 0
  case one = 1
  case two = 2
  case few = 3
  case many = 4
  case other = 5
}

/// Grammatical plural rule kind.
@frozen
public enum PluralType: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case cardinal = 0
  case ordinal = 1
}

/// CLDR LDML Part 3 plural operands extracted from an integer, decimal, or numeric string.
@frozen
package struct PluralOperands: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Absolute value of the source number (`n`).
  package let n: Double

  /// Integer digits of `n` (`i`).
  package let i: Int64

  /// Number of visible fraction digits including trailing zeros (`v`).
  package let v: Int

  /// Number of visible fraction digits excluding trailing zeros (`w`).
  package let w: Int

  /// Visible fraction digits including trailing zeros (`f`).
  package let f: Int64

  /// Visible fraction digits excluding trailing zeros (`t`).
  package let t: Int64

  /// Compact decimal exponent (`e`, `0` for standard numbers).
  package let e: Int

  @inlinable
  package init(n: Double, i: Int64, v: Int, w: Int, f: Int64, t: Int64, e: Int = 0) {
    self.n = n.isFinite ? abs(n) : 0.0
    self.i = max(i, 0)
    self.v = max(v, 0)
    self.w = max(w, 0)
    self.f = max(f, 0)
    self.t = max(t, 0)
    self.e = max(e, 0)
  }

  /// Creates exact integer operands (`v == 0, f == 0`).
  @inlinable
  package init(integer value: Int) {
    let mag: UInt64 = value == Int.min ? UInt64(Int.max) + 1 : UInt64(value < 0 ? -value : value)
    let clampedI = mag > UInt64(Int64.max) ? Int64.max : Int64(mag)
    self.n = Double(mag)
    self.i = clampedI
    self.v = 0
    self.w = 0
    self.f = 0
    self.t = 0
    self.e = 0
  }

  /// Creates operands from a floating-point value and optional explicit visible fraction digit
  /// count (e.g. `1.0` with `fractionDigits: 1` produces `v == 1, w == 0, f == 0`).
  package init(decimal value: Double, fractionDigits: Int? = nil) {
    guard value.isFinite else {
      self.init(n: 0, i: 0, v: 0, w: 0, f: 0, t: 0)
      return
    }
    let absVal = abs(value)
    if let explicitDigits = fractionDigits {
      let digits = min(max(explicitDigits, 0), 9)
      let scale = Self.pow10(digits)
      let scaled = (absVal * Double(scale)).rounded()
      let total = scaled >= Double(Int64.max) ? Int64.max : Int64(scaled)
      let intPart = total / scale
      let fracPart = total % scale
      var trimmedFrac = fracPart
      var wCount = digits
      while wCount > 0 && trimmedFrac % 10 == 0 {
        trimmedFrac /= 10
        wCount -= 1
      }
      self.init(
        n: Double(total) / Double(scale),
        i: intPart,
        v: digits,
        w: wCount,
        f: fracPart,
        t: trimmedFrac
      )
      return
    }

    let intDouble = absVal.rounded(.towardZero)
    let intPart = intDouble >= Double(Int64.max) ? Int64.max : Int64(intDouble)
    let frac = absVal - intDouble
    if frac < 1e-9 {
      self.init(n: intDouble, i: intPart, v: 0, w: 0, f: 0, t: 0)
      return
    }
    let scale: Int64 = 1_000_000
    var rawFrac = Int64((frac * Double(scale)).rounded())
    var finalInt = intPart
    if rawFrac >= scale {
      finalInt = intPart < Int64.max ? intPart + 1 : intPart
      rawFrac = 0
    }
    if rawFrac == 0 {
      self.init(n: Double(finalInt), i: finalInt, v: 0, w: 0, f: 0, t: 0)
      return
    }
    var digits = 6
    while digits > 0 && rawFrac % 10 == 0 {
      rawFrac /= 10
      digits -= 1
    }
    self.init(
      n: absVal,
      i: finalInt,
      v: digits,
      w: digits,
      f: rawFrac,
      t: rawFrac
    )
  }

  /// Parses an ASCII decimal string preserving visible trailing zeros (`"1.00"` -> `v = 2`).
  package init?(parsing string: String) {
    let trimmed = string.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return nil }
    let bytes = Array(trimmed.utf8)
    var idx = 0
    if bytes[0] == 0x2D || bytes[0] == 0x2B { idx += 1 }
    guard idx < bytes.count else { return nil }

    var intVal: Int64 = 0
    var hasIntDigit = false
    while idx < bytes.count && bytes[idx] >= 0x30 && bytes[idx] <= 0x39 {
      hasIntDigit = true
      let d = Int64(bytes[idx] - 0x30)
      if intVal <= (Int64.max - d) / 10 {
        intVal = intVal * 10 + d
      }
      idx += 1
    }

    var vCount = 0
    var wCount = 0
    var fVal: Int64 = 0
    var tVal: Int64 = 0
    var hasFracDigit = false
    if idx < bytes.count && bytes[idx] == 0x2E {
      idx += 1
      while idx < bytes.count && bytes[idx] >= 0x30 && bytes[idx] <= 0x39 {
        hasFracDigit = true
        let d = Int64(bytes[idx] - 0x30)
        vCount += 1
        if fVal <= (Int64.max - d) / 10 {
          fVal = fVal * 10 + d
        }
        idx += 1
      }
      tVal = fVal
      wCount = vCount
      while wCount > 0 && tVal % 10 == 0 {
        tVal /= 10
        wCount -= 1
      }
    }
    guard idx == bytes.count && (hasIntDigit || hasFracDigit) else { return nil }
    let parsedDouble = Double(trimmed).map(abs) ?? Double(intVal)
    self.init(n: parsedDouble, i: intVal, v: vCount, w: wCount, f: fVal, t: tVal)
  }

  private static func pow10(_ exp: Int) -> Int64 {
    var result: Int64 = 1
    for _ in 0..<exp { result *= 10 }
    return result
  }
}

/// Pure-Swift CLDR cardinal and ordinal plural rule evaluator covering 40+ locales.
public enum PluralRules {
  /// Selects the CLDR plural category for an integer count.
  public static func select(
    _ count: Int,
    locale: LocaleID,
    type: PluralType = .cardinal
  ) -> PluralCategory {
    select(operands: PluralOperands(integer: count), locale: locale, type: type)
  }

  /// Selects the CLDR plural category for a floating-point value with optional visible fraction
  /// digit count.
  public static func select(
    _ value: Double,
    fractionDigits: Int? = nil,
    locale: LocaleID,
    type: PluralType = .cardinal
  ) -> PluralCategory {
    guard value.isFinite else { return .other }
    let ops = PluralOperands(decimal: value, fractionDigits: fractionDigits)
    return select(operands: ops, locale: locale, type: type)
  }

  /// Selects the CLDR plural category for precomputed `PluralOperands`.
  package static func select(
    operands op: PluralOperands,
    locale: LocaleID,
    type: PluralType = .cardinal
  ) -> PluralCategory {
    switch type {
    case .cardinal:
      return selectCardinal(op, locale: locale)
    case .ordinal:
      return selectOrdinal(op, locale: locale)
    }
  }

  // MARK: - Cardinal Rules

  private static func selectCardinal(_ op: PluralOperands, locale: LocaleID) -> PluralCategory {
    switch locale.language {
    case "en", "de", "nl", "sv", "da", "no", "nb", "nn", "fi", "et", "el", "hu", "bg", "tr", "eu",
      "gl", "af", "sw", "sq", "ur", "ta", "te", "ml", "ne":
      return (op.i == 1 && op.v == 0) ? .one : .other
    case "it", "ca":
      return cardinalRomanceStrictOne(op)
    case "es":
      if op.n == 1.0 { return .one }
      return isMillionMany(op) ? .many : .other
    case "fr":
      if op.i == 0 || op.i == 1 { return .one }
      return isMillionMany(op) ? .many : .other
    case "pt":
      if locale.region == "PT" {
        return cardinalRomanceStrictOne(op)
      }
      if op.i == 0 || op.i == 1 { return .one }
      return isMillionMany(op) ? .many : .other
    case "hi", "bn", "fa", "gu", "kn", "mr", "zu":
      return (op.i == 0 || op.n == 1.0) ? .one : .other
    case "is":
      let i10 = op.i % 10
      let i100 = op.i % 100
      let t10 = op.t % 10
      let t100 = op.t % 100
      if (op.t == 0 && i10 == 1 && i100 != 11) || (op.t != 0 && t10 == 1 && t100 != 11) {
        return .one
      }
      return .other
    case "ru", "uk", "be":
      return cardinalEastSlavic(op)
    case "sr", "hr", "bs":
      return cardinalSouthSlavic(op)
    case "pl":
      return cardinalPolish(op)
    case "cs", "sk":
      return cardinalCzechSlovak(op)
    case "ar":
      return cardinalArabic(op)
    case "he":
      if (op.i == 1 && op.v == 0) || (op.i == 0 && op.v != 0) { return .one }
      if op.i == 2 && op.v == 0 { return .two }
      return .other
    case "cy":
      return cardinalWelsh(op)
    case "ga":
      return cardinalIrish(op)
    case "lt":
      return cardinalLithuanian(op)
    case "lv":
      return cardinalLatvian(op)
    case "ro":
      if op.i == 1 && op.v == 0 { return .one }
      if op.v != 0 || op.n == 0.0 || (op.i != 1 && (1...19).contains(op.i % 100)) { return .few }
      return .other
    case "sl":
      if op.v == 0 && op.i % 100 == 1 { return .one }
      if op.v == 0 && op.i % 100 == 2 { return .two }
      if (op.v == 0 && (3...4).contains(op.i % 100)) || op.v != 0 { return .few }
      return .other
    case "mt":
      if op.n == 1.0 { return .one }
      if op.n == 2.0 { return .two }
      if op.n == 0.0 || (op.v == 0 && (3...10).contains(op.i % 100)) { return .few }
      if op.v == 0 && (11...19).contains(op.i % 100) { return .many }
      return .other
    case "ja", "zh", "ko", "th", "vi", "id", "ms", "my", "km", "lo", "jv", "su", "bo", "dz":
      return .other
    default:
      return (op.i == 1 && op.v == 0) ? .one : .other
    }
  }

  private static func isMillionMany(_ op: PluralOperands) -> Bool {
    op.e == 0 && op.i != 0 && op.i % 1_000_000 == 0 && op.v == 0
  }

  private static func cardinalRomanceStrictOne(_ op: PluralOperands) -> PluralCategory {
    if op.i == 1 && op.v == 0 { return .one }
    return isMillionMany(op) ? .many : .other
  }

  private static func cardinalEastSlavic(_ op: PluralOperands) -> PluralCategory {
    guard op.v == 0 else { return .other }
    let mod10 = op.i % 10
    let mod100 = op.i % 100
    if mod10 == 1 && mod100 != 11 { return .one }
    if (2...4).contains(mod10) && !(12...14).contains(mod100) { return .few }
    if mod10 == 0 || (5...9).contains(mod10) || (11...14).contains(mod100) { return .many }
    return .other
  }

  private static func cardinalSouthSlavic(_ op: PluralOperands) -> PluralCategory {
    let i10 = op.i % 10
    let i100 = op.i % 100
    let f10 = op.f % 10
    let f100 = op.f % 100
    if (op.v == 0 && i10 == 1 && i100 != 11) || (op.v != 0 && f10 == 1 && f100 != 11) {
      return .one
    }
    if (op.v == 0 && (2...4).contains(i10) && !(12...14).contains(i100))
      || (op.v != 0 && (2...4).contains(f10) && !(12...14).contains(f100))
    {
      return .few
    }
    return .other
  }

  private static func cardinalPolish(_ op: PluralOperands) -> PluralCategory {
    guard op.v == 0 else { return .other }
    if op.i == 1 { return .one }
    let mod10 = op.i % 10
    let mod100 = op.i % 100
    if (2...4).contains(mod10) && !(12...14).contains(mod100) { return .few }
    if (op.i != 1 && (0...1).contains(mod10)) || (5...9).contains(mod10)
      || (12...14).contains(mod100)
    {
      return .many
    }
    return .other
  }

  private static func cardinalCzechSlovak(_ op: PluralOperands) -> PluralCategory {
    if op.i == 1 && op.v == 0 { return .one }
    if (2...4).contains(op.i) && op.v == 0 { return .few }
    if op.v != 0 { return .many }
    return .other
  }

  private static func cardinalArabic(_ op: PluralOperands) -> PluralCategory {
    if op.n == 0.0 { return .zero }
    if op.n == 1.0 { return .one }
    if op.n == 2.0 { return .two }
    if op.v == 0 {
      let mod100 = op.i % 100
      if (3...10).contains(mod100) { return .few }
      if (11...99).contains(mod100) { return .many }
    }
    return .other
  }

  private static func cardinalWelsh(_ op: PluralOperands) -> PluralCategory {
    if op.n == 0.0 { return .zero }
    if op.n == 1.0 { return .one }
    if op.n == 2.0 { return .two }
    if op.n == 3.0 { return .few }
    if op.n == 6.0 { return .many }
    return .other
  }

  private static func cardinalIrish(_ op: PluralOperands) -> PluralCategory {
    if op.n == 1.0 { return .one }
    if op.n == 2.0 { return .two }
    if op.v == 0 && (3...6).contains(op.i) { return .few }
    if op.v == 0 && (7...10).contains(op.i) { return .many }
    return .other
  }

  private static func cardinalLithuanian(_ op: PluralOperands) -> PluralCategory {
    let mod10 = op.i % 10
    let mod100 = op.i % 100
    if op.v == 0 && mod10 == 1 && !(11...19).contains(mod100) { return .one }
    if op.v == 0 && (2...9).contains(mod10) && !(11...19).contains(mod100) { return .few }
    if op.f != 0 { return .many }
    return .other
  }

  private static func cardinalLatvian(_ op: PluralOperands) -> PluralCategory {
    let i10 = op.i % 10
    let i100 = op.i % 100
    let f10 = op.f % 10
    let f100 = op.f % 100
    if (op.v == 0 && (i10 == 0 || (11...19).contains(i100)))
      || (op.v == 2 && (11...19).contains(f100))
    {
      return .zero
    }
    if (op.v == 0 && i10 == 1 && i100 != 11) || (op.v == 2 && f10 == 1 && f100 != 11)
      || (op.v != 2 && op.v > 0 && f10 == 1)
    {
      return .one
    }
    return .other
  }

  // MARK: - Ordinal Rules

  private static func selectOrdinal(_ op: PluralOperands, locale: LocaleID) -> PluralCategory {
    let nInt = op.i
    let mod10 = nInt % 10
    let mod100 = nInt % 100
    switch locale.language {
    case "en":
      if mod10 == 1 && mod100 != 11 { return .one }
      if mod10 == 2 && mod100 != 12 { return .two }
      if mod10 == 3 && mod100 != 13 { return .few }
      return .other
    case "fr", "ga", "ro", "vi", "fil", "sq":
      return nInt == 1 ? .one : .other
    case "sv":
      return (mod10 == 1 || mod10 == 2) && mod100 != 11 && mod100 != 12 ? .one : .other
    case "it":
      return (nInt == 8 || nInt == 11 || nInt == 80 || nInt == 800) ? .many : .other
    case "ca":
      if nInt == 1 || nInt == 3 { return .one }
      if nInt == 2 { return .two }
      if nInt == 4 { return .few }
      return .other
    case "cy":
      if nInt == 0 || nInt == 7 || nInt == 8 || nInt == 9 { return .zero }
      if nInt == 1 { return .one }
      if nInt == 2 { return .two }
      if nInt == 3 || nInt == 4 { return .few }
      if nInt == 5 || nInt == 6 { return .many }
      return .other
    case "uk":
      return (mod10 == 3 && mod100 != 13) ? .few : .other
    case "hu":
      return (nInt == 1 || nInt == 5) ? .one : .other
    case "hi", "gu":
      if nInt == 1 { return .one }
      if nInt == 2 || nInt == 3 { return .two }
      if nInt == 4 { return .few }
      if nInt == 6 { return .many }
      return .other
    default:
      return .other
    }
  }
}
