public import SerenaHostSPI
internal import SerenaRuntime
private import Synchronization

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

// MARK: - Declarative Command Menu Bar Types

/// Single declarative command entry inside a `CommandMenu`.
public struct CommandMenuItem: Sendable {
  public let id: String
  public let explicitID: String?
  public let title: String
  public let keyEquivalent: String?
  internal var shortcutCode: KeyCode?
  public let modifiers: KeyModifiers
  public let isSeparator: Bool
  public let isEnabled: Bool
  public let isChecked: Bool
  public let children: [CommandMenuItem]
  public let action: (@Sendable () -> Void)?

  public init(
    _ title: String,
    id: String? = nil,
    shortcut: String? = nil,
    modifiers: KeyModifiers = [.meta],
    isEnabled: Bool = true,
    isChecked: Bool = false,
    action: @escaping @Sendable () -> Void
  ) {
    let trimmedExplicit = (id?.isEmpty == false) ? id : nil
    self.explicitID = trimmedExplicit
    self.id = trimmedExplicit ?? title
    self.title = title
    self.keyEquivalent = shortcut
    self.modifiers = shortcut == nil ? [] : modifiers
    self.isSeparator = false
    self.isEnabled = isEnabled
    self.isChecked = isChecked
    self.children = []
    self.action = action
  }

  private init(
    id: String,
    explicitID: String?,
    title: String,
    isSeparator: Bool,
    isEnabled: Bool,
    children: [CommandMenuItem]
  ) {
    self.id = id
    self.explicitID = explicitID
    self.title = title
    self.keyEquivalent = nil
    self.modifiers = []
    self.isSeparator = isSeparator
    self.isEnabled = isEnabled
    self.isChecked = false
    self.children = children
    self.action = nil
  }

  public static func separator(id: String = "") -> Self {
    Self(id: id, explicitID: nil, title: "", isSeparator: true, isEnabled: false, children: [])
  }

  public static func submenu(
    _ title: String,
    id: String? = nil,
    isEnabled: Bool = true,
    children: [CommandMenuItem]
  ) -> Self {
    let trimmedExplicit = (id?.isEmpty == false) ? id : nil
    return Self(
      id: trimmedExplicit ?? title,
      explicitID: trimmedExplicit,
      title: title,
      isSeparator: false,
      isEnabled: isEnabled,
      children: children
    )
  }

  public static func submenu(
    _ title: String,
    id: String? = nil,
    isEnabled: Bool = true,
    @CommandMenuBuilder children: () -> [CommandMenuItem]
  ) -> Self {
    submenu(title, id: id, isEnabled: isEnabled, children: children())
  }

  internal func lowerToNative(
    pathPrefix: String,
    usedIDs: inout Set<String>,
    handlers: inout [String: @Sendable () -> Void]
  ) -> NativeMenuItem {
    if isSeparator {
      return .separator(id: id)
    }
    let baseID = explicitID ?? "\(pathPrefix).\(title)"
    let effectiveID = Self.allocateUniqueID(baseID, used: &usedIDs)
    if let action, children.isEmpty {
      handlers[effectiveID] = action
    }
    let loweredChildren = children.map {
      $0.lowerToNative(pathPrefix: effectiveID, usedIDs: &usedIDs, handlers: &handlers)
    }
    return NativeMenuItem(
      id: effectiveID,
      title: title,
      keyEquivalent: keyEquivalent,
      shortcutCode: shortcutCode,
      modifiers: modifiers,
      isSeparator: false,
      isEnabled: isEnabled,
      isChecked: isChecked,
      children: loweredChildren
    )
  }

  internal static func allocateUniqueID(_ base: String, used: inout Set<String>) -> String {
    if used.insert(base).inserted { return base }
    var suffix = 2
    while true {
      let candidate = "\(base)#\(suffix)"
      if used.insert(candidate).inserted { return candidate }
      suffix += 1
    }
  }
}

/// Result builder composing `[CommandMenuItem]` entries inside a `CommandMenu`.
@resultBuilder
public enum CommandMenuBuilder {
  public static func buildBlock(_ components: [CommandMenuItem]...) -> [CommandMenuItem] {
    components.flatMap { $0 }
  }

  public static func buildExpression(_ item: CommandMenuItem) -> [CommandMenuItem] {
    [item]
  }

  public static func buildExpression(_ items: [CommandMenuItem]) -> [CommandMenuItem] {
    items
  }

  public static func buildOptional(_ component: [CommandMenuItem]?) -> [CommandMenuItem] {
    component ?? []
  }

  public static func buildEither(first component: [CommandMenuItem]) -> [CommandMenuItem] {
    component
  }

  public static func buildEither(second component: [CommandMenuItem]) -> [CommandMenuItem] {
    component
  }

  public static func buildArray(_ components: [[CommandMenuItem]]) -> [CommandMenuItem] {
    components.flatMap { $0 }
  }
}

/// Top-level native application menu bar section declared via `.commands(_:)`.
public struct CommandMenu: Sendable {
  public let id: String
  public let title: String
  public let items: [CommandMenuItem]

  public init(_ title: String, id: String? = nil, items: [CommandMenuItem]) {
    self.id = (id?.isEmpty == false) ? (id ?? title) : title
    self.title = title
    self.items = items
  }

  public init(
    _ title: String,
    id: String? = nil,
    @CommandMenuBuilder items: () -> [CommandMenuItem]
  ) {
    self.init(title, id: id, items: items())
  }

  /// Lowers a list of `CommandMenu` definitions into a `NativeMenuSpec` and action table.
  package static func lowerToNativeSpec(
    _ menus: [CommandMenu]
  ) -> (spec: NativeMenuSpec, handlers: [String: @Sendable () -> Void]) {
    var handlers: [String: @Sendable () -> Void] = [:]
    var usedIDs: Set<String> = []
    let topItems = menus.map { menu -> NativeMenuItem in
      let topID = CommandMenuItem.allocateUniqueID(menu.id, used: &usedIDs)
      let children = menu.items.map {
        $0.lowerToNative(pathPrefix: topID, usedIDs: &usedIDs, handlers: &handlers)
      }
      return NativeMenuItem.submenu(id: topID, title: menu.title, children: children)
    }
    return (NativeMenuSpec(items: topItems), handlers)
  }
}

/// Result builder composing top-level `[CommandMenu]` sections for `.commands { ... }`.
@resultBuilder
public enum CommandMenusBuilder {
  public static func buildBlock(_ components: [CommandMenu]...) -> [CommandMenu] {
    components.flatMap { $0 }
  }

  public static func buildExpression(_ menu: CommandMenu) -> [CommandMenu] {
    [menu]
  }

  public static func buildExpression(_ menus: [CommandMenu]) -> [CommandMenu] {
    menus
  }

  public static func buildOptional(_ component: [CommandMenu]?) -> [CommandMenu] {
    component ?? []
  }

  public static func buildEither(first component: [CommandMenu]) -> [CommandMenu] {
    component
  }

  public static func buildEither(second component: [CommandMenu]) -> [CommandMenu] {
    component
  }

  public static func buildArray(_ components: [[CommandMenu]]) -> [CommandMenu] {
    components.flatMap { $0 }
  }
}

// MARK: - Desktop Shell Environment Keys (Zero Growth to EnvironmentValues / EnvironmentDependency)

/// Pointer-identity wrapper pairing an `OSDesktopServices` instance with cached `OpenURLAction`
/// and `RevealFileAction` closures so default environment reads incur zero steady-frame allocations
/// and preserve `ObservedSubtree` memoization equality.
internal final class DesktopServicesEntry: Sendable, Equatable {
  internal let services: OSDesktopServices
  internal let defaultOpenURL: OpenURLAction
  internal let defaultRevealFile: RevealFileAction

  internal init(services: OSDesktopServices) {
    self.services = services
    self.defaultOpenURL = OpenURLAction.makeDefault(services: services)
    self.defaultRevealFile = RevealFileAction.makeDefault(services: services)
  }

  internal static func == (lhs: DesktopServicesEntry, rhs: DesktopServicesEntry) -> Bool {
    lhs.services === rhs.services
  }
}

private struct FileDialogsKey: EnvironmentKey {
  static let defaultValue = FileDialogCenter(driver: MockFileDialogDriver())
}

private struct NativeMenusKey: EnvironmentKey {
  static let defaultValue = NativeMenuCenter(driver: MockNativeMenuDriver())
}

private struct NotificationsKey: EnvironmentKey {
  static let defaultValue = OSNotificationCenter(driver: MockOSNotificationDriver())
}

private struct DesktopServicesKey: EnvironmentKey {
  static let defaultValue = DesktopServicesEntry(
    services: OSDesktopServices(driver: MockDesktopLauncherDriver())
  )
}

private struct CredentialStoreKey: EnvironmentKey {
  static let defaultValue: any SecureCredentialStore = InMemoryCredentialStore()
}

extension EnvironmentValues {
  internal var desktopServicesEntry: DesktopServicesEntry {
    self[DesktopServicesKey.self]
  }

  /// Cross-platform native Open/Save file dialog service.
  public var fileDialogs: FileDialogCenter {
    get { self[FileDialogsKey.self] }
    set { self[FileDialogsKey.self] = newValue }
  }

  /// Cross-platform native application menu bar and OS context menu service.
  public var nativeMenus: NativeMenuCenter {
    get { self[NativeMenusKey.self] }
    set { self[NativeMenusKey.self] = newValue }
  }

  /// Cross-platform OS desktop notification service supporting actions and inline replies.
  public var notifications: OSNotificationCenter {
    get { self[NotificationsKey.self] }
    set { self[NotificationsKey.self] = newValue }
  }

  /// Cross-platform OS workspace launcher (`openURL`, `openPath`, `revealInFileManager`).
  public var desktopServices: OSDesktopServices {
    get { self[DesktopServicesKey.self].services }
    set { self[DesktopServicesKey.self] = DesktopServicesEntry(services: newValue) }
  }

  /// Cross-platform OS secure credential store (Keychain / Secret Service / zeroizing memory).
  public var credentialStore: any SecureCredentialStore {
    get { self[CredentialStoreKey.self] }
    set { self[CredentialStoreKey.self] = newValue }
  }
}

// MARK: - Declarative View Modifiers (.fileImporter, .fileExporter, .commands)

private struct FileImporterModifier: ViewModifier {
  let isPresented: Binding<Bool>
  let spec: OpenDialogSpec
  let fileID: StaticString
  let line: UInt
  let column: UInt
  let onCompletion: @AppActor (FileDialogResult) -> Void
  @Environment(\.fileDialogs) private var fileDialogs

  @AppActor
  func body(content: Content) -> some View {
    let presented = isPresented.wrappedValue
    let dialogs = fileDialogs
    let activeSpec = spec
    let binding = isPresented
    let completion = onCompletion
    content.task(id: presented, fileID: fileID, line: line, column: column) { @AppActor in
      guard presented else { return }
      let result = await dialogs.open(activeSpec)
      guard !Task.isCancelled else { return }
      binding.wrappedValue = false
      completion(result)
    }
  }
}

private struct FileExporterModifier: ViewModifier {
  let isPresented: Binding<Bool>
  let spec: SaveDialogSpec
  let fileID: StaticString
  let line: UInt
  let column: UInt
  let onCompletion: @AppActor (FileDialogResult) -> Void
  @Environment(\.fileDialogs) private var fileDialogs

  @AppActor
  func body(content: Content) -> some View {
    let presented = isPresented.wrappedValue
    let dialogs = fileDialogs
    let activeSpec = spec
    let binding = isPresented
    let completion = onCompletion
    content.task(id: presented, fileID: fileID, line: line, column: column) { @AppActor in
      guard presented else { return }
      let result = await dialogs.save(activeSpec)
      guard !Task.isCancelled else { return }
      binding.wrappedValue = false
      completion(result)
    }
  }
}

private enum ViewCommandsRefreshCounter {
  private static let counter = Mutex<UInt64>(1)

  static func next() -> UInt64 {
    counter.withLock { current in
      let value = current
      current = current == .max ? 1 : current &+ 1
      return value
    }
  }
}

private struct ViewCommandsModifier: ViewModifier {
  let menus: [CommandMenu]
  let fileID: StaticString
  let line: UInt
  let column: UInt
  @Environment(\.nativeMenus) private var nativeMenus

  @AppActor
  func body(content: Content) -> some View {
    let lowered = CommandMenu.lowerToNativeSpec(menus)
    let center = nativeMenus
    let handlers = lowered.handlers
    let refreshToken = ViewCommandsRefreshCounter.next()
    content
      .onChange(of: lowered.spec, initial: true, fileID: fileID, line: line, column: column) {
        spec in
        _ = center.installMainMenu(spec, handlers: handlers)
      }
      .onChange(of: refreshToken, initial: false, fileID: fileID, line: line, column: column) { _ in
        center.updateMainMenuHandlers(handlers)
      }
      .onDisappear {
        center.updateMainMenuHandlers([:])
      }
  }
}

extension View {
  /// Presents a native file Open dialog whenever `isPresented` becomes `true`, resetting the
  /// binding to `false` and delivering the `FileDialogResult` on `@AppActor`.
  public func fileImporter(
    isPresented: Binding<Bool>,
    allowedExtensions: [String] = [],
    allowsMultipleSelection: Bool = false,
    title: String? = nil,
    defaultDirectory: String? = nil,
    canChooseFiles: Bool = true,
    canChooseDirectories: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    onCompletion: @escaping @AppActor (FileDialogResult) -> Void
  ) -> some View {
    let clean = FileDialogFilter.sanitizeExtensions(allowedExtensions)
    let filters = clean.isEmpty ? [] : [FileDialogFilter(name: "Allowed Files", extensions: clean)]
    let spec = OpenDialogSpec(
      title: title,
      defaultDirectory: defaultDirectory,
      filters: filters,
      canChooseFiles: canChooseFiles,
      canChooseDirectories: canChooseDirectories,
      allowsMultipleSelection: allowsMultipleSelection
    )
    return modifier(
      FileImporterModifier(
        isPresented: isPresented,
        spec: spec,
        fileID: fileID,
        line: line,
        column: column,
        onCompletion: onCompletion
      )
    )
  }

  /// Presents a native file Save dialog whenever `isPresented` becomes `true`, resetting the
  /// binding to `false` and delivering the `FileDialogResult` on `@AppActor`.
  public func fileExporter(
    isPresented: Binding<Bool>,
    defaultFilename: String? = nil,
    allowedExtensions: [String] = [],
    title: String? = nil,
    defaultDirectory: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    onCompletion: @escaping @AppActor (FileDialogResult) -> Void
  ) -> some View {
    let clean = FileDialogFilter.sanitizeExtensions(allowedExtensions)
    let filters = clean.isEmpty ? [] : [FileDialogFilter(name: "Allowed Files", extensions: clean)]
    let spec = SaveDialogSpec(
      title: title,
      defaultDirectory: defaultDirectory,
      defaultFilename: defaultFilename,
      filters: filters
    )
    return modifier(
      FileExporterModifier(
        isPresented: isPresented,
        spec: spec,
        fileID: fileID,
        line: line,
        column: column,
        onCompletion: onCompletion
      )
    )
  }

  /// Installs native menu bar `CommandMenu` definitions into `@Environment(\.nativeMenus)`.
  public func commands(
    _ menus: [CommandMenu],
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    modifier(ViewCommandsModifier(menus: menus, fileID: fileID, line: line, column: column))
  }

  /// Installs declarative `CommandMenu` definitions built with `CommandMenusBuilder`.
  public func commands(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @CommandMenusBuilder _ content: () -> [CommandMenu]
  ) -> some View {
    commands(content(), fileID: fileID, line: line, column: column)
  }
}

// MARK: - Scene Modifiers (.commands, .windowFrameAutosaveName) & Runtime Bundle

internal struct WindowFrameAutosaveScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let name: String

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    next.frameAutosaveName = name.isEmpty ? nil : name
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

internal struct CommandsScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let menus: [CommandMenu]

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    catalog.commandMenus.append(contentsOf: menus)
    AppSceneCatalog.collect(content, into: &catalog, context: context)
  }
}

extension Scene {
  /// Assigns an OS window frame autosave identifier persisted across application launches.
  public func windowFrameAutosaveName(_ name: String) -> some Scene {
    WindowFrameAutosaveScene(content: self, name: name)
  }

  /// Declares native application menu bar command groups wired into `NativeMenuCenter`.
  public func commands(_ menus: [CommandMenu]) -> some Scene {
    CommandsScene(content: self, menus: menus)
  }

  /// Declares native application menu bar command groups using `CommandMenusBuilder`.
  public func commands(@CommandMenusBuilder _ content: () -> [CommandMenu]) -> some Scene {
    CommandsScene(content: self, menus: content())
  }
}
