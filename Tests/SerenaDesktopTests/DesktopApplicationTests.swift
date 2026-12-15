import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

private struct Workspace: App {
  var body: some Scene {
    Window("Workspace", width: 200, height: 150) { Text("Workspace") }
      .keepAliveWhenAllWindowsClosed()
    Settings {
      TextField("Name", controller: TextFieldController()).id("name")
    }
    .defaultSize(width: 340, height: 180)
  }
}

@Suite("Regular app lifetime and Settings")
struct DesktopApplicationTests {
  private static var options: DesktopLaunchOptions {
    DesktopLaunchOptions(
      preferNativeWebGPU: false, enableAccessibility: false, maxDurationSeconds: 8,
      useMockLaunchContext: true)
  }

  @Test("Settings remains a single on-demand window through launch and appearance overrides")
  @AppActor
  func catalog() throws {
    let catalog = AppSceneCatalog.resolve(Workspace())
    #expect(catalog.hasSettings)
    #expect(catalog.keepAliveWhenAllWindowsClosed && !catalog.runsAsDaemon)
    let startup = try DesktopWindowLoop.selectWindowDescriptors(from: catalog)
    #expect(startup.map(\.id) == ["main"])
    let settings = try #require(catalog.windows.last)
    #expect(settings.id == "settings" && settings.isSettings)
    #expect(!settings.isGroup && !settings.autoOpenOnLaunch)
    #expect(settings.width == 340 && settings.height == 180)
    let themed = DesktopWindowLoop.applyDevThemeOverride(
      SlimAppDevOverrides(colorScheme: .dark), to: catalog)
    #expect(themed.hasSettings)
    let duplicated = AppSceneCatalog.resolve(
      scene: TupleScene(Settings { Text("A") }, Settings { Text("B") }))
    #expect(duplicated.windows.count == 1)
    let custom = AppSceneCatalog.resolve(
      scene: Window("Custom", id: "settings") { Text("Custom") })
    #expect(!custom.hasSettings)
    var conflicting = custom
    conflicting.windows.append(settings)
    #expect(throws: DesktopAppError.self) {
      try DesktopWindowLoop.selectWindowDescriptors(from: conflicting)
    }
  }

  @Test("Explicit app mode wins over the presence of a tray item")
  @AppActor
  func policy() {
    let scenes = TupleScene(
      Window("Main") { Text("Main") }, MenuBarExtra("Launcher", id: "tray"))
    #expect(AppSceneCatalog.resolve(scene: scenes).runsAsDaemon)
    let regular = scenes.keepAliveWhenAllWindowsClosed()
    #expect(!AppSceneCatalog.resolve(scene: regular).runsAsDaemon)
    #expect(AppSceneCatalog.resolve(scene: regular.daemonMode()).runsAsDaemon)
    let requests = DesktopApplicationRequests(wake: ActiveWakeProxy())
    requests.setPolicy(.accessory)
    requests.setPolicy(.regular)
    #expect(requests.takePolicy() == .regular)
    #expect(requests.takePolicy() == nil)
    requests.requestReopen()
    requests.requestReopen()
    #expect(requests.takeReopen())
    #expect(!requests.takeReopen())
  }

  @Test("Command-comma focuses a singleton, Escape ends editing before closing Settings")
  func settings() async throws {
    let handles = Mutex<[DesktopWindowHandle]>([])
    let controller = DesktopAppController()
    let shared = SharedMockQueueWake()
    let hooks = DesktopLoopHooks(onWindowBootstrap: { handle in
      handles.withLock { $0.append(handle) }
    })
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { Workspace() }, options: Self.options, hooks: hooks, controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0, sharedWake: shared) },
        onWindowsReady: { initial in
          defer { controller.requestStop() }
          let primary = try #require(initial.first)
          let shortcut = HostEvent.key(KeyEvent(code: .comma, modifiers: .meta))
          primary.host.enqueueSynthetic(shortcut)
          let appeared = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            guard let handle = handles.withLock({ $0.last }), handle.windowID == "settings" else {
              return false
            }
            return (handle.host as? MockDesktopWindowHost)?.presentCount ?? 0 > 0
          }
          try #require(appeared)
          let settings = handles.withLock { $0[1] }
          let panel = try #require(settings.host as? MockDesktopWindowHost)
          primary.host.enqueueSynthetic(shortcut)
          let raised = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            panel.raiseCount == 1
          }
          try #require(raised)
          try await Self.verifyEscape(settings)
          let closed = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            panel.closeCount == 1
          }
          try #require(closed)
          #expect(primary.host.windowState.isOpen)
        })
    }
    #expect(stats.windowsOpened == 2)
    #expect(handles.withLock { $0.allSatisfy { !$0.host.windowState.isOpen } })
  }

  @AppActor
  private static func verifyEscape(_ settings: DesktopWindowHandle) async throws {
    let app = settings.appHost
    let focused = await app.invokeSemanticAction(.focus, on: "name")
    try #require(focused && app.activeTextInputSession.isActive)
    try await app.dispatch(.key(KeyEvent(code: .escape)))
    #expect(!app.activeTextInputSession.isActive)
    try await app.dispatch(.key(KeyEvent(code: .escape, isRepeat: true)))
    #expect(settings.host.windowState.isOpen)
    try await app.dispatch(.key(KeyEvent(code: .escape)))
  }

  @Test("A regular app waits with zero windows and joins the reopened window on stop")
  func windowless() async throws {
    let opened = Mutex<[MockDesktopWindowHost]>([])
    let controller = DesktopAppController()
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { Workspace() }, options: Self.options, controller: controller,
        windowFactory: { config in
          let host = MockDesktopWindowHost(config: config)
          opened.withLock { $0.append(host) }
          return host
        },
        onWindowsReady: { handles in
          defer { controller.requestStop() }
          let first = try #require(handles.first)
          let openWindow = await first.appHost.environment.openWindow
          first.host.enqueueSynthetic(.closeRequested)
          let closed = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            !first.host.windowState.isOpen
          }
          try #require(closed)
          try Task.checkCancellation()
          await openWindow(id: first.windowID)
          let reopened = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            opened.withLock { $0.count == 2 && $0[1].presentCount > 0 }
          }
          try #require(reopened)
        })
    }
    #expect(stats.windowsOpened == 2)
    #expect(opened.withLock { $0.allSatisfy { $0.closeCount == 1 } })
  }
}
