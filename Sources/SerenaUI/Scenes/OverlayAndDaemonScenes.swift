internal import SerenaCore
public import SerenaHostSPI
internal import SerenaRender
internal import SerenaRuntime

/// Resolved descriptor for a `MenuBarExtra` system tray scene declared in an `App`.
public struct MenuBarExtraDescriptor: Sendable {
  public let id: String
  public let title: String
  public let symbolName: String?
  public let iconRGBA: [UInt8]?
  public let iconWidth: Int
  public let iconHeight: Int
  public let tooltip: String?
  public let menuItems: [SystemTrayMenuItem]
  public let panelID: String?
  public let onClick: (@Sendable () -> Void)?
  public let onMenuItemSelected: (@Sendable (String) -> Void)?
  internal let provenance: SourceProvenance

  internal init(
    id: String,
    title: String,
    symbolName: String? = nil,
    iconRGBA: [UInt8]? = nil,
    iconWidth: Int = 0,
    iconHeight: Int = 0,
    tooltip: String? = nil,
    menuItems: [SystemTrayMenuItem] = [],
    panelID: String? = nil,
    onClick: (@Sendable () -> Void)? = nil,
    onMenuItemSelected: (@Sendable (String) -> Void)? = nil,
    provenance: SourceProvenance = SourceProvenance()
  ) {
    self.id = id.isEmpty ? "menubar" : id
    self.title = title
    self.symbolName = symbolName
    self.iconRGBA = iconRGBA
    self.iconWidth = iconWidth
    self.iconHeight = iconHeight
    self.tooltip = tooltip
    self.menuItems = menuItems
    self.panelID = panelID
    self.onClick = onClick
    self.onMenuItemSelected = onMenuItemSelected
    self.provenance = provenance
  }

  package func makeTrayItemSpec() -> SystemTrayItemSpec {
    SystemTrayItemSpec(
      id: id,
      title: title,
      symbolName: symbolName,
      iconRGBA: iconRGBA,
      iconWidth: iconWidth,
      iconHeight: iconHeight,
      tooltip: tooltip,
      menuItems: menuItems
    )
  }
}

/// Non-activating translucent floating panel scene supporting transparent swapchains, behind-window
/// native materials, regional click-through, content-driven auto-resize, and prewarmed instant
/// summon (`initiallyVisible: false`).
public struct OverlayPanel<Content: View>: PrimitiveScene, SceneLowerable {
  public let title: String
  public let id: String
  public let width: Int
  public let height: Int
  public let overlaySpec: OverlaySpec
  public let behindWindowMaterial: BehindWindowMaterial
  public let contentSizing: ContentSizing
  public let initiallyVisible: Bool
  public let transparent: Bool
  public internal(set) var ownership: OverlayOwnership?
  public internal(set) var onResignKey: (@AppActor () -> Void)?
  internal let provenance: SourceProvenance
  internal let content: @AppActor () -> Content

  public init(
    _ title: String = "",
    id: String,
    width: Int = 680,
    height: Int = 420,
    overlaySpec: OverlaySpec = .commandPalette,
    behindWindowMaterial: BehindWindowMaterial? = nil,
    contentSizing: ContentSizing = .none,
    initiallyVisible: Bool = false,
    transparent: Bool = true,
    ownerWindowID: String? = nil,
    onResignKey: (@AppActor () -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) {
    self.title = title
    self.id = id.isEmpty ? "overlay-panel" : id
    self.width = max(width, 1)
    self.height = max(height, 1)
    var resolvedSpec = overlaySpec
    if let mat = behindWindowMaterial {
      resolvedSpec.behindWindowMaterial = mat
    }
    self.overlaySpec = resolvedSpec
    self.behindWindowMaterial = resolvedSpec.behindWindowMaterial
    self.contentSizing = contentSizing
    self.initiallyVisible = initiallyVisible
    self.transparent = transparent
    self.ownership = ownerWindowID.map { .independent(ownerWindowID: $0) }
    self.onResignKey = onResignKey
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
  }

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    let builder = content
    var spec = context.overlaySpec ?? overlaySpec
    if let ctxMat = context.behindWindowMaterial {
      spec.behindWindowMaterial = ctxMat
    }
    if let ctxRadius = context.behindWindowCornerRadius {
      spec.cornerRadius = ctxRadius
    }
    let descriptor = WindowSceneDescriptor(
      id: id,
      title: title,
      width: context.defaultWidth ?? width,
      height: context.defaultHeight ?? height,
      minSize: context.minSize,
      maxSize: context.maxSize,
      resizable: false,
      resizability: context.windowResizability ?? .contentSize,
      drawsWhileInactive: context.drawsWhileInactive,
      titlebarStyle: .hiddenTitleBar,
      decorations: false,
      transparent: context.transparent ?? transparent,
      backdropMask: context.backdropMask,
      themeResolver: context.themeResolver,
      autoOpenOnLaunch: context.autoOpenOnLaunch ?? true,
      isGroup: false,
      presentMode: context.presentMode ?? .fifo,
      explicitTheme: context.explicitTheme,
      colorScheme: context.colorScheme,
      themePreference: context.themePreference,
      provenance: provenance,
      overlaySpec: spec,
      contentSizing: context.contentSizing ?? contentSizing,
      initiallyVisible: context.initiallyVisible ?? initiallyVisible,
      isOverlayPanel: true,
      chrome: context.chrome,
      ownership: ownership,
      onResignKey: onResignKey,
      frameAutosaveName: context.frameAutosaveName,
      makeRoot: { AnyView(builder()) },
      applyEnvironment: context.makeApplyEnvironment()
    )
    catalog.windows.append(descriptor)
  }
}

/// Cross-platform status-bar / system-tray scene keeping daemon applications alive with zero
/// visible windows and optionally toggling an attached popover/panel on tray click.
public struct MenuBarExtra<Content: View>: PrimitiveScene, SceneLowerable {
  public let id: String
  public let title: String
  public let symbolName: String?
  public let tooltip: String?
  public let menuItems: [SystemTrayMenuItem]
  public let panelID: String?
  public let panelWidth: Int
  public let panelHeight: Int
  public let onClick: (@Sendable () -> Void)?
  public let onMenuItemSelected: (@Sendable (String) -> Void)?
  internal let provenance: SourceProvenance
  internal let content: (@AppActor () -> Content)?

  /// Declares a `MenuBarExtra` whose click toggles an inline prewarmed `OverlayPanel`.
  public init(
    _ title: String,
    id: String = "menubar",
    systemImage: String? = nil,
    tooltip: String? = nil,
    width: Int = 340,
    height: Int = 420,
    menuItems: [SystemTrayMenuItem] = [],
    onClick: (@Sendable () -> Void)? = nil,
    onMenuItemSelected: (@Sendable (String) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) {
    let resolvedID = id.isEmpty ? "menubar" : id
    self.id = resolvedID
    self.title = title
    self.symbolName = systemImage
    self.tooltip = tooltip
    self.menuItems = menuItems
    self.panelID = "\(resolvedID).panel"
    self.panelWidth = max(width, 1)
    self.panelHeight = max(height, 1)
    self.onClick = onClick
    self.onMenuItemSelected = onMenuItemSelected
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
  }

  /// Declares a menu-only or panel-linked `MenuBarExtra` with no inline popover view.
  public init(
    _ title: String,
    id: String = "menubar",
    systemImage: String? = nil,
    tooltip: String? = nil,
    menuItems: [SystemTrayMenuItem] = [],
    panelID: String? = nil,
    onClick: (@Sendable () -> Void)? = nil,
    onMenuItemSelected: (@Sendable (String) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) where Content == EmptyView {
    self.id = id.isEmpty ? "menubar" : id
    self.title = title
    self.symbolName = systemImage
    self.tooltip = tooltip
    self.menuItems = menuItems
    self.panelID = panelID
    self.panelWidth = 340
    self.panelHeight = 420
    self.onClick = onClick
    self.onMenuItemSelected = onMenuItemSelected
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = nil
  }

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    let descriptor = MenuBarExtraDescriptor(
      id: id,
      title: title,
      symbolName: symbolName,
      tooltip: tooltip,
      menuItems: menuItems,
      panelID: panelID,
      onClick: onClick,
      onMenuItemSelected: onMenuItemSelected,
      provenance: provenance
    )
    catalog.menuBarExtras.append(descriptor)
    if let builder = content, let pairedPanelID = panelID {
      let panel = OverlayPanel(
        title,
        id: pairedPanelID,
        width: context.defaultWidth ?? panelWidth,
        height: context.defaultHeight ?? panelHeight,
        overlaySpec: OverlaySpec(
          layer: .overlay,
          anchors: [],
          exclusiveZone: 0,
          nonActivating: true,
          passThroughPointer: false,
          cornerRadius: 12.0,
          behindWindowMaterial: .popover,
          windowLevel: .floating,
          canBecomeKey: true
        ),
        contentSizing: context.contentSizing ?? .none,
        initiallyVisible: false,
        transparent: true,
        content: builder
      )
      panel.collectScenes(into: &catalog, context: context)
    }
  }
}

// MARK: - Daemon, Overlay, & Content Sizing Scene Modifiers

internal struct DaemonModeScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let enabled: Bool

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    if enabled {
      catalog.isDaemonMode = true
    }
    var next = context
    next.daemonMode = enabled
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct ContentSizingScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let sizing: ContentSizing

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.contentSizing = sizing
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct BehindWindowMaterialScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let material: BehindWindowMaterial
  let mask: BackdropMask?
  let cornerRadius: Float

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.behindWindowMaterial = material
    next.backdropMask = mask
    next.behindWindowCornerRadius = cornerRadius
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct OverlaySpecScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let spec: OverlaySpec

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.overlaySpec = spec
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct InitiallyVisibleScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let visible: Bool

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.initiallyVisible = visible
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

extension Scene {
  /// Keeps the application running in zero-CPU windowless daemon mode when all visible windows
  /// close or hide, waiting for tray clicks, global shortcuts, or explicit shutdown.
  public func daemonMode(_ enabled: Bool = true) -> some Scene {
    DaemonModeScene(content: self, enabled: enabled)
  }

  /// Configures automatic content-driven window sizing after layout commits.
  public func contentSizing(_ sizing: ContentSizing) -> some Scene {
    ContentSizingScene(content: self, sizing: sizing)
  }

  /// Configures native behind-window blur / glass material for transparent scenes in this subtree.
  public func behindWindowMaterial(
    _ material: BehindWindowMaterial,
    cornerRadius: Float = 12.0,
    mask: BackdropMask? = nil
  ) -> some Scene {
    let safeRadius = cornerRadius.isFinite ? max(cornerRadius, 0.0) : 0.0
    return BehindWindowMaterialScene(
      content: self, material: material, mask: mask, cornerRadius: safeRadius)
  }

  /// Overrides the floating `OverlaySpec` for panels in this subtree.
  public func overlaySpec(_ spec: OverlaySpec) -> some Scene {
    OverlaySpecScene(content: self, spec: spec)
  }

  /// Controls initial window/panel visibility at launch (set `false` for prewarmed instant summon).
  public func initiallyVisible(_ visible: Bool) -> some Scene {
    InitiallyVisibleScene(content: self, visible: visible)
  }
}
