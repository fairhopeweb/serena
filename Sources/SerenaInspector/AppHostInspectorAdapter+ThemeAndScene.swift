package import SerenaCore
private import SerenaHost
private import SerenaRuntime
public import SerenaUI

/// Summary of one scene exposed through the live inspector's `scene.list` RPC.
public struct InspectorSceneSummary: Sendable, Equatable {
  public let id: String
  public let title: String
  public let description: String
  public let isActive: Bool

  public init(
    id: String,
    title: String = "",
    description: String = "",
    isActive: Bool = false
  ) {
    self.id = id
    self.title = title
    self.description = description
    self.isActive = isActive
  }

  public func toJSON() -> JSONValue {
    .object([
      "id": .string(id),
      "title": .string(title.isEmpty ? id : title),
      "description": .string(description),
      "active": .bool(isActive),
    ])
  }
}

/// Optional `@AppActor` scene listing and live switching callbacks wired into
/// `AppHostInspectorAdapter`.
public struct InspectorSceneController: Sendable {
  public let listScenes: @AppActor @Sendable () -> [InspectorSceneSummary]
  public let switchScene: @AppActor @Sendable (String) -> Bool

  public init(
    listScenes: @escaping @AppActor @Sendable () -> [InspectorSceneSummary],
    switchScene: @escaping @AppActor @Sendable (String) -> Bool
  ) {
    self.listScenes = listScenes
    self.switchScene = switchScene
  }
}

/// Typed validation errors emitted by `InspectorThemePatcher.parseOverrides(_:)`.
package enum InspectorThemePatchError: Error, Sendable, Equatable {
  case invalidTokenValue(key: String, reason: String)
}

/// Cumulative theme overrides applied via `tokens.patch` or `--hot-tokens` so `theme.set` and
/// live token files share one canonical palette, radii, and spacing implementation.
package struct InspectorThemeOverrides: Sendable, Equatable {
  package var colorScheme: ColorScheme?
  package var colors: [String: Color]
  package var radii: [String: Float]
  package var spacing: [String: Float]

  package init(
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

  package mutating func merge(_ incoming: InspectorThemeOverrides) {
    if let scheme = incoming.colorScheme {
      colorScheme = scheme
    }
    for (k, v) in incoming.colors { colors[k] = v }
    for (k, v) in incoming.radii { radii[k] = v }
    for (k, v) in incoming.spacing { spacing[k] = v }
  }

  package func apply(to base: Theme, applyColorScheme: Bool = true) -> Theme {
    var result: Theme
    if applyColorScheme, let scheme = colorScheme, scheme != base.colorScheme {
      result = .preset(for: scheme)
    } else {
      result = base
    }
    applyColors(into: &result)
    applyRadii(into: &result.radii)
    applySpacing(into: &result.spacing)
    return result
  }

  private func applyColors(into theme: inout Theme) {
    if let v = colors["background"] { theme.palette.canvas = v }
    if let v = colors["surface"] { theme.palette.surface = v }
    if let v = colors["surfaceElevated"] { theme.palette.surfaceElevated = v }
    if let v = colors["surfaceSubtle"] { theme.palette.surfaceSubtle = v }
    if let v = colors["surfaceInteractive"] { theme.palette.surfaceInteractive = v }
    if let v = colors["surfacePressed"] { theme.palette.surfacePressed = v }
    var recolorTypography = false
    if let v = colors["text"] {
      theme.palette.foreground = v
      recolorTypography = true
    }
    if let v = colors["textMuted"] {
      theme.palette.foregroundMuted = v
      recolorTypography = true
    }
    if let v = colors["textSubtle"] {
      theme.palette.foregroundSubtle = v
      recolorTypography = true
    }
    if recolorTypography {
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

  private func applyRadii(into target: inout Radii) {
    if let v = radii["none"] { target.none = v }
    if let v = radii["xs"] { target.xs = v }
    if let v = radii["sm"] { target.sm = v }
    if let v = radii["md"] { target.md = v }
    if let v = radii["lg"] { target.lg = v }
    if let v = radii["xl"] { target.xl = v }
    if let v = radii["pill"] { target.pill = v }
  }

  private func applySpacing(into target: inout Spacing) {
    if let v = spacing["xxs"] { target.xxs = v }
    if let v = spacing["xs"] { target.xs = v }
    if let v = spacing["sm"] { target.sm = v }
    if let v = spacing["md"] { target.md = v }
    if let v = spacing["lg"] { target.lg = v }
    if let v = spacing["xl"] { target.xl = v }
    if let v = spacing["xxl"] { target.xxl = v }
  }
}

package enum InspectorThemePatcher {
  package static let maxMetricValue: Float = 16_384.0

  internal static func parse(
    _ dict: [String: JSONValue]
  ) throws -> (overrides: InspectorThemeOverrides, updatedFields: [String]) {
    do {
      return try Self.parseOverrides(dict)
    } catch {
      switch error {
      case .invalidTokenValue(let key, let reason):
        throw JSONRPCError.makeInvalidParams("Invalid token '\(key)': \(reason)")
      }
    }
  }

  package static func parseOverrides(
    _ dict: [String: JSONValue]
  ) throws(InspectorThemePatchError)
    -> (overrides: InspectorThemeOverrides, updatedFields: [String])
  {
    var overrides = InspectorThemeOverrides()
    var fields: Set<String> = []
    for key in dict.keys.sorted() {
      guard let value = dict[key] else { continue }
      if key == "colorScheme" || key == "scheme" || key == "theme" {
        overrides.colorScheme = try Self.parseSchemeValue(value, key: key)
        fields.insert("colorScheme")
      } else if key == "palette" {
        guard case .object(let nested) = value else {
          throw .invalidTokenValue(key: key, reason: "expected JSON object")
        }
        for colorKey in nested.keys.sorted() {
          if let raw = nested[colorKey], let canonical = Self.canonicalColorKey(colorKey) {
            overrides.colors[canonical] = try Self.parseColor(raw, key: colorKey)
            fields.insert("palette.\(canonical)")
          }
        }
      } else if key == "radii" {
        guard case .object(let nested) = value else {
          throw .invalidTokenValue(key: key, reason: "expected JSON object")
        }
        for radKey in nested.keys.sorted() {
          if let raw = nested[radKey], let canonical = Self.canonicalRadiusKey(radKey) {
            overrides.radii[canonical] = try Self.parseMetric(raw, key: radKey)
            fields.insert("radii.\(canonical)")
          }
        }
      } else if key == "spacing" || key == "padding" {
        guard case .object(let nested) = value else {
          throw .invalidTokenValue(key: key, reason: "expected JSON object")
        }
        for spaceKey in nested.keys.sorted() {
          if let raw = nested[spaceKey], let canonical = Self.canonicalSpacingKey(spaceKey) {
            overrides.spacing[canonical] = try Self.parseMetric(raw, key: spaceKey)
            fields.insert("spacing.\(canonical)")
          }
        }
      } else if let canonical = Self.canonicalColorKey(key) {
        overrides.colors[canonical] = try Self.parseColor(value, key: key)
        fields.insert("palette.\(canonical)")
      } else if let canonical = Self.canonicalRadiusKey(key) {
        overrides.radii[canonical] = try Self.parseMetric(value, key: key)
        fields.insert("radii.\(canonical)")
      } else if let canonical = Self.canonicalSpacingKey(key) {
        overrides.spacing[canonical] = try Self.parseMetric(value, key: key)
        fields.insert("spacing.\(canonical)")
      }
    }
    return (overrides, fields.sorted())
  }

  internal static func parseScheme(_ value: JSONValue, key: String) throws -> ColorScheme {
    do {
      return try Self.parseSchemeValue(value, key: key)
    } catch {
      throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be 'light' or 'dark'")
    }
  }

  package static func parseSchemeValue(
    _ value: JSONValue,
    key: String
  ) throws(InspectorThemePatchError) -> ColorScheme {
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

  private static func parseMetric(
    _ value: JSONValue,
    key: String
  ) throws(InspectorThemePatchError) -> Float {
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

  private static func parseChannel(
    _ value: JSONValue?,
    key: String,
    ch: String
  ) throws(InspectorThemePatchError) -> Float {
    guard let num = value?.doubleValue, num.isFinite && num >= 0.0 && num <= 1.0 else {
      throw .invalidTokenValue(
        key: key,
        reason: "channel '\(ch)' must be a finite number in 0...1"
      )
    }
    return Float(num)
  }

  private static func parseColor(
    _ value: JSONValue,
    key: String
  ) throws(InspectorThemePatchError) -> Color {
    switch value {
    case .string(let hex):
      return try Self.parseHexColor(hex, key: key)
    case .array(let items):
      guard items.count == 3 || items.count == 4 else {
        throw .invalidTokenValue(key: key, reason: "expected [r, g, b] or [r, g, b, a]")
      }
      let r = try Self.parseChannel(items[0], key: key, ch: "r")
      let g = try Self.parseChannel(items[1], key: key, ch: "g")
      let b = try Self.parseChannel(items[2], key: key, ch: "b")
      let a = items.count == 4 ? try Self.parseChannel(items[3], key: key, ch: "a") : 1.0
      return .srgb(red: r, green: g, blue: b, alpha: a)
    case .object(let dict):
      let r = try Self.parseChannel(dict["r"] ?? dict["red"], key: key, ch: "r")
      let g = try Self.parseChannel(dict["g"] ?? dict["green"], key: key, ch: "g")
      let b = try Self.parseChannel(dict["b"] ?? dict["blue"], key: key, ch: "b")
      let a: Float
      if let rawAlpha = dict["a"] ?? dict["alpha"] {
        a = try Self.parseChannel(rawAlpha, key: key, ch: "a")
      } else {
        a = 1.0
      }
      return .srgb(red: r, green: g, blue: b, alpha: a)
    default:
      throw .invalidTokenValue(key: key, reason: "expected #RRGGBB string, [r,g,b], or object")
    }
  }

  private static func parseHexColor(
    _ raw: String,
    key: String
  ) throws(InspectorThemePatchError) -> Color {
    let trimmed = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
    let byteCount = trimmed.utf8.count
    guard byteCount == 3 || byteCount == 4 || byteCount == 6 || byteCount == 8 else {
      throw .invalidTokenValue(key: key, reason: "hex color must be 3, 4, 6, or 8 hex digits")
    }
    var nibbles: [UInt8] = []
    nibbles.reserveCapacity(byteCount)
    for byte in trimmed.utf8 {
      switch byte {
      case 0x30...0x39: nibbles.append(byte - 0x30)
      case 0x41...0x46: nibbles.append(byte - 0x41 + 10)
      case 0x61...0x66: nibbles.append(byte - 0x61 + 10)
      default:
        throw .invalidTokenValue(key: key, reason: "invalid hex digit in color")
      }
    }
    switch nibbles.count {
    case 3, 4:
      let r = Float(nibbles[0] * 17) / 255.0
      let g = Float(nibbles[1] * 17) / 255.0
      let b = Float(nibbles[2] * 17) / 255.0
      let a = nibbles.count == 4 ? Float(nibbles[3] * 17) / 255.0 : 1.0
      return .srgb(red: r, green: g, blue: b, alpha: a)
    case 6, 8:
      let r = Float((nibbles[0] << 4) | nibbles[1]) / 255.0
      let g = Float((nibbles[2] << 4) | nibbles[3]) / 255.0
      let b = Float((nibbles[4] << 4) | nibbles[5]) / 255.0
      let a = nibbles.count == 8 ? Float((nibbles[6] << 4) | nibbles[7]) / 255.0 : 1.0
      return .srgb(red: r, green: g, blue: b, alpha: a)
    default:
      throw .invalidTokenValue(key: key, reason: "hex color must be 3, 4, 6, or 8 hex digits")
    }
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

extension AppHostInspectorAdapter {
  internal func handleTokensPatch(_ args: [String: JSONValue]) async throws -> JSONValue {
    let patchDict = try Self.extractPatchObject(from: args)
    let (overrides, updatedFields) = try InspectorThemePatcher.parse(patchDict)
    let updatedTheme = overrides.apply(to: host.environment.theme, applyColorScheme: true)
    if var existing = activeThemeOverrides {
      existing.merge(overrides)
      activeThemeOverrides = existing
    } else {
      activeThemeOverrides = overrides
    }
    host.setTheme(updatedTheme)
    host.invalidateAllSubtrees()
    _ = try await commitAndRender(recordTrace: false)
    return .object([
      "applied": .bool(true),
      "updatedFields": .array(updatedFields.map { .string($0) }),
    ])
  }

  internal func handleThemeSet(_ args: [String: JSONValue]) async throws -> JSONValue {
    guard let rawMode = args["mode"], !rawMode.isNull else {
      throw JSONRPCError.makeInvalidParams("Parameter 'mode' must be 'light' or 'dark'")
    }
    let scheme = try InspectorThemePatcher.parseScheme(rawMode, key: "mode")
    let preserveOverrides = try InspectorAdapterCodec.optionalBool(
      args, key: "preserveOverrides", default: true
    )
    let base = Theme.preset(for: scheme)
    let nextTheme: Theme
    if preserveOverrides, let overrides = activeThemeOverrides {
      nextTheme = overrides.apply(to: base, applyColorScheme: false)
    } else {
      activeThemeOverrides = nil
      nextTheme = base
    }
    host.setTheme(nextTheme)
    host.invalidateAllSubtrees()
    _ = try await commitAndRender(recordTrace: false)
    return .object([
      "mode": .string(scheme == .dark ? "dark" : "light"),
      "applied": .bool(true),
    ])
  }

  internal func handleWindowResize(_ args: [String: JSONValue]) async throws -> JSONValue {
    let rawW = try Self.requiredClampedResizeDim(args, key: "width")
    let rawH = try Self.requiredClampedResizeDim(args, key: "height")
    try await host.dispatch(.resize(width: Float(rawW), height: Float(rawH)), at: nil)
    if await host.hasAttachedWindowSurface {
      let pixelW = max(1, Int((Double(rawW) * Double(host.scale)).rounded()))
      let pixelH = max(1, Int((Double(rawH) * Double(host.scale)).rounded()))
      try? await host.resizeWindowSurface(width: pixelW, height: pixelH)
    }
    _ = try await commitAndRender(recordTrace: false)
    return .object([
      "width": .int(Int64(rawW)),
      "height": .int(Int64(rawH)),
    ])
  }

  internal func handleSceneList() -> JSONValue {
    let scenes = sceneController?.listScenes() ?? []
    let activeID = scenes.first(where: \.isActive)?.id
    return .object([
      "activeScene": activeID.map { .string($0) } ?? .null,
      "scenes": .array(scenes.map { $0.toJSON() }),
    ])
  }

  internal func handleSceneSwitch(_ args: [String: JSONValue]) async throws -> JSONValue {
    let rawID = args["id"] ?? args["scene"] ?? args["name"]
    guard let sceneID = rawID?.stringValue, !sceneID.isEmpty else {
      throw JSONRPCError.makeInvalidParams("Parameter 'id' must be a non-empty string")
    }
    let switched = sceneController?.switchScene(sceneID) ?? false
    if switched {
      _ = try await commitAndRender(recordTrace: false)
    }
    let activeID = sceneController?.listScenes().first(where: \.isActive)?.id
    return .object([
      "switched": .bool(switched),
      "id": .string(sceneID),
      "activeScene": activeID.map { .string($0) } ?? .null,
    ])
  }

  private static func extractPatchObject(
    from args: [String: JSONValue]
  ) throws -> [String: JSONValue] {
    let rawPatch = args["patch"].flatMap { $0.isNull ? nil : $0 }
    let rawJSON = args["json"].flatMap { $0.isNull ? nil : $0 }
    guard (rawPatch != nil) != (rawJSON != nil) else {
      throw JSONRPCError.makeInvalidParams(
        "Specify exactly one of 'patch' (JSON object) or 'json' (JSON string)"
      )
    }
    if let rawPatch {
      guard case .object(let dict) = rawPatch else {
        throw JSONRPCError.makeInvalidParams("Parameter 'patch' must be a JSON object")
      }
      return dict
    }
    guard let text = rawJSON?.stringValue else {
      throw JSONRPCError.makeInvalidParams("Parameter 'json' must be a JSON string")
    }
    let parsed: JSONValue
    do {
      parsed = try JSONValue.parse(text)
    } catch {
      throw JSONRPCError.makeInvalidParams("Malformed token patch JSON: \(error)")
    }
    guard case .object(let dict) = parsed else {
      throw JSONRPCError.makeInvalidParams("Token patch JSON root must be an object")
    }
    return dict
  }

  private static func requiredClampedResizeDim(
    _ args: [String: JSONValue],
    key: String
  ) throws -> Int {
    guard let value = args[key]?.doubleValue, value.isFinite else {
      throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be a finite number")
    }
    let clamped = min(max(value, 64.0), 8_192.0)
    return Int(clamped.rounded())
  }
}
