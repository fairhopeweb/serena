internal import SerenaCore
internal import SerenaHostSPI
public import SerenaRender
internal import SerenaRuntime

// MARK: - Window Chrome & Resizability Enums

/// Declarative desktop window titlebar presentation style for `.windowStyle(_:)`.
@frozen
public enum WindowStyle: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case titleBar = 1
  case hiddenTitleBar = 2
}

/// Declarative desktop window toolbar presentation style for `.windowToolbarStyle(_:)`.
@frozen
public enum WindowToolbarStyle: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case unified = 1
  case unifiedCompact = 2
}

/// Declarative desktop window resizability mode for `.windowResizability(_:)`.
@frozen
public enum WindowResizability: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case contentSize = 1
  case contentMinSize = 2
}

// MARK: - Built-In Primitive Scenes

/// Single-instance desktop window scene opened on launch (or on-demand via `openWindow(id:)`).
public struct Window<Content: View>: PrimitiveScene, SceneLowerable {
  public let title: String
  public let id: String
  public let width: Int
  public let height: Int
  public let autoOpen: Bool
  internal let provenance: SourceProvenance
  internal let content: @AppActor () -> Content

  public init(
    _ title: String,
    id: String = "main",
    width: Int = 1280,
    height: Int = 800,
    autoOpen: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) {
    self.title = title
    self.id = id
    self.width = max(width, 1)
    self.height = max(height, 1)
    self.autoOpen = autoOpen
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
  }

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    catalog.windows.append(descriptor(in: context))
  }

  internal func descriptor(
    in context: SceneEnvironmentContext, isSettings: Bool = false
  ) -> WindowSceneDescriptor {
    let builder = content
    return WindowSceneDescriptor(
      id: id,
      title: title,
      width: context.defaultWidth ?? width,
      height: context.defaultHeight ?? height,
      minSize: context.minSize,
      maxSize: context.maxSize,
      resizable: context.resolvedResizable,
      resizability: context.windowResizability ?? .automatic,
      drawsWhileInactive: context.drawsWhileInactive,
      titlebarStyle: context.resolvedTitlebarStyle,
      decorations: context.decorations ?? true,
      transparent: context.transparent ?? false,
      behindWindowMaterial: context.behindWindowMaterial ?? .none,
      backdropMask: context.backdropMask,
      themeResolver: context.themeResolver,
      autoOpenOnLaunch: context.autoOpenOnLaunch ?? autoOpen,
      isGroup: false,
      presentMode: context.presentMode ?? .fifo,
      explicitTheme: context.explicitTheme,
      colorScheme: context.colorScheme,
      themePreference: context.themePreference,
      provenance: provenance,
      overlaySpec: context.overlaySpec,
      contentSizing: context.contentSizing ?? .none,
      initiallyVisible: context.initiallyVisible ?? true,
      isSettings: isSettings,
      chrome: context.chrome,
      frameAutosaveName: context.frameAutosaveName,
      makeRoot: { AnyView(builder()) },
      applyEnvironment: context.makeApplyEnvironment()
    )
  }
}

/// Reusable desktop window group scene supporting multi-window launches and typed
/// `@Environment(\.openWindow)` payload spawning (`WindowGroup(id:for:)`).
public struct WindowGroup<Content: View>: PrimitiveScene, SceneLowerable {
  public let title: String
  public let id: String
  public let width: Int
  public let height: Int
  public let autoOpen: Bool
  internal let provenance: SourceProvenance
  internal let content: (@AppActor () -> Content)?
  internal let valueTypeID: ObjectIdentifier?
  internal let parameterizedContent: (@AppActor (any Sendable) -> AnyView?)?

  public init(
    _ title: String = "Serena",
    id: String = "main",
    width: Int = 1280,
    height: Int = 800,
    autoOpen: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) {
    self.title = title
    self.id = id
    self.width = max(width, 1)
    self.height = max(height, 1)
    self.autoOpen = autoOpen
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
    self.valueTypeID = nil
    self.parameterizedContent = nil
  }

  /// Declares a parameterized on-demand window group opened via `openWindow(id:value:)`.
  public init<D: Hashable & Sendable>(
    id: String,
    for valueType: D.Type,
    width: Int = 1280,
    height: Int = 800,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor (D) -> Content
  ) {
    self.init(
      id,
      id: id,
      for: valueType,
      width: width,
      height: height,
      fileID: fileID,
      line: line,
      column: column,
      content: content
    )
  }

  /// Declares a titled parameterized on-demand window group opened via `openWindow(id:value:)`.
  public init<D: Hashable & Sendable>(
    _ title: String,
    id: String,
    for valueType: D.Type,
    width: Int = 1280,
    height: Int = 800,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor (D) -> Content
  ) {
    self.title = title
    self.id = id
    self.width = max(width, 1)
    self.height = max(height, 1)
    self.autoOpen = false
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = nil
    self.valueTypeID = ObjectIdentifier(valueType)
    self.parameterizedContent = { rawValue in
      guard let typed = rawValue as? D else { return nil }
      return AnyView(content(typed))
    }
  }

  /// Declares a type-keyed on-demand window group opened via `openWindow(value:)`.
  public init<D: Hashable & Sendable>(
    _ title: String = "Serena",
    for valueType: D.Type,
    width: Int = 1280,
    height: Int = 800,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor (D) -> Content
  ) {
    self.init(
      title,
      id: String(reflecting: valueType),
      for: valueType,
      width: width,
      height: height,
      fileID: fileID,
      line: line,
      column: column,
      content: content
    )
  }

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    let builder = content
    let effectiveAutoOpen =
      (parameterizedContent != nil) ? false : (context.autoOpenOnLaunch ?? autoOpen)
    let descriptor = WindowSceneDescriptor(
      id: id,
      title: title,
      width: context.defaultWidth ?? width,
      height: context.defaultHeight ?? height,
      minSize: context.minSize,
      maxSize: context.maxSize,
      resizable: context.resolvedResizable,
      resizability: context.windowResizability ?? .automatic,
      drawsWhileInactive: context.drawsWhileInactive,
      titlebarStyle: context.resolvedTitlebarStyle,
      decorations: context.decorations ?? true,
      transparent: context.transparent ?? false,
      behindWindowMaterial: context.behindWindowMaterial ?? .none,
      backdropMask: context.backdropMask,
      themeResolver: context.themeResolver,
      autoOpenOnLaunch: effectiveAutoOpen,
      isGroup: true,
      presentMode: context.presentMode ?? .fifo,
      explicitTheme: context.explicitTheme,
      colorScheme: context.colorScheme,
      themePreference: context.themePreference,
      provenance: provenance,
      overlaySpec: context.overlaySpec,
      contentSizing: context.contentSizing ?? .none,
      initiallyVisible: context.initiallyVisible ?? true,
      chrome: context.chrome,
      frameAutosaveName: context.frameAutosaveName,
      valueTypeID: valueTypeID,
      makeRoot: { builder.map { AnyView($0()) } ?? AnyView(EmptyView()) },
      makeRootForValue: parameterizedContent,
      applyEnvironment: context.makeApplyEnvironment()
    )
    catalog.windows.append(descriptor)
  }
}

/// Named preview, catalog, or verification scene selectable by name.
public struct NamedScene<Content: View>: PrimitiveScene, SceneLowerable {
  public let name: String
  public let description: String
  internal let provenance: SourceProvenance
  internal let content: @AppActor () -> Content

  public init(
    _ name: String,
    description: String = "",
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) {
    self.name = name
    self.description = description
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
  }

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    let builder = content
    let descriptor = NamedSceneDescriptor(
      name: name,
      themeResolver: context.themeResolver,
      description: description,
      width: context.defaultWidth,
      height: context.defaultHeight,
      presentMode: context.presentMode ?? .fifo,
      explicitTheme: context.explicitTheme,
      colorScheme: context.colorScheme,
      themePreference: context.themePreference,
      provenance: provenance,
      makeRoot: { AnyView(builder()) },
      applyEnvironment: context.makeApplyEnvironment()
    )
    catalog.namedScenes.append(descriptor)
  }
}

// MARK: - Scene Modifiers

internal struct DefaultSizeScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let width: Int
  let height: Int

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.defaultWidth = max(width, 1)
    next.defaultHeight = max(height, 1)
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct InactivePointerScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let enabled: Bool

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.drawsWhileInactive = enabled
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct WindowStyleScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let style: WindowStyle

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.windowStyle = style
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct WindowToolbarStyleScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let style: WindowToolbarStyle

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.windowToolbarStyle = style
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct WindowResizabilityScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let resizability: WindowResizability

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.windowResizability = resizability
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct WindowMinSizeScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let minSize: SIMD2<Float>

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.minSize = minSize
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct WindowMaxSizeScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let maxSize: SIMD2<Float>

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.maxSize = maxSize
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct WindowAutoOpenScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let autoOpen: Bool

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.autoOpenOnLaunch = autoOpen
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct PreferredThemeScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let theme: Theme

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.explicitTheme = theme
    next.colorScheme = nil
    next.themePreference = .theme(theme)
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct PreferredColorSchemeScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let scheme: ColorScheme

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.explicitTheme = nil
    next.colorScheme = scheme
    next.themePreference = .colorScheme(scheme)
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct PresentModeScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let mode: SurfacePresentMode

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.presentMode = mode
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct EnvironmentModifierScene<Content: Scene, Value: Sendable>:
  PrimitiveScene, SceneLowerable
{
  let content: Content
  let keyPath: any WritableKeyPath<EnvironmentValues, Value> & Sendable
  let value: Value

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    let kp = keyPath
    let val = value
    next.environmentMutations.append { env in
      env[keyPath: kp] = val
    }
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

extension Scene {
  /// Sets default logical window dimensions for all scenes in this subtree.
  public func defaultSize(width: Int, height: Int) -> some Scene {
    DefaultSizeScene(content: self, width: width, height: height)
  }

  /// Keeps receiving pointer motion over inactive windows on macOS.
  public func drawsWhileInactive(_ enabled: Bool = true) -> some Scene {
    InactivePointerScene(content: self, enabled: enabled)
  }

  /// Configures desktop window titlebar presentation style for scenes in this subtree.
  public func windowStyle(_ style: WindowStyle) -> some Scene {
    WindowStyleScene(content: self, style: style)
  }

  /// Configures desktop window toolbar presentation style for scenes in this subtree.
  public func windowToolbarStyle(_ style: WindowToolbarStyle) -> some Scene {
    WindowToolbarStyleScene(content: self, style: style)
  }

  /// Configures desktop window resizability behavior for scenes in this subtree.
  public func windowResizability(_ resizability: WindowResizability) -> some Scene {
    WindowResizabilityScene(content: self, resizability: resizability)
  }

  /// Sets minimum logical window dimensions (in points) for scenes in this subtree.
  public func windowMinSize(width: Float, height: Float) -> some Scene {
    let safeW = width.isFinite ? max(width, 0.0) : 0.0
    let safeH = height.isFinite ? max(height, 0.0) : 0.0
    return WindowMinSizeScene(content: self, minSize: SIMD2(safeW, safeH))
  }

  /// Sets maximum logical window dimensions (in points) for scenes in this subtree.
  public func windowMaxSize(width: Float, height: Float) -> some Scene {
    let safeW = width.isFinite ? max(width, 0.0) : 0.0
    let safeH = height.isFinite ? max(height, 0.0) : 0.0
    return WindowMaxSizeScene(content: self, maxSize: SIMD2(safeW, safeH))
  }

  /// Controls whether scenes in this subtree open automatically on application launch.
  public func windowAutoOpen(_ autoOpen: Bool) -> some Scene {
    WindowAutoOpenScene(content: self, autoOpen: autoOpen)
  }

  /// Sets the preferred initial `Theme` for all scenes in this subtree.
  public func preferredTheme(_ theme: Theme) -> some Scene {
    PreferredThemeScene(content: self, theme: theme)
  }

  /// Sets the preferred initial `ColorScheme` for all scenes in this subtree.
  public func preferredColorScheme(_ scheme: ColorScheme) -> some Scene {
    PreferredColorSchemeScene(content: self, scheme: scheme)
  }

  /// Sets the swapchain `SurfacePresentMode` for all scenes in this subtree.
  public func presentMode(_ mode: SurfacePresentMode) -> some Scene {
    PresentModeScene(content: self, mode: mode)
  }

  /// Injects a scoped `EnvironmentValues` override into every window and named scene in this
  /// subtree. Outer modifiers apply before inner modifiers so inner overrides win cleanly.
  public func environment<Value: Sendable>(
    _ keyPath: any WritableKeyPath<EnvironmentValues, Value> & Sendable,
    _ value: Value
  ) -> some Scene {
    EnvironmentModifierScene(content: self, keyPath: keyPath, value: value)
  }
}
