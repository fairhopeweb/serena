public import SerenaCore
public import SerenaHostSPI
private import SerenaRuntime

private enum ReduceTransparencyKey: EnvironmentKey { static let defaultValue = false }
private enum IncreaseContrastKey: EnvironmentKey { static let defaultValue = false }
private enum VoiceOverEnabledKey: EnvironmentKey { static let defaultValue = false }
private enum SystemAccentColorKey: EnvironmentKey { static let defaultValue = Color.blue }
private enum SetBackdropKey: EnvironmentKey {
  static let defaultValue = SetBehindWindowMaterialAction { _, _ in }
}

/// Changes the current window's native background. The requested material is retained while
/// Reduce Transparency is active and is restored when the preference is turned off.
public struct SetBehindWindowMaterialAction: Sendable, Equatable {
  private final class Storage: Sendable {
    let apply: @Sendable (BehindWindowMaterial, BackdropMask?) -> Void
    init(_ apply: @escaping @Sendable (BehindWindowMaterial, BackdropMask?) -> Void) {
      self.apply = apply
    }
  }
  private let storage: Storage

  public init(_ apply: @escaping @Sendable (BehindWindowMaterial, BackdropMask?) -> Void) {
    self.storage = Storage(apply)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.storage === rhs.storage }

  public func callAsFunction(_ material: BehindWindowMaterial, mask: BackdropMask? = nil) {
    storage.apply(material, mask)
  }
}

/// Preserve explicit scene writes, even if they match the initial system preference.
package struct SceneDisplayOverrides: Sendable {
  package let refreshRate: Bool
  private let motion: Bool
  private let transparency: Bool
  private let contrast: Bool
  private let voiceOver: Bool
  private let accent: Bool

  internal init(_ keys: [EnvironmentKeyID] = []) {
    refreshRate = keys.contains(.custom(ObjectIdentifier(DisplayRefreshHzKey.self)))
    motion = keys.contains(.reducedMotion)
    transparency = keys.contains(.custom(ObjectIdentifier(ReduceTransparencyKey.self)))
    contrast = keys.contains(.custom(ObjectIdentifier(IncreaseContrastKey.self)))
    voiceOver = keys.contains(.custom(ObjectIdentifier(VoiceOverEnabledKey.self)))
    accent = keys.contains(.custom(ObjectIdentifier(SystemAccentColorKey.self)))
  }

  internal func effective(
    _ options: AccessibilityDisplayOptions, in environment: EnvironmentValues
  ) -> AccessibilityDisplayOptions {
    var result = options
    if motion { result.reducedMotion = environment.reducedMotion }
    if transparency { result.reduceTransparency = environment.reduceTransparency }
    if contrast { result.increaseContrast = environment.increaseContrast }
    if voiceOver { result.voiceOverEnabled = environment.voiceOverEnabled }
    if accent { result.systemAccentColor = environment.systemAccentColor }
    return result
  }
}

extension EnvironmentValues {
  package mutating func applyingDisplayOverrides(
    _ apply: (inout EnvironmentValues) -> Void
  ) -> SceneDisplayOverrides {
    SceneDisplayOverrides(mutateTrackingKeys(apply))
  }

  public var reduceTransparency: Bool {
    get { self[ReduceTransparencyKey.self] }
    set { self[ReduceTransparencyKey.self] = newValue }
  }

  public var increaseContrast: Bool {
    get { self[IncreaseContrastKey.self] }
    set { self[IncreaseContrastKey.self] = newValue }
  }

  /// Whether the system screen reader is enabled.
  public var voiceOverEnabled: Bool {
    get { self[VoiceOverEnabledKey.self] }
    set { self[VoiceOverEnabledKey.self] = newValue }
  }

  public var systemAccentColor: Color {
    get { self[SystemAccentColorKey.self] }
    set { self[SystemAccentColorKey.self] = newValue }
  }

  public var setBehindWindowMaterial: SetBehindWindowMaterialAction {
    get { self[SetBackdropKey.self] }
    set { self[SetBackdropKey.self] = newValue }
  }

  package mutating func applyDisplayOptions(_ options: AccessibilityDisplayOptions) {
    reducedMotion = options.reducedMotion
    if reduceTransparency != options.reduceTransparency {
      reduceTransparency = options.reduceTransparency
    }
    if increaseContrast != options.increaseContrast { increaseContrast = options.increaseContrast }
    if voiceOverEnabled != options.voiceOverEnabled { voiceOverEnabled = options.voiceOverEnabled }
    if systemAccentColor != options.systemAccentColor {
      systemAccentColor = options.systemAccentColor
    }
  }
}

private struct ThemeResolverScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let resolver: @Sendable (ColorScheme, Bool) -> Theme

  @AppActor
  func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.themeResolver = resolver
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

extension Scene {
  /// Resolves the palette at launch and whenever appearance or Increase Contrast changes.
  public func themeResolver(
    _ resolve: @escaping @Sendable (ColorScheme, Bool) -> Theme
  ) -> some Scene {
    ThemeResolverScene(content: self, resolver: resolve)
  }
}
