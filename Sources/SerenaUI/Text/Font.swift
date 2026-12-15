public import SerenaText

/// Visual typeface design family for SwiftUI-aligned `Font` values and `.fontDesign(_:)`.
@frozen
public enum FontDesign: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case `default` = 0
  case serif = 1
  case rounded = 2
  case monospaced = 3

  /// Maps this design onto its canonical `SerenaText` family token.
  public func resolvedFontFamily(
    defaultFamily: String, monospacedFamily: String = Theme.light.typography.mono.fontFamily
  ) -> String {
    switch self {
    case .default: return defaultFamily
    case .serif: return "serif"
    case .rounded: return "ui-rounded"
    case .monospaced: return monospacedFamily
    }
  }
}

/// Condensed/expanded glyph width targeting OpenType's `wdth` variation axis.
@frozen
public enum FontWidth: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case compressed = 0
  case condensed = 1
  case standard = 2
  case expanded = 3

  /// OpenType `wdth` percentage (`75`, `85`, `100`, `115`).
  @inlinable
  public var widthPercentage: Float {
    switch self {
    case .compressed: return 75.0
    case .condensed: return 85.0
    case .standard: return 100.0
    case .expanded: return 115.0
    }
  }
}

/// Semantic typographic scale tiers resolved against the active `Theme`.
@frozen
public enum FontTextStyle: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case largeTitle = 0
  case title = 1
  case title2 = 2
  case title3 = 3
  case headline = 4
  case subheadline = 5
  case body = 6
  case callout = 7
  case footnote = 8
  case caption = 9
  case caption2 = 10
}

/// SwiftUI-aligned declarative font descriptor resolving to `SerenaText.TextStyle` against the
/// active `Theme` and inherited `.fontDesign(_:)` / `.fontWidth(_:)` environment values.
public struct Font: Sendable, Equatable, Hashable {
  public typealias Design = FontDesign
  public typealias Width = FontWidth
  public typealias TextStyle = FontTextStyle

  internal enum Base: Sendable, Equatable, Hashable {
    case semantic(FontTextStyle, design: FontDesign?, weight: FontWeight?)
    case system(sizeBits: UInt32, weight: FontWeight, design: FontDesign)
    case custom(name: String, sizeBits: UInt32, relativeTo: FontTextStyle?)
  }

  internal var base: Base
  internal var weightOverride: FontWeight?
  internal var widthOverride: FontWidth?
  internal var isItalicOverride: Bool?
  internal var isMonospacedOverride: Bool
  internal var isFixedSize = false
  private var variations: [FontVariationCoord] = []
  private var featureOverrides: FontFeatureSet?

  internal init(
    base: Base,
    weightOverride: FontWeight? = nil,
    widthOverride: FontWidth? = nil,
    isItalicOverride: Bool? = nil,
    isMonospacedOverride: Bool = false
  ) {
    self.base = base
    self.weightOverride = weightOverride
    self.widthOverride = widthOverride
    self.isItalicOverride = isItalicOverride
    self.isMonospacedOverride = isMonospacedOverride
  }

  // MARK: - Semantic Presets

  public static let largeTitle = Font.system(.largeTitle)
  public static let title = Font.system(.title)
  public static let title2 = Font.system(.title2)
  public static let title3 = Font.system(.title3)
  public static let headline = Font.system(.headline)
  public static let subheadline = Font.system(.subheadline)
  public static let body = Font.system(.body)
  public static let callout = Font.system(.callout)
  public static let footnote = Font.system(.footnote)
  public static let caption = Font.system(.caption)
  public static let caption2 = Font.system(.caption2)

  // MARK: - Factories

  /// Creates a semantic system font scaled from `Theme.typography`.
  public static func system(
    _ style: Font.TextStyle,
    design: Font.Design? = nil,
    weight: FontWeight? = nil
  ) -> Font {
    Font(base: .semantic(style, design: design, weight: weight))
  }

  /// Creates a system font with explicit `weight` and `design`.
  public static func system(
    size: Float,
    weight: FontWeight = .regular,
    design: Font.Design = .default
  ) -> Font {
    Font(base: .system(sizeBits: sanitizeSize(size).bitPattern, weight: weight, design: design))
  }

  /// Creates a custom family font at `size` points resolved via `SystemFontCatalog` when enabled.
  public static func custom(_ name: String, size: Float) -> Font {
    Font(base: .custom(name: name, sizeBits: sanitizeSize(size).bitPattern, relativeTo: nil))
  }

  /// Creates a custom family font at a fixed `fixedSize` in points.
  public static func custom(_ name: String, fixedSize: Float) -> Font {
    var font = custom(name, size: fixedSize)
    font.isFixedSize = true
    return font
  }

  /// Creates a custom family font at `size` points annotated with a semantic text style.
  public static func custom(
    _ name: String,
    size: Float,
    relativeTo textStyle: Font.TextStyle
  ) -> Font {
    Font(base: .custom(name: name, sizeBits: sanitizeSize(size).bitPattern, relativeTo: textStyle))
  }

  // MARK: - Fluent Modifiers

  public func weight(_ weight: FontWeight) -> Font {
    var copy = self
    copy.weightOverride = weight
    return copy
  }

  public func width(_ width: Font.Width) -> Font {
    var copy = self
    copy.widthOverride = width
    return copy
  }

  public func bold() -> Font {
    var copy = self
    copy.weightOverride = .bold
    return copy
  }

  public func italic() -> Font {
    var copy = self
    copy.isItalicOverride = true
    return copy
  }

  public func monospaced() -> Font {
    var copy = self
    copy.isMonospacedOverride = true
    return copy
  }

  /// Sets a design-space coordinate. The most recent value for a given axis wins.
  public func variation(_ tag: FontVariationAxisTag, _ value: Float) -> Font {
    guard value.isFinite else { return self }
    var copy = self
    copy.variations.removeAll { $0.tag == tag }
    copy.variations.append(FontVariationCoord(tag: tag, value: value))
    return copy
  }

  /// Overrides the inherited OpenType feature set.
  public func features(_ features: FontFeatureSet) -> Font {
    var copy = self
    copy.featureOverrides = features
    return copy
  }

  /// Requests tabular figures while keeping the current typeface and other explicit features.
  public func monospacedDigit() -> Font {
    var features = featureOverrides ?? .init()
    features["tnum"] = 1
    return self.features(features)
  }

  // MARK: - Resolution to SerenaText.TextStyle

  internal var hasExplicitCustomFamily: Bool {
    if case .custom = base { return true }
    return false
  }

  internal var hasExplicitDesign: Bool {
    if isMonospacedOverride { return true }
    switch base {
    case .semantic(_, let design, _): return design != nil && design != .default
    case .system(_, _, let design): return design != .default
    case .custom: return true
    }
  }

  /// Resolves this declarative `Font` into a concrete `SerenaText.TextStyle` against `theme`.
  public func resolvedTextStyle(
    in theme: Theme,
    designOverride: Font.Design? = nil,
    widthOverride envWidth: Font.Width? = nil
  ) -> SerenaText.TextStyle {
    var result: SerenaText.TextStyle
    let baseFamily = theme.typography.body.fontFamily
    let mono = theme.typography.mono.fontFamily

    switch base {
    case .semantic(let textStyle, let design, let weight):
      result = Self.baseStyle(for: textStyle, in: theme)
      let effectiveDesign: FontDesign =
        isMonospacedOverride
        ? .monospaced
        : (design ?? designOverride ?? .default)
      result.fontFamily = effectiveDesign.resolvedFontFamily(
        defaultFamily: baseFamily, monospacedFamily: mono
      )
      if let weight { result.weight = weight }

    case .system(let sizeBits, let weight, let design):
      result = theme.typography.body
      result.fontSize = Float(bitPattern: sizeBits)
      result.weight = weight
      let effectiveDesign: FontDesign =
        isMonospacedOverride
        ? .monospaced
        : (design != .default ? design : (designOverride ?? .default))
      result.fontFamily = effectiveDesign.resolvedFontFamily(
        defaultFamily: baseFamily, monospacedFamily: mono
      )

    case .custom(let name, let sizeBits, _):
      result = theme.typography.body
      result.fontFamily = isMonospacedOverride ? mono : name
      result.fontSize = Float(bitPattern: sizeBits)
      result.weight = .regular
    }

    if let weightOverride {
      result.weight = weightOverride
    }
    if let effectiveWidth = widthOverride ?? envWidth {
      result.fontWidth = effectiveWidth.widthPercentage
    }
    if let isItalicOverride {
      result.style = isItalicOverride ? .italic : .normal
    }
    if let featureOverrides { result.fontFeatures = featureOverrides }
    for coord in variations {
      result.variationCoords.removeAll { $0.tag == coord.tag }
      result.variationCoords.append(coord)
    }
    return result
  }

  private static func baseStyle(
    for style: FontTextStyle,
    in theme: Theme
  ) -> SerenaText.TextStyle {
    let typo = theme.typography
    switch style {
    case .largeTitle:
      return typo.display
    case .title:
      var s = typo.headline
      s.fontSize = max(typo.headline.fontSize + 4.0, 26.0)
      return s
    case .title2:
      return typo.headline
    case .title3:
      return typo.title
    case .headline:
      var s = typo.body
      s.fontSize = typo.body.fontSize + 1.0
      s.weight = .semiBold
      return s
    case .subheadline:
      var s = typo.body
      s.fontSize = max(typo.body.fontSize - 1.0, 10.0)
      return s
    case .body:
      return typo.body
    case .callout:
      return typo.callout
    case .footnote:
      var s = typo.body
      s.fontSize = max(typo.body.fontSize - 2.0, 9.0)
      return s
    case .caption:
      return typo.caption
    case .caption2:
      var s = typo.caption
      s.fontSize = max(typo.caption.fontSize - 1.0, 9.0)
      return s
    }
  }

  private static func sanitizeSize(_ value: Float) -> Float {
    (value.isFinite && value > 0.0) ? value : 14.0
  }
}

private struct FontResolutionPolicyKey: EnvironmentKey {
  static let defaultValue: FontResolutionPolicy? = nil
}

extension EnvironmentValues {
  /// Optional host-level `FontResolutionPolicy` override applied by `SerenaAppHost` when set on a
  /// `Window`, `WindowGroup`, or `NamedScene`.
  public var fontResolutionPolicy: FontResolutionPolicy? {
    get { self[FontResolutionPolicyKey.self] }
    set { self[FontResolutionPolicyKey.self] = newValue }
  }
}

private struct TextScaleKey: EnvironmentKey {
  static let defaultValue: Float = 1
}

extension EnvironmentValues {
  /// Multiplier applied to paragraph and span font sizes except fixed-size fonts.
  public var textScale: Float {
    get { self[TextScaleKey.self] }
    set { self[TextScaleKey.self] = newValue.isFinite ? min(max(newValue, 0.5), 3) : 1 }
  }
}
