public import SerenaCore
public import SerenaHostSPI
public import SerenaRender
public import SerenaRuntime

/// Declarative entry point for a Serena desktop application.
///
/// Conforming types are isolated to `@AppActor` so stored `@Observable` models initialize on
/// `@AppActor` with zero boilerplate, while inheriting a synchronous OS Thread-0 `main()` entry
/// point from the protocol extension.
@AppActor
public protocol App: SendableMetatype {
  associatedtype Body: Scene

  init()

  /// Optional explicit application metadata overriding packaged `serena-metadata.json` and
  /// workspace `serena.json` discovery. Defaults to `nil`.
  var metadata: AppMetadata? { get }

  @SceneBuilder
  var body: Body { get }
}

extension App {
  /// Default `nil` metadata delegating startup discovery to `AppMetadata.resolveDefault()`.
  public var metadata: AppMetadata? { nil }
}

/// Declarative application scene protocol evaluated on `@AppActor`.
public protocol Scene: SendableMetatype {
  associatedtype Body: Scene

  @SceneBuilder
  @AppActor
  var body: Body { get }
}

extension Never: Scene {}

/// Marker protocol for built-in scenes that lower directly into `SceneCatalog` without a composite
/// `body` expansion.
public protocol PrimitiveScene: Scene where Body == Never {}

extension PrimitiveScene {
  @AppActor
  public var body: Never {
    fatalError("Primitive SerenaUI scenes do not evaluate `body`.")
  }
}

/// Result builder composing declarative scenes using Swift 6 parameter packs.
@resultBuilder
public enum SceneBuilder {
  public static func buildBlock() -> EmptyScene {
    EmptyScene()
  }

  public static func buildBlock<Content: Scene>(_ content: Content) -> Content {
    content
  }

  public static func buildBlock<First: Scene, Second: Scene, each Rest: Scene>(
    _ first: First,
    _ second: Second,
    _ rest: repeat each Rest
  ) -> TupleScene<First, Second, repeat each Rest> {
    TupleScene(first, second, repeat each rest)
  }

  public static func buildExpression<Content: Scene>(_ expression: Content) -> Content {
    expression
  }

  public static func buildOptional<Content: Scene>(
    _ component: Content?
  ) -> OptionalScene<Content> {
    OptionalScene(component)
  }

  public static func buildEither<First: Scene, Second: Scene>(
    first component: First
  ) -> ConditionalScene<First, Second> {
    .first(component)
  }

  public static func buildEither<First: Scene, Second: Scene>(
    second component: Second
  ) -> ConditionalScene<First, Second> {
    .second(component)
  }

  public static func buildLimitedAvailability<Content: Scene>(_ component: Content) -> Content {
    component
  }
}

// MARK: - Scene Lowering Context & Descriptors

/// Tracks whichever appearance modifier (`.preferredTheme` or `.preferredColorScheme`) was applied
/// closest to a leaf scene so inner modifiers override outer modifiers deterministically.
package enum SceneThemePreference: Sendable, Equatable {
  case theme(Theme)
  case colorScheme(ColorScheme)
}

/// Scoped modifier context propagated top-down (outer to inner) during static `Scene` lowering.
package struct SceneEnvironmentContext: Sendable {
  internal static let maxRecursionDepth = 32

  package var defaultWidth: Int?
  package var defaultHeight: Int?
  package var minSize: SIMD2<Float>? = nil
  package var maxSize: SIMD2<Float>? = nil
  package var drawsWhileInactive = false
  package var windowStyle: WindowStyle? = nil
  package var windowToolbarStyle: WindowToolbarStyle? = nil
  package var windowResizability: WindowResizability? = nil
  package var decorations: Bool? = nil
  package var transparent: Bool? = nil
  package var autoOpenOnLaunch: Bool? = nil
  package var chrome = WindowChrome()
  package var overlaySpec: OverlaySpec? = nil
  package var behindWindowMaterial: BehindWindowMaterial? = nil
  package var backdropMask: BackdropMask?
  package var themeResolver: (@Sendable (ColorScheme, Bool) -> Theme)?
  package var behindWindowCornerRadius: Float? = nil
  package var contentSizing: ContentSizing? = nil
  package var initiallyVisible: Bool? = nil
  package var daemonMode: Bool? = nil
  package var frameAutosaveName: String? = nil
  private var explicitThemeBox: ThemeBox?
  package var colorScheme: ColorScheme?
  private var preferredThemeBox: ThemeBox?
  private var preferredColorScheme: ColorScheme?
  package var presentMode: SurfacePresentMode?
  package var environmentMutations: [@Sendable (inout EnvironmentValues) -> Void]
  package var recursionDepth: Int

  package var resolvedTitlebarStyle: TitlebarStyle {
    if let style = windowStyle {
      switch style {
      case .hiddenTitleBar:
        return .hiddenTitleBar
      case .titleBar:
        return (windowToolbarStyle == .unified || windowToolbarStyle == .unifiedCompact)
          ? .unified : .standard
      case .automatic:
        break
      }
    }
    return (windowToolbarStyle == .unified || windowToolbarStyle == .unifiedCompact)
      ? .unified : .standard
  }

  package var resolvedResizable: Bool {
    windowResizability != .contentSize
  }

  package var explicitTheme: Theme? {
    get { explicitThemeBox?.value }
    set { explicitThemeBox = newValue.map(ThemeBox.init) }
  }

  package var themePreference: SceneThemePreference? {
    get {
      if let box = preferredThemeBox {
        return .theme(box.value)
      }
      if let scheme = preferredColorScheme {
        return .colorScheme(scheme)
      }
      return nil
    }
    set {
      switch newValue {
      case .theme(let theme):
        preferredThemeBox = ThemeBox(theme)
        preferredColorScheme = nil
      case .colorScheme(let scheme):
        preferredThemeBox = nil
        preferredColorScheme = scheme
      case nil:
        preferredThemeBox = nil
        preferredColorScheme = nil
      }
    }
  }

  package init(
    defaultWidth: Int? = nil,
    defaultHeight: Int? = nil,
    explicitTheme: Theme? = nil,
    colorScheme: ColorScheme? = nil,
    themePreference: SceneThemePreference? = nil,
    presentMode: SurfacePresentMode? = nil,
    environmentMutations: [@Sendable (inout EnvironmentValues) -> Void] = [],
    recursionDepth: Int = 0
  ) {
    self.defaultWidth = defaultWidth
    self.defaultHeight = defaultHeight
    self.explicitThemeBox = explicitTheme.map(ThemeBox.init)
    self.colorScheme = colorScheme
    switch themePreference {
    case .theme(let theme):
      self.preferredThemeBox = ThemeBox(theme)
      self.preferredColorScheme = nil
    case .colorScheme(let scheme):
      self.preferredThemeBox = nil
      self.preferredColorScheme = scheme
    case nil:
      self.preferredThemeBox = nil
      self.preferredColorScheme = nil
    }
    self.presentMode = presentMode
    self.environmentMutations = environmentMutations
    self.recursionDepth = recursionDepth
  }

  package func makeApplyEnvironment() -> @Sendable (inout EnvironmentValues) -> Void {
    let mutations = environmentMutations
    guard !mutations.isEmpty else {
      return { _ in }
    }
    return { env in
      for mutation in mutations {
        mutation(&env)
      }
    }
  }
}

/// Static-dispatch protocol implemented by built-in scenes and scene modifiers so `AppSceneCatalog`
/// collects descriptors without runtime reflection.
package protocol SceneLowerable {
  @AppActor
  func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext)
}

/// Resolved descriptor for a `Window` or `WindowGroup` scene declared in an `App`.
public struct WindowSceneDescriptor: Sendable {
  public let id: String
  public let title: String
  public let width: Int
  public let height: Int
  public let minSize: SIMD2<Float>?
  public let maxSize: SIMD2<Float>?
  public let resizable: Bool
  public let resizability: WindowResizability
  public let drawsWhileInactive: Bool
  public let titlebarStyle: TitlebarStyle
  public let decorations: Bool
  public let transparent: Bool
  public let behindWindowMaterial: BehindWindowMaterial
  public let backdropMask: BackdropMask?
  package let themeResolver: (@Sendable (ColorScheme, Bool) -> Theme)?
  public let autoOpenOnLaunch: Bool
  public let isGroup: Bool
  public let presentMode: SurfacePresentMode
  public let explicitTheme: Theme?
  public let colorScheme: ColorScheme?
  package let provenance: SourceProvenance
  public let overlaySpec: OverlaySpec?
  public let contentSizing: ContentSizing
  public let initiallyVisible: Bool
  public let isOverlayPanel: Bool
  public let isSettings: Bool
  package let chrome: WindowChrome
  public let ownership: OverlayOwnership?
  public let onResignKey: (@AppActor () -> Void)?
  public let frameAutosaveName: String?
  public let makeRoot: @AppActor () -> AnyView
  package let valueTypeID: ObjectIdentifier?
  package let makeRootForValue: (@AppActor (any Sendable) -> AnyView?)?
  package let applyEnvironment: @Sendable (inout EnvironmentValues) -> Void
  package let themePreference: SceneThemePreference?

  package init(
    id: String,
    title: String,
    width: Int,
    height: Int,
    minSize: SIMD2<Float>? = nil,
    maxSize: SIMD2<Float>? = nil,
    resizable: Bool = true,
    resizability: WindowResizability = .automatic,
    drawsWhileInactive: Bool = false,
    titlebarStyle: TitlebarStyle = .standard,
    decorations: Bool = true,
    transparent: Bool = false,
    behindWindowMaterial: BehindWindowMaterial = .none,
    backdropMask: BackdropMask? = nil,
    themeResolver: (@Sendable (ColorScheme, Bool) -> Theme)? = nil,
    autoOpenOnLaunch: Bool = true,
    isGroup: Bool,
    presentMode: SurfacePresentMode = .fifo,
    explicitTheme: Theme? = nil,
    colorScheme: ColorScheme? = nil,
    themePreference: SceneThemePreference? = nil,
    provenance: SourceProvenance = SourceProvenance(),
    overlaySpec: OverlaySpec? = nil,
    contentSizing: ContentSizing = .none,
    initiallyVisible: Bool = true,
    isOverlayPanel: Bool = false,
    isSettings: Bool = false,
    chrome: WindowChrome = .init(),
    ownership: OverlayOwnership? = nil,
    onResignKey: (@AppActor () -> Void)? = nil,
    frameAutosaveName: String? = nil,
    valueTypeID: ObjectIdentifier? = nil,
    makeRoot: @escaping @AppActor () -> AnyView,
    makeRootForValue: (@AppActor (any Sendable) -> AnyView?)? = nil,
    applyEnvironment: @escaping @Sendable (inout EnvironmentValues) -> Void = { _ in }
  ) {
    self.id = id
    self.title = title
    self.width = max(width, 1)
    self.height = max(height, 1)
    self.minSize = minSize
    self.maxSize = maxSize
    self.resizable = resizable
    self.resizability = resizability
    self.drawsWhileInactive = drawsWhileInactive
    let material = overlaySpec?.behindWindowMaterial ?? behindWindowMaterial
    self.titlebarStyle =
      material != .none && titlebarStyle == .standard ? .unified : titlebarStyle
    self.decorations = decorations
    self.behindWindowMaterial = material
    self.transparent = transparent || material != .none
    self.backdropMask = backdropMask
    self.themeResolver = themeResolver
    self.autoOpenOnLaunch = autoOpenOnLaunch
    self.isGroup = isGroup
    self.presentMode = presentMode
    self.explicitTheme = explicitTheme
    self.colorScheme = colorScheme
    self.themePreference = themePreference
    self.provenance = provenance
    self.overlaySpec = overlaySpec
    self.contentSizing = contentSizing
    self.initiallyVisible = initiallyVisible
    self.isOverlayPanel = isOverlayPanel
    self.isSettings = isSettings
    self.chrome = chrome
    self.ownership = ownership
    self.onResignKey = onResignKey
    self.frameAutosaveName = frameAutosaveName
    self.valueTypeID = valueTypeID
    self.makeRoot = makeRoot
    self.makeRootForValue = makeRootForValue
    self.applyEnvironment = applyEnvironment
  }

  /// Builds a portable `WindowConfig` forwarding every declared size, resizability, and chrome
  /// constraint from this descriptor.
  package func makeWindowConfig(visible: Bool = true) -> WindowConfig {
    let w = Float(min(max(width, 1), 16_384))
    let h = Float(min(max(height, 1), 16_384))
    let defaultMin = SIMD2<Float>(min(w, 160.0), min(h, 120.0))
    return WindowConfig(
      title: title,
      width: w,
      height: h,
      minSize: minSize ?? defaultMin,
      maxSize: maxSize,
      resizable: resizable,
      transparent: transparent,
      decorations: decorations,
      drawsWhileInactive: drawsWhileInactive,
      titlebarStyle: titlebarStyle,
      chrome: chrome,
      scaleFactor: 1.0,
      visible: visible && initiallyVisible
    )
  }

  /// Resolves the effective initial `Theme`, honoring whichever of `.preferredTheme` or
  /// `.preferredColorScheme` was applied innermost, or `fallback` when neither was set.
  public func resolvedTheme(fallback: Theme = .light, increaseContrast: Bool = false) -> Theme {
    let theme = preferredTheme(fallback: fallback)
    return themeResolver?(theme.colorScheme, increaseContrast) ?? theme
  }

  package func preferredTheme(fallback: Theme) -> Theme {
    switch themePreference {
    case .theme(let theme):
      return theme
    case .colorScheme(let scheme):
      return .preset(for: scheme)
    case nil:
      if let explicitTheme {
        return explicitTheme
      }
      if let colorScheme {
        return .preset(for: colorScheme)
      }
      return fallback
    }
  }
}

/// Resolved descriptor for a `NamedScene` declared in an `App`.
public struct NamedSceneDescriptor: Sendable {
  package let themeResolver: (@Sendable (ColorScheme, Bool) -> Theme)?
  public let name: String
  public let description: String
  public let width: Int?
  public let height: Int?
  public let presentMode: SurfacePresentMode
  public let explicitTheme: Theme?
  public let colorScheme: ColorScheme?
  package let provenance: SourceProvenance
  public let makeRoot: @AppActor () -> AnyView
  package let applyEnvironment: @Sendable (inout EnvironmentValues) -> Void
  package let themePreference: SceneThemePreference?

  package init(
    name: String,
    themeResolver: (@Sendable (ColorScheme, Bool) -> Theme)? = nil,
    description: String = "",
    width: Int? = nil,
    height: Int? = nil,
    presentMode: SurfacePresentMode = .fifo,
    explicitTheme: Theme? = nil,
    colorScheme: ColorScheme? = nil,
    themePreference: SceneThemePreference? = nil,
    provenance: SourceProvenance = SourceProvenance(),
    makeRoot: @escaping @AppActor () -> AnyView,
    applyEnvironment: @escaping @Sendable (inout EnvironmentValues) -> Void = { _ in }
  ) {
    self.name = name
    self.themeResolver = themeResolver
    self.description = description
    self.width = width.map { max($0, 1) }
    self.height = height.map { max($0, 1) }
    self.presentMode = presentMode
    self.explicitTheme = explicitTheme
    self.colorScheme = colorScheme
    self.themePreference = themePreference
    self.provenance = provenance
    self.makeRoot = makeRoot
    self.applyEnvironment = applyEnvironment
  }

  /// Resolves the effective initial `Theme`, honoring whichever of `.preferredTheme` or
  /// `.preferredColorScheme` was applied innermost, or `fallback` when neither was set.
  public func resolvedTheme(fallback: Theme = .light, increaseContrast: Bool = false) -> Theme {
    let theme = preferredTheme(fallback: fallback)
    return themeResolver?(theme.colorScheme, increaseContrast) ?? theme
  }

  private func preferredTheme(fallback: Theme) -> Theme {
    switch themePreference {
    case .theme(let theme):
      return theme
    case .colorScheme(let scheme):
      return .preset(for: scheme)
    case nil:
      if let explicitTheme {
        return explicitTheme
      }
      if let colorScheme {
        return .preset(for: colorScheme)
      }
      return fallback
    }
  }
}

/// Flattened catalog of windows, overlay panels, menu bar extras, and named scenes extracted from
/// a declarative `App`.
public struct SceneCatalog: Sendable {
  public var windows: [WindowSceneDescriptor]
  public var namedScenes: [NamedSceneDescriptor]
  public var menuBarExtras: [MenuBarExtraDescriptor]
  public var commandMenus: [CommandMenu]
  public var isDaemonMode: Bool
  public var keepAliveWhenAllWindowsClosed: Bool
  public var hasSettings: Bool { windows.contains(where: \.isSettings) }
  public var appMetadata: AppMetadata?

  public init(
    windows: [WindowSceneDescriptor] = [],
    namedScenes: [NamedSceneDescriptor] = [],
    menuBarExtras: [MenuBarExtraDescriptor] = [],
    commandMenus: [CommandMenu] = [],
    isDaemonMode: Bool = false,
    keepAliveWhenAllWindowsClosed: Bool = false,
    appMetadata: AppMetadata? = nil
  ) {
    self.windows = windows
    self.namedScenes = namedScenes
    self.menuBarExtras = menuBarExtras
    self.commandMenus = commandMenus
    self.isDaemonMode = isDaemonMode
    self.keepAliveWhenAllWindowsClosed = keepAliveWhenAllWindowsClosed
    self.appMetadata = appMetadata
  }

  public var isEmpty: Bool {
    windows.isEmpty && namedScenes.isEmpty && menuBarExtras.isEmpty && commandMenus.isEmpty
      && !isDaemonMode
  }
}

/// Static scene-graph resolver converting an `App` or `Scene` declaration into a `SceneCatalog`.
public enum AppSceneCatalog {
  @AppActor
  public static func resolve<A: App>(_ app: A) -> SceneCatalog {
    var catalog = resolve(scene: app.body)
    catalog.appMetadata = app.metadata
    return catalog
  }

  @AppActor
  public static func resolve<A: App>(_ appType: A.Type) -> SceneCatalog {
    let app = appType.init()
    return resolve(app)
  }

  @AppActor
  package static func resolve<S: Scene>(scene: S) -> SceneCatalog {
    var catalog = SceneCatalog()
    collect(scene, into: &catalog, context: SceneEnvironmentContext())
    return catalog
  }

  @AppActor
  package static func collect<S: Scene>(
    _ scene: S,
    into catalog: inout SceneCatalog,
    context: SceneEnvironmentContext
  ) {
    if let lowerable = scene as? any SceneLowerable {
      lowerable.collectScenes(into: &catalog, context: context)
      return
    }
    guard context.recursionDepth < SceneEnvironmentContext.maxRecursionDepth else {
      return
    }
    var nextContext = context
    nextContext.recursionDepth += 1
    collect(scene.body, into: &catalog, context: nextContext)
  }
}
