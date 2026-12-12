import Observation
import SerenaCore
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@AppActor
@Observable
private final class Phase39DialogModel {
  var showImporter: Bool = false
  var showExporter: Bool = false
  var importedResult: FileDialogResult?
  var exportedResult: FileDialogResult?
}

private struct Phase39DialogHostView: View {
  let model: Phase39DialogModel

  @AppActor
  var body: some View {
    let importBinding = Binding<Bool>(
      get: { model.showImporter },
      set: { model.showImporter = $0 }
    )
    let exportBinding = Binding<Bool>(
      get: { model.showExporter },
      set: { model.showExporter = $0 }
    )
    Text("Shell")
      .fileImporter(
        isPresented: importBinding,
        allowedExtensions: [".md", "TXT"],
        allowsMultipleSelection: true
      ) { result in
        model.importedResult = result
      }
      .fileExporter(
        isPresented: exportBinding,
        defaultFilename: "notes.md",
        allowedExtensions: ["md"]
      ) { result in
        model.exportedResult = result
      }
  }
}

private struct Phase39CommandsView: View {
  let menus: [CommandMenu]

  @AppActor
  var body: some View {
    Text("Commands Root")
      .commands(menus)
  }
}

private struct Phase39OpenURLReaderView: View {
  let onCapture: @AppActor (OpenURLAction) -> Void
  @Environment(\.openURL) private var openURL

  @AppActor
  var body: some View {
    onCapture(openURL)
    return Text("OpenURL Probe")
  }
}

/// Minimal `LiveWindowHost` recording `setFrameAutosaveName` calls during `DesktopWindowLoop`.
private final class Phase39AutosaveMockHost: LiveWindowHost, Sendable {
  private struct State: Sendable {
    var windowState: WindowState
    var autosaveNames: [String] = []
    var isFullScreen: Bool = false
    var pendingWake: Bool = false
  }

  private struct WakeAdapter: WindowWakeHandle, Sendable {
    weak var owner: Phase39AutosaveMockHost?
    func wake() { owner?.signalWake() }
  }

  let videoDriverName = "mock-p39"
  private let state: Mutex<State>
  private let memoryClipboard = MemoryClipboard()

  init(config: WindowConfig) {
    self.state = Mutex(State(windowState: WindowState(config: config)))
  }

  var windowState: WindowState { state.withLock { $0.windowState } }
  var clipboard: any ClipboardStore { memoryClipboard }
  var wakeHandle: any WindowWakeHandle { WakeAdapter(owner: self) }
  var recordedAutosaveNames: [String] { state.withLock { $0.autosaveNames } }
  var isFullScreen: Bool { state.withLock { $0.isFullScreen } }

  func signalWake() { state.withLock { $0.pendingWake = true } }
  func pollEvents() -> [HostEvent] { [] }
  func waitEvents(timeoutMilliseconds _: Int32) -> [HostEvent] { [] }
  func enqueueSynthetic(_: HostEvent) {}
  func present(framebuffer _: HostFramebuffer) {}
  func requestRedraw() {}
  func close() { state.withLock { $0.windowState.isOpen = false } }
  func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    throw SDL3HostError.unsupportedVideoDriver(videoDriverName)
  }
  func setCursor(_: CursorStyle) {}
  func setTitle(_ title: String) { state.withLock { $0.windowState.title = title } }
  func startTextInput() {}
  func stopTextInput() {}
  func setTextInputArea(rect _: LayoutRect, cursorOffset _: Int32) {}
  func setFrameAutosaveName(_ name: String) {
    state.withLock { current in
      current.autosaveNames.append(name)
      current.windowState.frameAutosaveName = name
    }
  }
  func toggleFullScreen() {
    state.withLock { current in
      current.isFullScreen.toggle()
      current.windowState.isFullScreen = current.isFullScreen
    }
  }
}

@Suite("Phase 39 Declarative Desktop Shell Modifiers & Environment (SerenaUI)")
struct Phase39DesktopShellUITests {
  init() { ensureTestGPUBackendRegistered() }

  @Test(
    "Memory layout invariants hold: EnvironmentValues == 8B, Dependency <= 32B, GPUInstance == 128B"
  )
  func memoryLayoutInvariantsHold() {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
    #expect(MemoryLayout<GPUInstance>.size == 128)
  }

  @Test(
    ".fileImporter and .fileExporter present dialogs via @Environment(\\.fileDialogs)"
  )
  @AppActor
  func fileImporterAndExporterModifiers() async {
    let mockDialogs = MockFileDialogDriver()
    mockDialogs.enqueueOpenResult(.selected(["/tmp/doc1.md", "/tmp/doc2.txt"]))
    mockDialogs.enqueueSaveResult(.selected(["/tmp/notes.md"]))
    let dialogCenter = FileDialogCenter(driver: mockDialogs)

    let model = Phase39DialogModel()
    let host = await SerenaAppHost.start(
      root: Phase39DialogHostView(model: model).environment(\.fileDialogs, dialogCenter),
      width: 400,
      height: 300,
      preferNativeWebGPU: false
    )
    defer { host.cancelAllLifecycleTasks() }

    await host.commit()
    #expect(mockDialogs.recordedOpenSpecs.isEmpty)
    #expect(mockDialogs.recordedSaveSpecs.isEmpty)

    // Trigger fileImporter.
    model.showImporter = true
    await host.commit()
    for _ in 0..<40 where model.importedResult == nil {
      try? await Task.sleep(for: .milliseconds(5))
    }
    #expect(model.importedResult == .selected(["/tmp/doc1.md", "/tmp/doc2.txt"]))
    #expect(!model.showImporter)
    #expect(mockDialogs.recordedOpenSpecs.count == 1)
    #expect(mockDialogs.recordedOpenSpecs[0].allAllowedExtensions == ["md", "txt"])
    #expect(mockDialogs.recordedOpenSpecs[0].allowsMultipleSelection)

    // Trigger fileExporter.
    model.showExporter = true
    await host.commit()
    for _ in 0..<40 where model.exportedResult == nil {
      try? await Task.sleep(for: .milliseconds(5))
    }
    #expect(model.exportedResult == .selected(["/tmp/notes.md"]))
    #expect(!model.showExporter)
    #expect(mockDialogs.recordedSaveSpecs.count == 1)
    #expect(mockDialogs.recordedSaveSpecs[0].defaultFilename == "notes.md")
    #expect(mockDialogs.recordedSaveSpecs[0].allAllowedExtensions == ["md"])
  }

  @Test(
    ".commands installs CommandMenu into NativeMenuCenter & .windowFrameAutosaveName propagates"
  )
  @AppActor
  func commandsAndWindowFrameAutosaveName() async {
    let mockMenus = MockNativeMenuDriver()
    let menuCenter = NativeMenuCenter(driver: mockMenus)
    let triggered = Mutex<[String]>([])

    let menus = [
      CommandMenu("File", id: "menu.file") {
        CommandMenuItem("New Document", id: "file.new", shortcut: "n", modifiers: [.meta]) {
          triggered.withLock { $0.append("file.new") }
        }
        CommandMenuItem.separator(id: "file.sep")
        CommandMenuItem.submenu("Export", id: "file.export") {
          CommandMenuItem("PDF", id: "file.export.pdf") {
            triggered.withLock { $0.append("file.export.pdf") }
          }
        }
      }
    ]

    // View-level .commands installs into @Environment(\.nativeMenus).
    let host = await SerenaAppHost.start(
      root: Phase39CommandsView(menus: menus).environment(\.nativeMenus, menuCenter),
      width: 400,
      height: 300,
      preferNativeWebGPU: false
    )
    await host.commit()

    #expect(mockMenus.installedMainMenu?.items.count == 1)
    #expect(mockMenus.installedMainMenu?.items[0].title == "File")
    #expect(mockMenus.installedMainMenu?.items[0].children.count == 3)

    mockMenus.simulateItemSelected(id: "file.new")
    mockMenus.simulateItemSelected(id: "file.export.pdf")
    _ = menuCenter.pollEvents()
    #expect(triggered.withLock { $0 } == ["file.new", "file.export.pdf"])

    // Scene-level .commands and .windowFrameAutosaveName populate SceneCatalog descriptors.
    let catalog = AppSceneCatalog.resolve(
      scene: Window("Editor", id: "editor", width: 800, height: 600) {
        Text("Editor")
      }
      .windowFrameAutosaveName("SerenaEditorFrame")
      .commands(menus)
    )
    #expect(catalog.windows.count == 1)
    #expect(catalog.windows[0].frameAutosaveName == "SerenaEditorFrame")
    #expect(catalog.commandMenus.count == 1)
    #expect(catalog.commandMenus[0].title == "File")

    // Verify DesktopWindowLoop forwards frameAutosaveName onto LiveWindowHost.
    let openedHost = try? DesktopWindowLoop.openHostForDescriptor(
      catalog.windows[0],
      options: DesktopLaunchOptions(visible: false),
      windowFactory: { config in Phase39AutosaveMockHost(config: config) }
    )
    let mockWindow = openedHost as? Phase39AutosaveMockHost
    #expect(mockWindow?.recordedAutosaveNames == ["SerenaEditorFrame"])
  }

  @Test("Default @Environment(\\.openURL) delegates to desktopServices & respects custom overrides")
  @AppActor
  func openURLDelegatesToDesktopServices() async throws {
    let mockLauncher = MockDesktopLauncherDriver()
    let services = OSDesktopServices(driver: mockLauncher)

    var capturedDefaultAction: OpenURLAction?
    let host = await SerenaAppHost.start(
      root: Phase39OpenURLReaderView { action in capturedDefaultAction = action }
        .environment(\.desktopServices, services),
      width: 300,
      height: 200,
      preferNativeWebGPU: false
    )
    await host.commit()

    let action = try #require(capturedDefaultAction)
    action(URL(string: "https://swift.org")!)
    action(URL(string: "javascript:alert(1)")!)
    #expect(mockLauncher.openedURLs == ["https://swift.org"])

    // Explicit custom openURL takes precedence over desktopServices.
    var customHits: [String] = []
    var capturedCustomAction: OpenURLAction?
    let customHost = await SerenaAppHost.start(
      root: Phase39OpenURLReaderView { action in capturedCustomAction = action }
        .environment(\.desktopServices, services)
        .environment(\.openURL, OpenURLAction { url in customHits.append(url.absoluteString) }),
      width: 300,
      height: 200,
      preferNativeWebGPU: false
    )
    await customHost.commit()

    let customAction = try #require(capturedCustomAction)
    customAction(URL(string: "https://custom.example")!)
    #expect(customHits == ["https://custom.example"])
    #expect(mockLauncher.openedURLs == ["https://swift.org"])
  }

  @Test("Desktop shell environment keys propagate cleanly with isolated CoW copies")
  func desktopShellEnvironmentKeys() async throws {
    let base = EnvironmentValues()
    var derived = base

    let customNotifs = OSNotificationCenter(driver: MockOSNotificationDriver())
    let customCreds = InMemoryCredentialStore()
    try await customCreds.setPassword("tok", service: "svc", account: "acct")

    derived.notifications = customNotifs
    derived.credentialStore = customCreds

    #expect(derived.notifications === customNotifs)
    #expect(base.notifications !== customNotifs)
    #expect(try await derived.credentialStore.getPassword(service: "svc", account: "acct") == "tok")
    #expect(try await base.credentialStore.getPassword(service: "svc", account: "acct") == nil)
    #expect(base != derived)
  }
}

@AppActor
@Observable
private final class Phase39CommandsStateModel {
  var counter: Int = 1
  var includeExtraItem: Bool = true
  var showMenuView: Bool = true
}

private struct Phase39DynamicCommandsView: View {
  let model: Phase39CommandsStateModel
  let onRecord: @Sendable (String) -> Void

  @AppActor
  var body: some View {
    let snapshot = model.counter
    let includeExtra = model.includeExtraItem
    let record = onRecord
    let menus = [
      CommandMenu("File") {
        CommandMenuItem("Save") { record("file:\(snapshot)") }
        CommandMenuItem("Save") { record("file-dup:\(snapshot)") }
        if includeExtra {
          CommandMenuItem("Export", id: "file.export") { record("export:\(snapshot)") }
        }
      },
      CommandMenu("Edit") {
        CommandMenuItem("Save") { record("edit:\(snapshot)") }
      },
    ]
    if model.showMenuView {
      Text("Dynamic Commands").commands(menus)
    } else {
      Text("No Commands")
    }
  }
}

extension Phase39DesktopShellUITests {
  @Test("B7: .commands qualifies implicit IDs, refreshes stale closures without rebuild, & prunes")
  @AppActor
  func commandsImplicitIDsClosureRefreshAndPruning() async {
    let mockMenus = MockNativeMenuDriver()
    let menuCenter = NativeMenuCenter(driver: mockMenus)
    let log = Mutex<[String]>([])
    let model = Phase39CommandsStateModel()

    let host = await SerenaAppHost.start(
      root: Phase39DynamicCommandsView(model: model) { entry in
        log.withLock { $0.append(entry) }
      }
      .environment(\.nativeMenus, menuCenter),
      width: 400,
      height: 300,
      preferNativeWebGPU: false
    )
    await host.commit()

    // (a) Implicit IDs across menus & duplicates are qualified and distinct.
    let installed = mockMenus.installedMainMenu
    #expect(installed?.items.count == 2)
    #expect(installed?.items[0].children.map(\.id) == ["File.Save", "File.Save#2", "file.export"])
    #expect(installed?.items[1].children.map(\.id) == ["Edit.Save"])
    #expect(mockMenus.installMainMenuCount == 1)

    mockMenus.simulateItemSelected(id: "File.Save")
    mockMenus.simulateItemSelected(id: "File.Save#2")
    mockMenus.simulateItemSelected(id: "Edit.Save")
    _ = menuCenter.pollEvents()
    #expect(log.withLock { $0 } == ["file:1", "file-dup:1", "edit:1"])

    // (b) Updating captured state refreshes handlers WITHOUT rebuilding NSMenu.
    log.withLock { $0.removeAll() }
    model.counter = 42
    await host.commit()
    #expect(mockMenus.installMainMenuCount == 1)

    mockMenus.simulateItemSelected(id: "File.Save")
    mockMenus.simulateItemSelected(id: "Edit.Save")
    _ = menuCenter.pollEvents()
    #expect(log.withLock { $0 } == ["file:42", "edit:42"])

    // (c) Removing a menu item prunes its stale handler atomically.
    log.withLock { $0.removeAll() }
    model.includeExtraItem = false
    await host.commit()
    #expect(mockMenus.installMainMenuCount == 2)

    mockMenus.simulateItemSelected(id: "file.export")
    _ = menuCenter.pollEvents()
    #expect(log.withLock { $0 }.isEmpty)

    // Unmounting .commands clears main-menu handlers so stale actions cannot fire.
    model.showMenuView = false
    await host.commit()
    mockMenus.simulateItemSelected(id: "File.Save")
    _ = menuCenter.pollEvents()
    #expect(log.withLock { $0 }.isEmpty)
  }
}
