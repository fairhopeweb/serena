public import SerenaCore
private import SerenaInspector
public import SerenaUI

/// Typed errors thrown when loading or parsing live theme/token JSON overrides.
public enum TokenPatchError: Error, Sendable, Equatable, CustomStringConvertible {
  case io(FileIOError)
  case invalidJSON(String)
  case invalidRootObject
  case invalidTokenValue(key: String, reason: String)

  public var description: String {
    switch self {
    case .io(let error):
      return error.description
    case .invalidJSON(let message):
      return "Malformed token patch JSON: \(message)"
    case .invalidRootObject:
      return "Token patch root must be a JSON object"
    case .invalidTokenValue(let key, let reason):
      return "Invalid token '\(key)': \(reason)"
    }
  }
}

/// Pure-Swift live theme/token override bundle parsed from JSON via `SerenaInspector.JSONValue`.
public struct TokenPatch: Sendable, Equatable {
  /// Maximum safe logical-point metric accepted for radius and spacing token overrides.
  public static let maxMetricValue: Float = 16_384.0

  public var colorScheme: ColorScheme?
  public var colors: [String: Color]
  public var radii: [String: Float]
  public var spacing: [String: Float]

  public init(
    colorScheme: ColorScheme? = nil,
    colors: [String: Color] = [:],
    radii: [String: Float] = [:],
    spacing: [String: Float] = [:]
  ) {
    self.colorScheme = colorScheme
    self.colors = colors
    self.radii = radii
    self.spacing = spacing
  }

  public var background: Color? { colors["background"] }
  public var surface: Color? { colors["surface"] }
  public var text: Color? { colors["text"] }
  public var accent: Color? { colors["accent"] }
  public var radiusMedium: Float? { radii["md"] }
  public var paddingMedium: Float? { spacing["md"] }

  /// Parses flat or grouped (`palette`, `radii`, `spacing`) JSON token overrides deterministically.
  public static func parse(_ json: String) throws(TokenPatchError) -> TokenPatch {
    let value: JSONValue
    do {
      value = try JSONValue.parse(json)
    } catch {
      throw .invalidJSON(String(describing: error))
    }
    guard case .object(let root) = value else {
      throw .invalidRootObject
    }
    var patch = TokenPatch()
    try Self.applyObject(root, into: &patch)
    return patch
  }

  /// Applies this patch onto `theme`, returning a new updated `Theme`.
  public func apply(to theme: Theme) -> Theme {
    var result: Theme
    if let scheme = colorScheme, scheme != theme.colorScheme {
      result = .preset(for: scheme)
    } else {
      result = theme
    }
    applyPaletteOverrides(into: &result)
    applyRadiiOverrides(into: &result.radii)
    applySpacingOverrides(into: &result.spacing)
    return result
  }
}

extension TokenPatch {
  private static func applyObject(
    _ dict: [String: JSONValue],
    into patch: inout TokenPatch
  ) throws(TokenPatchError) {
    for key in dict.keys.sorted() {
      guard let value = dict[key] else { continue }
      if key == "colorScheme" || key == "scheme" || key == "theme" {
        patch.colorScheme = try Self.parseScheme(value, key: key)
      } else if key == "palette" {
        guard case .object(let nested) = value else {
          throw .invalidTokenValue(key: key, reason: "expected JSON object")
        }
        for colorKey in nested.keys.sorted() {
          if let colorVal = nested[colorKey], let canonical = Self.canonicalColorKey(colorKey) {
            patch.colors[canonical] = try Self.parseColor(colorVal, key: colorKey)
          }
        }
      } else if key == "radii" {
        guard case .object(let nested) = value else {
          throw .invalidTokenValue(key: key, reason: "expected JSON object")
        }
        for radKey in nested.keys.sorted() {
          if let radVal = nested[radKey], let canonical = Self.canonicalRadiusKey(radKey) {
            patch.radii[canonical] = try Self.parseNonNegativeFloat(radVal, key: radKey)
          }
        }
      } else if key == "spacing" || key == "padding" {
        guard case .object(let nested) = value else {
          throw .invalidTokenValue(key: key, reason: "expected JSON object")
        }
        for spaceKey in nested.keys.sorted() {
          if let spaceVal = nested[spaceKey], let canonical = Self.canonicalSpacingKey(spaceKey) {
            patch.spacing[canonical] = try Self.parseNonNegativeFloat(spaceVal, key: spaceKey)
          }
        }
      } else if let canonicalColor = Self.canonicalColorKey(key) {
        patch.colors[canonicalColor] = try Self.parseColor(value, key: key)
      } else if let canonicalRadius = Self.canonicalRadiusKey(key) {
        patch.radii[canonicalRadius] = try Self.parseNonNegativeFloat(value, key: key)
      } else if let canonicalSpacing = Self.canonicalSpacingKey(key) {
        patch.spacing[canonicalSpacing] = try Self.parseNonNegativeFloat(value, key: key)
      }
    }
  }

  private func applyPaletteOverrides(into theme: inout Theme) {
    if let v = colors["background"] { theme.palette.canvas = v }
    if let v = colors["surface"] { theme.palette.surface = v }
    if let v = colors["surfaceElevated"] { theme.palette.surfaceElevated = v }
    if let v = colors["surfaceSubtle"] { theme.palette.surfaceSubtle = v }
    if let v = colors["surfaceInteractive"] { theme.palette.surfaceInteractive = v }
    if let v = colors["surfacePressed"] { theme.palette.surfacePressed = v }
    var typographyTinted = false
    if let v = colors["text"] {
      theme.palette.foreground = v
      typographyTinted = true
    }
    if let v = colors["textMuted"] {
      theme.palette.foregroundMuted = v
      typographyTinted = true
    }
    if let v = colors["textSubtle"] {
      theme.palette.foregroundSubtle = v
      typographyTinted = true
    }
    if typographyTinted {
      theme.typography = .standard(for: theme.palette)
    }
    if let v = colors["foregroundOnAccent"] { theme.palette.foregroundOnAccent = v }
    if let v = colors["border"] { theme.palette.border = v }
    if let v = colors["borderStrong"] { theme.palette.borderStrong = v }
    if let v = colors["focusRing"] { theme.palette.focusRing = v }
    if let v = colors["accent"] { theme.palette.accent = v }
    if let v = colors["accentHover"] { theme.palette.accentHover = v }
    if let v = colors["accentSubtle"] { theme.palette.accentSubtle = v }
    if let v = colors["success"] { theme.palette.success = v }
    if let v = colors["warning"] { theme.palette.warning = v }
    if let v = colors["danger"] { theme.palette.danger = v }
    if let v = colors["controlTrack"] { theme.palette.controlTrack = v }
    if let v = colors["controlTrackActive"] { theme.palette.controlTrackActive = v }
    if let v = colors["controlThumb"] { theme.palette.controlThumb = v }
    if let v = colors["selection"] { theme.palette.selection = v }
    if let v = colors["scrim"] { theme.palette.scrim = v }
  }

  private func applyRadiiOverrides(into target: inout Radii) {
    if let v = radii["none"] { target.none = v }
    if let v = radii["xs"] { target.xs = v }
    if let v = radii["sm"] { target.sm = v }
    if let v = radii["md"] { target.md = v }
    if let v = radii["lg"] { target.lg = v }
    if let v = radii["xl"] { target.xl = v }
    if let v = radii["pill"] { target.pill = v }
  }

  private func applySpacingOverrides(into target: inout Spacing) {
    if let v = spacing["xxs"] { target.xxs = v }
    if let v = spacing["xs"] { target.xs = v }
    if let v = spacing["sm"] { target.sm = v }
    if let v = spacing["md"] { target.md = v }
    if let v = spacing["lg"] { target.lg = v }
    if let v = spacing["xl"] { target.xl = v }
    if let v = spacing["xxl"] { target.xxl = v }
  }

  private static func parseScheme(
    _ value: JSONValue,
    key: String
  ) throws(TokenPatchError) -> ColorScheme {
    guard let raw = value.stringValue else {
      throw .invalidTokenValue(key: key, reason: "expected 'light' or 'dark'")
    }
    switch raw.lowercased() {
    case "light": return .light
    case "dark": return .dark
    default:
      throw .invalidTokenValue(key: key, reason: "expected 'light' or 'dark'")
    }
  }

  private static func parseNonNegativeFloat(
    _ value: JSONValue,
    key: String
  ) throws(TokenPatchError) -> Float {
    guard let num = value.doubleValue, num.isFinite && num >= 0.0 else {
      throw .invalidTokenValue(key: key, reason: "expected non-negative finite number")
    }
    let narrowed = Float(num)
    guard narrowed.isFinite && narrowed >= 0.0 && narrowed <= Self.maxMetricValue else {
      throw .invalidTokenValue(
        key: key,
        reason: "expected finite value in 0...\(Int(Self.maxMetricValue))"
      )
    }
    return narrowed
  }

  private static func parseUnitChannel(
    _ value: JSONValue?,
    key: String,
    channel: String
  ) throws(TokenPatchError) -> Float {
    guard let num = value?.doubleValue, num.isFinite && num >= 0.0 && num <= 1.0 else {
      throw .invalidTokenValue(
        key: key,
        reason: "channel '\(channel)' must be a finite number in 0...1"
      )
    }
    return Float(num)
  }

  private static func parseColor(
    _ value: JSONValue,
    key: String
  ) throws(TokenPatchError) -> Color {
    switch value {
    case .string(let hex):
      return try Self.parseHexColor(hex, key: key)
    case .array(let components):
      guard components.count == 3 || components.count == 4 else {
        throw .invalidTokenValue(key: key, reason: "expected [r, g, b] or [r, g, b, a]")
      }
      let r = try Self.parseUnitChannel(components[0], key: key, channel: "r")
      let g = try Self.parseUnitChannel(components[1], key: key, channel: "g")
      let b = try Self.parseUnitChannel(components[2], key: key, channel: "b")
      let a =
        components.count == 4
        ? try Self.parseUnitChannel(components[3], key: key, channel: "a")
        : 1.0
      return .srgb(red: r, green: g, blue: b, alpha: a)
    case .object(let dict):
      let r = try Self.parseUnitChannel(dict["r"] ?? dict["red"], key: key, channel: "r")
      let g = try Self.parseUnitChannel(dict["g"] ?? dict["green"], key: key, channel: "g")
      let b = try Self.parseUnitChannel(dict["b"] ?? dict["blue"], key: key, channel: "b")
      let a: Float
      if let rawAlpha = dict["a"] ?? dict["alpha"] {
        a = try Self.parseUnitChannel(rawAlpha, key: key, channel: "a")
      } else {
        a = 1.0
      }
      return .srgb(red: r, green: g, blue: b, alpha: a)
    default:
      throw .invalidTokenValue(key: key, reason: "expected #RRGGBB string, [r,g,b], or object")
    }
  }

  private static func parseHexColor(_ raw: String, key: String) throws(TokenPatchError) -> Color {
    let trimmed = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
    let values = try Self.decodeHexNibbles(Array(trimmed.utf8), key: key)
    switch values.count {
    case 3, 4:
      let r = Float(values[0] * 17) / 255.0
      let g = Float(values[1] * 17) / 255.0
      let b = Float(values[2] * 17) / 255.0
      let a = values.count == 4 ? Float(values[3] * 17) / 255.0 : 1.0
      return .srgb(red: r, green: g, blue: b, alpha: a)
    case 6, 8:
      let r = Float((values[0] << 4) | values[1]) / 255.0
      let g = Float((values[2] << 4) | values[3]) / 255.0
      let b = Float((values[4] << 4) | values[5]) / 255.0
      let a = values.count == 8 ? Float((values[6] << 4) | values[7]) / 255.0 : 1.0
      return .srgb(red: r, green: g, blue: b, alpha: a)
    default:
      throw .invalidTokenValue(key: key, reason: "hex color must be 3, 4, 6, or 8 hex digits")
    }
  }

  private static func decodeHexNibbles(
    _ bytes: [UInt8],
    key: String
  ) throws(TokenPatchError) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(bytes.count)
    for byte in bytes {
      switch byte {
      case 0x30...0x39: out.append(byte - 0x30)
      case 0x41...0x46: out.append(byte - 0x41 + 10)
      case 0x61...0x66: out.append(byte - 0x61 + 10)
      default:
        throw .invalidTokenValue(key: key, reason: "invalid hex digit in color")
      }
    }
    return out
  }

  private static func canonicalColorKey(_ key: String) -> String? {
    switch key {
    case "background", "canvas": return "background"
    case "surface": return "surface"
    case "surfaceElevated": return "surfaceElevated"
    case "surfaceSubtle": return "surfaceSubtle"
    case "surfaceInteractive": return "surfaceInteractive"
    case "surfacePressed": return "surfacePressed"
    case "text", "foreground": return "text"
    case "textMuted", "foregroundMuted": return "textMuted"
    case "textSubtle", "foregroundSubtle": return "textSubtle"
    case "foregroundOnAccent": return "foregroundOnAccent"
    case "border": return "border"
    case "borderStrong": return "borderStrong"
    case "focusRing": return "focusRing"
    case "accent": return "accent"
    case "accentHover": return "accentHover"
    case "accentSubtle": return "accentSubtle"
    case "success": return "success"
    case "warning": return "warning"
    case "danger": return "danger"
    case "controlTrack": return "controlTrack"
    case "controlTrackActive": return "controlTrackActive"
    case "controlThumb": return "controlThumb"
    case "selection": return "selection"
    case "scrim": return "scrim"
    default: return nil
    }
  }

  private static func canonicalRadiusKey(_ key: String) -> String? {
    switch key {
    case "none", "radiusNone": return "none"
    case "xs", "radiusXS": return "xs"
    case "sm", "radiusSM", "radiusSmall": return "sm"
    case "md", "radiusMD", "radiusMedium": return "md"
    case "lg", "radiusLG", "radiusLarge": return "lg"
    case "xl", "radiusXL": return "xl"
    case "pill", "radiusPill": return "pill"
    default: return nil
    }
  }

  private static func canonicalSpacingKey(_ key: String) -> String? {
    switch key {
    case "xxs", "spacingXXS", "paddingXXS": return "xxs"
    case "xs", "spacingXS", "paddingXS": return "xs"
    case "sm", "spacingSM", "spacingSmall", "paddingSM", "paddingSmall": return "sm"
    case "md", "spacingMD", "spacingMedium", "paddingMD", "paddingMedium": return "md"
    case "lg", "spacingLG", "spacingLarge", "paddingLG", "paddingLarge": return "lg"
    case "xl", "spacingXL", "paddingXL": return "xl"
    case "xxl", "spacingXXL", "paddingXXL": return "xxl"
    default: return nil
    }
  }
}
