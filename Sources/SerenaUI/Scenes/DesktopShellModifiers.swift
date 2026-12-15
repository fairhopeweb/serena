public import SerenaHostSPI
internal import SerenaRuntime
private import Synchronization

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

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
  @Environment(\.windowCommands) private var windowCommands

  @AppActor
  func body(content: Content) -> some View {
    let refreshToken = ViewCommandsRefreshCounter.next()
    if let publish = windowCommands {
      let source = "\(fileID):\(line):\(column)"
      let definitions = menus
      content
        .onChange(of: refreshToken, initial: true, fileID: fileID, line: line, column: column) {
          _ in publish.update(source, definitions)
        }
        .onDisappear { publish.update(source, []) }
    } else {
      standalone(content, refreshToken: refreshToken)
    }
  }

  @AppActor
  private func standalone(_ content: Content, refreshToken: UInt64) -> some View {
    let lowered = CommandMenu.lowerToNativeSpec(menus)
    let center = nativeMenus
    let handlers = lowered.handlers
    return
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
