public import SerenaCore
public import SerenaGPU
internal import SerenaRuntime

// MARK: - Built-In Primitive Scenes

/// Single-instance desktop window scene opened on launch.
public struct Window<Content: View>: PrimitiveScene, SceneLowerable {
  public let title: String
  public let id: String
  public let width: Int
  public let height: Int
  public let provenance: SourceProvenance
  internal let content: @AppActor () -> Content

  public init(
    _ title: String,
    id: String = "main",
    width: Int = 1280,
    height: Int = 800,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) {
    self.title = title
    self.id = id
    self.width = max(width, 1)
    self.height = max(height, 1)
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
  }

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    let builder = content
    let descriptor = WindowSceneDescriptor(
      id: id,
      title: title,
      width: context.defaultWidth ?? width,
      height: context.defaultHeight ?? height,
      isGroup: false,
      presentMode: context.presentMode ?? .fifo,
      explicitTheme: context.explicitTheme,
      colorScheme: context.colorScheme,
      themePreference: context.themePreference,
      provenance: provenance,
      makeRoot: { AnyView(builder()) },
      applyEnvironment: context.makeApplyEnvironment()
    )
    catalog.windows.append(descriptor)
  }
}

/// Reusable desktop window group scene supporting multi-window launches.
public struct WindowGroup<Content: View>: PrimitiveScene, SceneLowerable {
  public let title: String
  public let id: String
  public let width: Int
  public let height: Int
  public let provenance: SourceProvenance
  internal let content: @AppActor () -> Content

  public init(
    _ title: String = "Serena",
    id: String = "main",
    width: Int = 1280,
    height: Int = 800,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) {
    self.title = title
    self.id = id
    self.width = max(width, 1)
    self.height = max(height, 1)
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
  }

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    let builder = content
    let descriptor = WindowSceneDescriptor(
      id: id,
      title: title,
      width: context.defaultWidth ?? width,
      height: context.defaultHeight ?? height,
      isGroup: true,
      presentMode: context.presentMode ?? .fifo,
      explicitTheme: context.explicitTheme,
      colorScheme: context.colorScheme,
      themePreference: context.themePreference,
      provenance: provenance,
      makeRoot: { AnyView(builder()) },
      applyEnvironment: context.makeApplyEnvironment()
    )
    catalog.windows.append(descriptor)
  }
}

/// Named preview, catalog, or verification scene selectable by name.
public struct NamedScene<Content: View>: PrimitiveScene, SceneLowerable {
  public let name: String
  public let description: String
  public let provenance: SourceProvenance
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
