import Testing
@testable import SerenaI18n

@Suite("SerenaI18n currency precision and visible plural operands")
struct DecimalQuantityTests {
  @Test("CLDR standard currency digits differ from cash precision and the default")
  func currencyPrecision() {
    let context = I18nContext.default
    for code in ["XOF", "BIF", "HUF", "IQD", "IDR"] {
      #expect(context.formatCurrency(2.6, code: code) == "\(code)\u{00A0}3")
    }
    for code in ["TWD", "XXX", "CHF"] {
      #expect(context.formatCurrency(2.61, code: code) == "\(code)\u{00A0}2.61")
    }
    for code in ["BHD", "JOD", "KWD", "LYD", "OMR", "TND"] {
      #expect(context.formatCurrency(2.6, code: code) == "\(code)\u{00A0}2.600")
    }
    for code in ["CLF", "UYW"] {
      #expect(context.formatCurrency(2.12348, code: code) == "\(code)\u{00A0}2.1235")
    }
    let german = context.withLocale(.deDE)
    #expect(german.formatCurrency(-1234.5678, code: "kwd") == "-1.234,568\u{00A0}KWD")
    let custom = DecimalFormatter(
      style: .currency, currencyCode: "KWD", minimumFractionDigits: 1, maximumFractionDigits: 1
    )
    #expect(custom.format(2.61) == "KWD\u{00A0}2.6")
  }

  private var context: I18nContext {
    let message = PluralMessage(
      zero: "{count} zero", one: "{count} one", two: "{count} two", few: "{count} few",
      other: "{count} other"
    )
    let table = MessageTable(plurals: ["items": message])
    return I18nContext(catalog: MessageCatalog(tables: [.enUS: table]))
  }

  @Test("Default plural operands follow rounding, carries and trimmed zeros")
  func displayedQuantity() {
    let en = context
    for value in [1.0001, 0.9999, -1.0001] {
      #expect(PluralRules.select(value, locale: .enUS) == .one)
      #expect(en.plural("items", value: value) == "\(en.formatDecimal(value)) one")
    }
    #expect(en.plural("items", value: 1.0005) == "1.001 other")
    #expect(en.plural("items", value: 1.9999, type: .ordinal) == "2 two")
    #expect(en.plural("items", value: 1.0001, arguments: ["count": "A"]) == "A one")
    #expect(en.withLocale(.ru).plural("items", value: 21.9999) == "22 few")
    #expect(en.withLocale(.ar).plural("items", value: -0.0001) == "0 zero")
  }

  @Test("Fixed precision preserves visible zeros, clamps extreme counts and rounds once")
  func fixedPrecision() throws {
    let en = context
    #expect(en.plural("items", value: 1.0001, fractionDigits: 1) == "1.0 other")
    #expect(en.plural("items", value: 0.9999, fractionDigits: -1) == "1 one")
    #expect(en.plural("items", value: 1.0001, fractionDigits: .max) == "1.000100000 other")
    #expect(en.withLocale(.de).plural("items", value: 1.001, fractionDigits: 2) == "1,00 other")
    let formatter = DecimalFormatter(minimumFractionDigits: 4, maximumFractionDigits: 4)
    let quantity = formatter.rounded(-1.02004)
    let operands = try #require(PluralOperands(quantity))
    #expect(formatter.format(quantity) == "-1.0200")
    #expect(operands == PluralOperands(parsing: "1.0200"))
  }

  @Test("Numeric plural rules ignore visible zeros but not nonzero fractions")
  func numericOperand() throws {
    #expect(context.plural("items", value: 1.2, type: .ordinal) == "1.2 other")
    #expect(PluralRules.select(1.0, fractionDigits: 1, locale: .en, type: .ordinal) == .one)
    let ar = context.withLocale(.ar)
    #expect(ar.plural("items", value: 3.0, fractionDigits: 1) == "3.0 few")
    #expect(PluralRules.select(111.0, fractionDigits: 2, locale: .ar) == .many)
    #expect(PluralRules.select(3.1, locale: .ar) == .other)
    let precise = try #require(PluralOperands(parsing: "1.000000000000000001"))
    #expect(PluralRules.select(operands: precise, locale: .en, type: .ordinal) == .other)
    #expect(PluralRules.select(operands: precise, locale: .ar) == .other)
  }

  @Test("Parsing rejects integer or fraction overflow instead of dropping digits")
  func parsingBounds() throws {
    let limit = try #require(PluralOperands(parsing: "-\(UInt64.max).\(Int64.max)"))
    #expect(limit.i == UInt64.max && limit.f == Int64.max)
    #expect(PluralOperands(parsing: "18446744073709551616") == nil)
    #expect(PluralOperands(parsing: "0.9223372036854775808") == nil)
  }

  @Test("Special values cannot select zero, and scaling large magnitudes preserves digits")
  func extremes() {
    let ar = context.withLocale(.ar)
    #expect(ar.plural("items", value: .nan) == "NaN other")
    #expect(ar.plural("items", value: -.infinity) == "-\u{221E} other")
    #expect(ar.plural("items", value: .greatestFiniteMagnitude).hasSuffix(" other"))
    #expect(
      context.plural("items", value: 1_000_000_000.25, fractionDigits: 9)
        == "1,000,000,000.250000000 other"
    )
    #expect(PluralOperands(integer: .min).i == UInt64(Int.min.magnitude))
  }

  @Test("Arabic locales and numbering extensions use deterministic Latin digits")
  func numberingSystems() throws {
    let arabic = try #require(LocaleID(parsing: "ar-EG-u-nu-arab"))
    #expect(arabic.identifier == "ar-EG")
    #expect(context.withLocale(arabic).formatDecimal(1234.5) == "1,234.5")
    #expect(context.withLocale(arabic).plural("items", value: 1.9999) == "2 two")
    #expect(PluralOperands(parsing: "١٫٢") == nil)
  }
}
