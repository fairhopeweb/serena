import SerenaCore
import SerenaHostSPI
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

@Suite("Standard desktop menus")
struct DesktopMenuTests {
  @Test
  func defaultMenusAndSettings() throws {
    let bare = DesktopMenuBar(name: "Notes", hasSettings: false, menus: []).spec
    #expect(bare.items.map(\.title) == ["Notes", "File", "Edit", "View", "Window", "Help"])
    #expect(!bare.items[0].children.contains { $0.role == .settings })
    #expect(bare.items[0].children.contains { $0.role == .services })
    #expect(bare.items[1].children.first?.role == .close)
    #expect(
      bare.items[2].children.compactMap(\.role) == [
        .undo, .redo, .cut, .copy, .paste, .selectAll,
      ])
    #expect(bare.items[3].children.first?.role == .fullScreen)
    #expect(bare.items[4].role == .windowsMenu)
    #expect(bare.items[5].role == .helpMenu)

    let driver = MockNativeMenuDriver()
    let menus = DesktopMenus(center: NativeMenuCenter(driver: driver), name: "Notes", commands: [])
    defer { menus.shutdown() }
    menus.install(hasSettings: true, wake: {})
    let spec = try #require(driver.installedMainMenu)
    let settings = try #require(spec.items[0].children.first { $0.role == .settings })
    #expect(settings.keyEquivalent == "," && settings.modifiers == .meta)
    driver.simulateItemSelected(id: settings.id)
    var opened = 0
    menus.pump(slots: [], openSettings: { opened += 1 })
    #expect(opened == 1)
  }

  @Test @AppActor
  func splicingAndReservedIDs() throws {
    let catalog = AppSceneCatalog.resolve(
      scene: Window("Editor") { Text("Editor") }.commands {
        CommandGroup(before: .pasteboard) { CommandMenuItem("Find") {} }
        CommandGroup(after: .pasteboard) { CommandMenuItem("Paste Plain") {} }
        CommandGroup(replacing: .appSettings) { CommandMenuItem("Preferences") {} }
        CommandGroup(replacing: .newItem) { CommandMenuItem("New Draft", id: "draft") {} }
        CommandGroup(after: .newItem) { CommandMenuItem("Import") {} }
        CommandGroup(replacing: .appSettings) {}
        CommandGroup(after: .pasteboard) {
          CommandMenuItem("Special", id: NativeMenuRole.copy.id) {}
          CommandMenuItem.separator()
        }
        CommandMenu("File") { CommandMenuItem("Export") {} }
        CommandMenu("Tools") { CommandMenuItem("Validate") {} }
      })
    let bar = DesktopMenuBar(name: "Notes", hasSettings: true, menus: catalog.commandMenus)
    let items = bar.spec.items
    #expect(items.map(\.title) == ["Notes", "File", "Edit", "View", "Tools", "Window", "Help"])
    #expect(!items[0].children.contains { $0.role == .settings || $0.title == "Preferences" })
    #expect(
      items[1].children.map(\.title) == ["New Draft", "Import", "", "Close Window", "", "Export"])
    #expect(
      items[2].children.map(\.title) == [
        "Undo", "Redo", "", "Find", "Cut", "Copy", "Paste", "Paste Plain", "Special", "",
        "Select All",
      ])
    #expect(items[5].role == .windowsMenu && items[6].role == .helpMenu)
    #expect(bar.handlers["draft"] != nil)
    #expect(bar.handlers[NativeMenuRole.copy.id] == nil)
    #expect(!bar.handlers.keys.contains { $0.contains("Preferences") })
    let special = try #require(items[2].children.first { $0.title == "Special" })
    #expect(special.id != NativeMenuRole.copy.id && special.role == nil)
    #expect(bar.handlers[special.id] != nil)
  }

  @AppActor
  private func slot(
    _ id: String, editor: TextFieldController, handle: UInt = 1
  ) async -> DesktopWindowSlot {
    let descriptor = WindowSceneDescriptor(
      id: id, title: id, width: 240, height: 130, isGroup: false,
      makeRoot: {
        AnyView(
          TextEditor(controller: editor).id("input")
            .commands { CommandGroup(after: .sidebar) { CommandMenuItem(id) {} } })
      }, applyEnvironment: { _ in })
    let host = await SerenaAppHost.start(
      root: descriptor.makeRoot(), width: 240, height: 130, preferNativeWebGPU: false)
    let window = MockDesktopWindowHost(
      config: WindowConfig(title: id, width: 240, height: 130),
      nativeWindowHandle: NativeSurfaceHandle(bitPattern: handle))
    let menus = DesktopWindowMenus(wake: window.wakeHandle)
    host.applySceneEnvironment { menus.bind(to: &$0, canPresent: true) }
    host.clipboard = window.clipboard
    await host.commit()
    let context = DesktopWindowContext(
      windowID: id, descriptor: descriptor, host: window,
      appState: DesktopWindowAppState(appHost: host, inheritedRefreshHz: nil, menus: menus),
      shellControls: DesktopShellControlStore(
        initialWindowState: window.windowState, wakeHandle: window.wakeHandle),
      appChannel: DesktopAppWorkChannel(), renderChannel: DesktopRenderSignalChannel(),
      a11yBridge: nil, controller: DesktopAppController(),
      statsStore: DesktopSessionStatsStore(windowsOpened: 1, videoDriver: "mock"),
      options: DesktopLaunchOptions(preferNativeWebGPU: false), elapsedSeconds: { 0 })
    return DesktopWindowSlot(context: context)
  }

  @Test @AppActor
  func focusAndEditing() async throws {
    let driver = MockNativeMenuDriver()
    let menus = DesktopMenus(center: NativeMenuCenter(driver: driver), name: "Notes", commands: [])
    defer { menus.shutdown() }
    menus.install(hasSettings: false, wake: {})
    let first = await slot("One", editor: TextFieldController())
    let editor = TextFieldController(text: "Edit me")
    let second = await slot("Two", editor: editor)
    let slots = [first, second]
    menus.pump(slots: slots)
    #expect(driver.installedMainMenu?.items[3].children.first?.title == "One")
    first.context.host.enqueueSynthetic(.focusChange(false))
    _ = first.context.host.pollEvents()
    let context = second.context
    #expect(await context.appState.appHost.invokeSemanticAction(.focus, on: "input"))
    for role in [NativeMenuRole.selectAll, .copy, .cut, .undo, .redo, .paste] {
      driver.simulateItemSelected(id: role.id)
      menus.pump(slots: slots)
      let batch = try #require(context.appChannel.drainPending())
      _ = try await context.appState.dispatchBatch(batch.events, elapsedSeconds: { 1 })
      #expect(first.context.appChannel.drainPending() == nil)
      if role == .cut || role == .redo {
        #expect(editor.text.isEmpty)
      } else {
        #expect(editor.text == "Edit me")
      }
      if role == .copy { #expect(context.host.clipboard.read().plainText == "Edit me") }
    }
    #expect(driver.installedMainMenu?.items[3].children.first?.title == "Two")
    #expect(driver.installMainMenuCount == 3)
    menus.pump(slots: [])
    #expect(driver.installedMainMenu?.items[3].children.first?.role == .fullScreen)
  }

  @Test @AppActor
  func selectionKeepsTheInstalledHandlerAcrossFocusAndCommandChanges() async throws {
    let driver = MockNativeMenuDriver()
    let menus = DesktopMenus(center: NativeMenuCenter(driver: driver), name: "Notes", commands: [])
    defer { menus.shutdown() }
    menus.install(hasSettings: false, wake: {})
    let calls = Mutex<[String]>([])
    func archive(_ owner: String) -> [CommandMenu] {
      [
        CommandMenu("File") {
          CommandMenuItem("Archive", id: "archive") { calls.withLock { $0.append(owner) } }
        }
      ]
    }
    let first = await slot("One", editor: TextFieldController())
    let second = await slot("Two", editor: TextFieldController())
    let slots = [first, second]
    let a = try #require(first.context.appState.appHost.environment.windowCommands)
    let b = try #require(second.context.appState.appHost.environment.windowCommands)
    a.update("document", archive("One"))
    b.update("document", archive("Two"))
    menus.pump(slots: slots)

    // The native selection belongs to One even if the focus event arrives in the same batch.
    driver.simulateItemSelected(id: "archive")
    first.context.host.enqueueSynthetic(.focusChange(false))
    _ = first.context.host.pollEvents()
    menus.pump(slots: slots)
    #expect(calls.withLock { $0 } == ["One"])

    // A view may publish a different action while AppKit tracks the installed menu.
    let count = driver.installMainMenuCount
    b.update("document", archive("Draft"))
    driver.simulateItemSelected(id: "archive")
    menus.pump(slots: slots)
    #expect(calls.withLock { $0 } == ["One", "Two"])
    #expect(driver.installMainMenuCount == count)
    driver.simulateItemSelected(id: "archive")
    menus.pump(slots: slots)
    #expect(calls.withLock { $0 } == ["One", "Two", "Draft"])
  }

  @Test @AppActor
  func hostBindingCancellationAndClosure() async throws {
    let driver = MockNativeMenuDriver()
    let menus = DesktopMenus(center: NativeMenuCenter(driver: driver), name: "Notes", commands: [])
    defer { menus.shutdown() }
    menus.install(hasSettings: false, wake: {})
    let first = await slot("One", editor: TextFieldController())
    let second = await slot("Two", editor: TextFieldController(), handle: 2)
    let show = second.context.appState.appHost.environment.showContextMenu
    let calls = Mutex(0)
    let items = [CommandMenuItem("Send", id: "send") { calls.withLock { $0 += 1 } }]
    #expect(!EnvironmentValues().showContextMenu(items, at: .zero))
    #expect(!show([], at: .zero))
    #expect(!show(items, at: SIMD2(.nan, 0)))
    #expect(!show(items, at: SIMD2(0, .infinity)))
    #expect(show(at: SIMD2(15, 20)) { items })
    #expect(!show(items, at: .zero))
    #expect(driver.contextMenuRequests.isEmpty)
    driver.selectNextContextItem(id: "send")
    menus.pump(slots: [first, second])
    let request = try #require(driver.contextMenuRequests.first)
    #expect(request.windowHandle.bitPattern == 2 && request.position == SIMD2(15, 20))
    #expect(calls.withLock { $0 } == 1)
    #expect(show(items, at: .zero))
    menus.pump(slots: [first, second])
    #expect(calls.withLock { $0 } == 1)
    #expect(show(items, at: .zero))
    second.context.controller.requestClose(windowID: "Two")
    menus.pump(slots: [first, second])
    #expect(driver.contextMenuRequests.count == 2)
    second.context.appState.menus.close()
    #expect(!show(items, at: .zero))
  }
}
