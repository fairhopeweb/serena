import SerenaCore
import SerenaHost
import SerenaHostSPI
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaUI

@Suite("Desktop display clocks and daemon entry points", .serialized)
struct DesktopPacingAndTrayTests {
  @Test("Each window's native handle selects its own independent display clock")
  func separateWindowClocks() async throws {
    let pacers = Mutex<[UInt: DisplayLinkPacer]>([:])
    let controller = DesktopAppController()
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { MultiWindowLoopApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, enableAccessibility: false, maxDurationSeconds: 5,
          displayLinkPacerFactory: { handle in
            let id = handle?.bitPattern ?? 0
            let pacer = DisplayLinkPacer(
              initialEnvironment: .init(maxRefreshHz: id == 1 ? 120 : 75),
              useNativeDisplayLink: false
            )
            pacers.withLock { $0[id] = pacer }
            return pacer
          }, useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { config in
          MockDesktopWindowHost(
            config: config, nativeWindowHandle: .init(bitPattern: config.title == "Primary" ? 1 : 2)
          )
        },
        onWindowsReady: { handles in
          defer { controller.requestStop() }
          #expect(handles.count == 2)
          let first = try #require(pacers.withLock { $0[1] })
          let second = try #require(pacers.withLock { $0[2] })
          #expect(first !== second)
          #expect(await handles[0].appHost.environment.displayRefreshHz == 120)
          #expect(await handles[1].appHost.environment.displayRefreshHz == 75)
          first.updateEnvironment(.init(maxRefreshHz: 90), isFocused: true, now: 0)
          handles[0].host.enqueueSynthetic(.focusChange(false))
          let deadline = ContinuousClock.now + .seconds(2)
          while ContinuousClock.now < deadline {
            if !first.state.isFocused, await handles[0].appHost.environment.displayRefreshHz == 90 {
              break
            }
            try await Task.sleep(for: .milliseconds(5))
          }
          #expect(await handles[0].appHost.environment.displayRefreshHz == 90)
          #expect(first.effectiveRefreshHz == 30)
          #expect(second.effectiveRefreshHz == 75)
          first.setDemand(.interactive, now: 0)
          second.stopImmediately()
          #expect(first.isRunning)
        }
      )
    }
    #expect(stats.windowsOpened == 2)
    #expect(pacers.withLock { $0.values.allSatisfy { !$0.isRunning } })
  }

  @Test(
    "An explicit refresh override remains fixed through matching screen rates",
    arguments: [60.0, 120.0])
  @AppActor
  func explicitRefreshOverride(initialHz: Double) async {
    let descriptor = WindowSceneDescriptor(
      id: "refresh", title: "Refresh", width: 100, height: 80, isGroup: false,
      makeRoot: { AnyView(Text("Refresh")) }, applyEnvironment: { $0.displayRefreshHz = 60 }
    )
    let (state, _) = await DesktopWindowLoop.startWindowAppState(
      descriptor: descriptor, width: 100, height: 80, safeAreaInsets: .zero, scale: 1,
      preferNativeWebGPU: false, clipboard: MemoryClipboard(), openWindowAction: .default,
      displayRefreshHz: initialHz, appChannel: DesktopAppWorkChannel(),
      renderChannel: DesktopRenderSignalChannel()
    )
    #expect(state.appHost.environment.displayRefreshHz == 60)
    for hz in initialHz == 60 ? [120.0] : [60.0, 90.0] {
      state.syncRefreshRate(hz)
      #expect(state.appHost.environment.displayRefreshHz == 60)
    }
    await state.clearWakeAndDetachSurface()
  }

  @Test(
    "Unsupported tray-only launch fails before entering an unreachable idle loop",
    arguments: [false, true])
  func unsupportedTray(withInlinePanel: Bool) async throws {
    let catalog = await { @AppActor in
      if withInlinePanel {
        return AppSceneCatalog.resolve(scene: MenuBarExtra("Tray", id: "tray") { Text("Panel") })
      }
      return SceneCatalog(menuBarExtras: [.init(id: "tray", title: "Tray")])
    }()
    #expect(catalog.windows.count == (withInlinePanel ? 1 : 0))
    let ready = Mutex(false)
    do {
      _ = try await runOffCooperativePool {
        try DesktopWindowLoop.runCatalog(
          catalog,
          options: DesktopLaunchOptions(
            preferNativeWebGPU: false, enableAccessibility: false,
            maxDurationSeconds: 1, trayDriverFactory: { UnsupportedSystemTrayDriver() },
            shortcutDriverFactory: { MockGlobalShortcutDriver() }, useMockLaunchContext: true
          ),
          controller: DesktopAppController(), windowFactory: { MockDesktopWindowHost(config: $0) },
          accessKitDriverFactory: nil,
          onWindowsReady: { _ in ready.withLock { $0 = true } }
        )
      }
      Issue.record("Expected a launch error")
    } catch let error as DesktopAppError {
      #expect(error == .invalidConfiguration("No system tray item could be installed"))
    }
    #expect(!ready.withLock { $0 })
  }

  @Test("Panel menu commands show or toggle only their linked panel; callbacks take precedence")
  func linkedMenuCommands() {
    let driver = MockSystemTrayDriver()
    let callback = Mutex<[String]>([])
    let catalog = SceneCatalog(menuBarExtras: [
      .init(id: "tray", title: "Launcher", panelID: "launcher"),
      .init(
        id: "custom", title: "Custom", panelID: "custom-panel",
        onMenuItemSelected: { id in
          callback.withLock { $0.append(id) }
        }),
    ])
    let proxy = ActiveWakeProxy()
    let controller = DesktopAppController()
    let daemon = DesktopDaemonRuntime(
      catalog: catalog, activeWakeProxy: proxy,
      options: DesktopLaunchOptions(
        trayDriverFactory: { driver }, shortcutDriverFactory: { MockGlobalShortcutDriver() },
        useMockLaunchContext: true
      )
    )
    defer { daemon.shutdown() }
    daemon.installMenuBarExtras(
      activeWakeProxy: proxy, controller: controller)
    #expect(daemon.isDaemonMode)
    for id in ["open", "open-launcher", "toggle", "toggle-launcher", "open-other", "preferences"] {
      driver.simulateMenuSelection(itemID: "tray", menuItemID: id)
    }
    driver.simulateMenuSelection(itemID: "custom", menuItemID: "open")
    daemon.trayCenter.pollEvents()
    #expect(
      daemon.panelQueue.drain() == [
        .show(id: "launcher"), .show(id: "launcher"), .toggle(id: "launcher"),
        .toggle(id: "launcher"),
      ])
    #expect(callback.withLock { $0 } == ["open"])
    #expect(!controller.isStopRequested)
  }
}
