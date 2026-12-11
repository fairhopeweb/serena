/// Leaf `@safe` byte reader for `StaticString` enabling zero-allocation `MessageKey` hashing,
/// equality, and static catalog lookups under `.strictMemorySafety()`.
private enum StaticStringBytes {
  @safe
  static func fnv1aHash(_ text: StaticString) -> UInt64 {
    text.withUTF8Buffer { buffer in
      let span = unsafe buffer.span
      var hash: UInt64 = 0xCBF2_9CE4_8422_2325
      for idx in span.indices {
        hash ^= UInt64(span[idx])
        hash &*= 0x0000_0100_0000_01B3
      }
      return hash
    }
  }

  @safe
  static func equals(_ lhs: StaticString, _ rhs: StaticString) -> Bool {
    guard lhs.utf8CodeUnitCount == rhs.utf8CodeUnitCount else { return false }
    return lhs.withUTF8Buffer { lBuf in
      rhs.withUTF8Buffer { rBuf in
        let lSpan = unsafe lBuf.span
        let rSpan = unsafe rBuf.span
        for idx in lSpan.indices where lSpan[idx] != rSpan[idx] {
          return false
        }
        return true
      }
    }
  }

  @safe
  static func toString(_ text: StaticString) -> String {
    text.withUTF8Buffer { buffer in
      unsafe String(decoding: buffer, as: UTF8.self)
    }
  }
}

/// Compile-time registered localization key backed by an immortal `StaticString` identifier and
/// cached FNV-1a hash for zero-allocation catalog lookups.
@frozen
public struct MessageKey: Sendable, Equatable, Hashable, ExpressibleByStringLiteral,
  CustomStringConvertible
{
  package let id: StaticString
  private let cachedHash: UInt64

  public init(_ id: StaticString) {
    self.id = id
    self.cachedHash = StaticStringBytes.fnv1aHash(id)
  }

  public init(stringLiteral value: StaticString) {
    self.init(value)
  }

  public var stringValue: String { StaticStringBytes.toString(id) }

  public var description: String { stringValue }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.cachedHash == rhs.cachedHash && StaticStringBytes.equals(lhs.id, rhs.id)
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(cachedHash)
  }
}

/// Immutable per-`PluralCategory` message templates with mandatory `.other` fallback.
public struct PluralMessage: Sendable, Equatable {
  package let zero: String?
  package let one: String?
  package let two: String?
  package let few: String?
  package let many: String?
  package let other: String

  public init(
    zero: String? = nil,
    one: String? = nil,
    two: String? = nil,
    few: String? = nil,
    many: String? = nil,
    other: String
  ) {
    self.zero = zero
    self.one = one
    self.two = two
    self.few = few
    self.many = many
    self.other = other
  }

  /// Resolves the template for `category`, falling back to `other` when unspecified.
  package func template(for category: PluralCategory) -> String {
    switch category {
    case .zero: return zero ?? other
    case .one: return one ?? other
    case .two: return two ?? other
    case .few: return few ?? other
    case .many: return many ?? other
    case .other: return other
    }
  }
}

/// Immutable single-locale message bundle separating zero-alloc `StaticString` entries from
/// dynamic templates and CLDR plural messages.
public struct MessageTable: Sendable, Equatable {
  private struct StaticEntry: Sendable, Equatable {
    let key: MessageKey
    let value: StaticString

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.key == rhs.key && StaticStringBytes.equals(lhs.value, rhs.value)
    }
  }

  private let staticMap: [MessageKey: StaticEntry]
  package let messages: [MessageKey: String]
  package let plurals: [MessageKey: PluralMessage]

  public init(
    staticMessages: [MessageKey: StaticString] = [:],
    messages: [MessageKey: String] = [:],
    plurals: [MessageKey: PluralMessage] = [:]
  ) {
    var builtStatic: [MessageKey: StaticEntry] = [:]
    builtStatic.reserveCapacity(staticMessages.count)
    for (key, value) in staticMessages {
      builtStatic[key] = StaticEntry(key: key, value: value)
    }
    self.staticMap = builtStatic
    self.messages = messages
    self.plurals = plurals
  }

  /// Returns an immortal `StaticString` directly without heap allocation if registered statically.
  package func staticMessage(for key: MessageKey) -> StaticString? {
    staticMap[key]?.value
  }

  /// Returns a message template registered in either `staticMessages` or `messages`.
  package func template(for key: MessageKey) -> String? {
    if let staticEntry = staticMap[key] {
      return StaticStringBytes.toString(staticEntry.value)
    }
    return messages[key]
  }

  /// Returns a plural template group if registered for `key`.
  package func pluralMessage(for key: MessageKey) -> PluralMessage? {
    plurals[key]
  }
}

/// Immutable multi-locale message catalog supporting RFC 4647 fallback chain lookups.
public struct MessageCatalog: Sendable, Equatable {
  public static let empty = MessageCatalog(defaultLocale: .enUS, tables: [:])

  public let defaultLocale: LocaleID
  package let tables: [LocaleID: MessageTable]
  public let availableLocales: [LocaleID]

  public init(
    defaultLocale: LocaleID = .enUS,
    tables: [LocaleID: MessageTable] = [:]
  ) {
    self.defaultLocale = defaultLocale
    self.tables = tables
    self.availableLocales = tables.keys.sorted { $0.identifier < $1.identifier }
  }

  /// Zero-allocation lookup of a `StaticString` message following `locale`'s fallback chain,
  /// then `defaultLocale`'s fallback chain.
  package func staticMessage(for key: MessageKey, locale: LocaleID) -> StaticString? {
    if let direct = tables[locale]?.staticMessage(for: key) { return direct }
    for candidate in locale.fallbackChain where candidate != locale {
      if let hit = tables[candidate]?.staticMessage(for: key) { return hit }
    }
    if locale != defaultLocale {
      if let direct = tables[defaultLocale]?.staticMessage(for: key) { return direct }
      for candidate in defaultLocale.fallbackChain where candidate != defaultLocale {
        if let hit = tables[candidate]?.staticMessage(for: key) { return hit }
      }
    }
    return nil
  }

  /// Looks up a message template across `locale`'s fallback chain and `defaultLocale`.
  package func template(for key: MessageKey, locale: LocaleID) -> String? {
    if let direct = tables[locale]?.template(for: key) { return direct }
    for candidate in locale.fallbackChain where candidate != locale {
      if let hit = tables[candidate]?.template(for: key) { return hit }
    }
    if locale != defaultLocale {
      if let direct = tables[defaultLocale]?.template(for: key) { return direct }
      for candidate in defaultLocale.fallbackChain where candidate != defaultLocale {
        if let hit = tables[candidate]?.template(for: key) { return hit }
      }
    }
    return nil
  }

  /// Looks up a plural message group across `locale`'s fallback chain and `defaultLocale`.
  package func pluralMessage(for key: MessageKey, locale: LocaleID) -> PluralMessage? {
    if let direct = tables[locale]?.pluralMessage(for: key) { return direct }
    for candidate in locale.fallbackChain where candidate != locale {
      if let hit = tables[candidate]?.pluralMessage(for: key) { return hit }
    }
    if locale != defaultLocale {
      if let direct = tables[defaultLocale]?.pluralMessage(for: key) { return direct }
      for candidate in defaultLocale.fallbackChain where candidate != defaultLocale {
        if let hit = tables[candidate]?.pluralMessage(for: key) { return hit }
      }
    }
    return nil
  }
}

/// Active localization context binding a `LocaleID` and `MessageCatalog` for zero-alloc static
/// lookups, `{placeholder}` interpolation, CLDR pluralization, and locale-aware formatting.
public struct I18nContext: Sendable, Equatable {
  public static let `default` = I18nContext(locale: .enUS, catalog: .empty)

  public let locale: LocaleID
  public let catalog: MessageCatalog

  public init(locale: LocaleID = .enUS, catalog: MessageCatalog = .empty) {
    self.locale = locale
    self.catalog = catalog
  }

  /// Whether the active locale uses a right-to-left writing direction.
  public var isRightToLeft: Bool { locale.isRightToLeft }

  /// Returns a derived context using `newLocale` while preserving `catalog`.
  public func withLocale(_ newLocale: LocaleID) -> I18nContext {
    I18nContext(locale: newLocale, catalog: catalog)
  }

  /// Zero-allocation static lookup returning an immortal `StaticString` if available.
  public func staticMessage(for key: MessageKey) -> StaticString? {
    catalog.staticMessage(for: key, locale: locale)
  }

  /// Resolves a non-interpolated localized message for `key`, falling back to `key.stringValue`.
  public func message(_ key: MessageKey) -> String {
    catalog.template(for: key, locale: locale) ?? key.stringValue
  }

  /// Resolves and single-pass interpolates `{name}` placeholders using `arguments`.
  ///
  /// Escaped braces `{{` and `}}` render as literal `{` and `}`. Unknown placeholders stay intact.
  public func message(_ key: MessageKey, arguments: [String: String]) -> String {
    let raw = catalog.template(for: key, locale: locale) ?? key.stringValue
    guard !arguments.isEmpty else { return raw }
    return Self.interpolate(raw, arguments: arguments)
  }

  /// Resolves a CLDR pluralized message for an integer `count`, binding `{count}` automatically
  /// via `DecimalFormatter` unless explicitly overridden in `arguments`.
  public func plural(
    _ key: MessageKey,
    count: Int,
    type: PluralType = .cardinal,
    arguments: [String: String] = [:]
  ) -> String {
    let ops = PluralOperands(integer: count)
    var merged = arguments
    if merged["count"] == nil {
      merged["count"] = DecimalFormatter(locale: locale, style: .integer).format(count)
    }
    return plural(key, operands: ops, type: type, arguments: merged)
  }

  /// Resolves a CLDR pluralized message for a decimal quantity, binding `{count}` automatically
  /// unless explicitly overridden in `arguments`.
  public func plural(
    _ key: MessageKey,
    value: Double,
    fractionDigits: Int? = nil,
    type: PluralType = .cardinal,
    arguments: [String: String] = [:]
  ) -> String {
    let ops = PluralOperands(decimal: value, fractionDigits: fractionDigits)
    var merged = arguments
    if merged["count"] == nil {
      let minFrac = fractionDigits ?? 0
      let maxFrac = fractionDigits ?? 3
      merged["count"] = DecimalFormatter(
        locale: locale,
        style: .decimal,
        minimumFractionDigits: minFrac,
        maximumFractionDigits: maxFrac
      ).format(value)
    }
    return plural(key, operands: ops, type: type, arguments: merged)
  }

  /// Resolves a CLDR pluralized message for explicit `PluralOperands`.
  package func plural(
    _ key: MessageKey,
    operands: PluralOperands,
    type: PluralType = .cardinal,
    arguments: [String: String] = [:]
  ) -> String {
    let category = PluralRules.select(operands: operands, locale: locale, type: type)
    let template: String
    if let pluralMsg = catalog.pluralMessage(for: key, locale: locale) {
      template = pluralMsg.template(for: category)
    } else if let plain = catalog.template(for: key, locale: locale) {
      template = plain
    } else {
      template = key.stringValue
    }
    return Self.interpolate(template, arguments: arguments)
  }

  // MARK: - Formatting Convenience

  public func formatInteger(_ value: Int) -> String {
    DecimalFormatter(locale: locale, style: .integer).format(value)
  }

  public func formatDecimal(
    _ value: Double,
    minimumFractionDigits: Int = 0,
    maximumFractionDigits: Int = 3
  ) -> String {
    DecimalFormatter(
      locale: locale,
      style: .decimal,
      minimumFractionDigits: minimumFractionDigits,
      maximumFractionDigits: maximumFractionDigits
    ).format(value)
  }

  public func formatCurrency(_ value: Double, code: String) -> String {
    DecimalFormatter(locale: locale, style: .currency, currencyCode: code).format(value)
  }

  public func formatPercent(_ value: Double, maximumFractionDigits: Int = 0) -> String {
    DecimalFormatter(
      locale: locale,
      style: .percent,
      minimumFractionDigits: 0,
      maximumFractionDigits: maximumFractionDigits
    ).format(value)
  }

  public func formatList(_ items: [String], style: ListFormatter.Style = .conjunction) -> String {
    ListFormatter(locale: locale, style: style).format(items)
  }

  public func formatRelativeTime(
    _ value: Int,
    unit: RelativeTimeUnit,
    numeric: RelativeTimeFormatter.NumericStyle = .auto
  ) -> String {
    RelativeTimeFormatter(locale: locale, numeric: numeric).format(value, unit: unit)
  }

  // MARK: - Single-Pass Interpolation

  /// Single-pass O(n) `{name}` template interpolation that never re-expands substituted values.
  package static func interpolate(_ template: String, arguments: [String: String]) -> String {
    let bytes = Array(template.utf8)
    guard !bytes.isEmpty else { return template }
    var output = ""
    output.reserveCapacity(bytes.count + 16)
    var idx = 0
    while idx < bytes.count {
      let b = bytes[idx]
      if b == 0x7B {
        if idx + 1 < bytes.count && bytes[idx + 1] == 0x7B {
          output.append("{")
          idx += 2
          continue
        }
        var end = idx + 1
        while end < bytes.count && bytes[end] != 0x7D && bytes[end] != 0x7B {
          end += 1
        }
        if end < bytes.count && bytes[end] == 0x7D && end > idx + 1 {
          let key = String(decoding: bytes[(idx + 1)..<end], as: UTF8.self)
          if let replacement = arguments[key] {
            output.append(replacement)
          } else {
            output.append("{")
            output.append(key)
            output.append("}")
          }
          idx = end + 1
          continue
        }
      } else if b == 0x7D && idx + 1 < bytes.count && bytes[idx + 1] == 0x7D {
        output.append("}")
        idx += 2
        continue
      }
      var runEnd = idx + 1
      while runEnd < bytes.count && bytes[runEnd] != 0x7B && bytes[runEnd] != 0x7D {
        runEnd += 1
      }
      output.append(String(decoding: bytes[idx..<runEnd], as: UTF8.self))
      idx = runEnd
    }
    return output
  }
}
