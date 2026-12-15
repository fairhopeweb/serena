#if os(macOS)
  import AppKit
  import Darwin
  import SerenaCore
  import SerenaDesktop
  import SerenaHostSPI
  import SerenaMacShell
  import SerenaUI
  import Synchronization
  import Testing

  @Suite("Native desktop menu tracking")
  struct MacMenuSpikeTests {
    /// Own the process-wide application and SDL queue only in the watchdog-bounded child.
    @Test(.enabled(if: SerenaConfiguration.environmentVariable("SERENA_MENU_SPIKE") == "1"))
    func nativeMenuTracking() async throws {
      try await #require(processExitsWith: .success) {
        _ = alarm(15)
        try await MainActor.run { try Self.exercise() }
      }
    }

    @Test
    func restoresWindowAndHelpMenus() async throws {
      try await #require(processExitsWith: .success) {
        _ = alarm(10)
        await MainActor.run { Self.checkMenuRestoration() }
      }
    }

    @MainActor
    private static func checkMenuRestoration() {
      let app = NSApplication.shared
      let bar = NSMenu()
      let windows = NSMenu(title: "Window")
      let help = NSMenu(title: "Help")
      for submenu in [NSMenu(title: "Notes"), windows, help] {
        bar.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "").submenu = submenu
      }
      app.mainMenu = bar
      app.windowsMenu = windows
      app.helpMenu = help
      let driver = MacNativeMenuDriver()
      let spec = NativeMenuSpec(items: [
        .submenu(id: "app", title: "Notes", children: []),
        NativeMenuItem(id: "windows", title: "Window", role: .windowsMenu),
        NativeMenuItem(id: "help", title: "Help", role: .helpMenu),
      ])
      for _ in 0..<2 {
        precondition(driver.installMainMenu(spec, wake: nil))
        precondition(app.windowsMenu != nil && app.windowsMenu !== windows)
        precondition(app.helpMenu != nil && app.helpMenu !== help)
      }
      driver.shutdown()
      precondition(app.mainMenu === bar)
      precondition(app.windowsMenu === windows && app.helpMenu === help)
    }

    @MainActor
    private final class Editor: NSResponder {
      var count = 0

      override func selectAll(_ sender: Any?) { count += 1 }
    }

    @MainActor
    private final class Watcher: NSObject {
      nonisolated let center = Mutex<NativeMenuCenter?>(nil)

      private func checkEditors(in bar: NSMenu) {
        guard let edit = bar.item(withTitle: "Edit")?.submenu,
          let driver = center.withLock({ $0?.driver })
        else { preconditionFailure("Missing Edit menu or driver") }
        let select = edit.indexOfItem(withTitle: "Select All")
        precondition(select >= 0)
        // AppKit's link is unretained. Keep both responders alive through restoration.
        let prior = unsafe NSApp.nextResponder
        let editor = Editor()
        withExtendedLifetime((prior, editor)) {
          unsafe NSApp.nextResponder = editor
          defer { unsafe NSApp.nextResponder = prior }
          edit.performActionForItem(at: select)
          precondition(editor.count == 1 && driver.drainEvents().isEmpty)
        }
        edit.performActionForItem(at: select)
        precondition(driver.drainEvents() == [.itemSelected(id: NativeMenuRole.selectAll.id)])
      }

      let controller = DesktopAppController()
      var observed = false

      @objc func tracking(_ note: Notification) {
        guard let menu = note.object as? NSMenu,
          menu.item(withTitle: "Serena Popup Probe") != nil
        else { return }
        precondition(Thread.isMainThread)
        observed = true
        guard let bar = NSApp.mainMenu, let services = NSApp.servicesMenu,
          let windows = NSApp.windowsMenu, let help = NSApp.helpMenu
        else { preconditionFailure("Missing main menu registrations") }
        precondition(bar.item(withTitle: "Window")?.submenu === windows)
        precondition(bar.item(withTitle: "Help")?.submenu === help)
        let children = bar.items.compactMap(\.submenu).flatMap(\.items)
        precondition(children.contains(where: { $0.submenu === services }))
        let view = bar.item(withTitle: "View")?.submenu
        let command = view?.items.first { $0.action == #selector(NSWindow.toggleFullScreen(_:)) }
        precondition(command != nil)

        checkEditors(in: bar)
        let cancel: @MainActor () -> Void = { menu.cancelTracking() }
        RunLoop.main.perform(inModes: [.eventTracking, .default]) { [controller] in
          MainActor.assumeIsolated { cancel() }
          controller.requestStop()
        }
      }
    }

    @MainActor
    private static func exercise() throws {
      let watcher = Watcher()
      let selected = Mutex(false)
      let notifications = NotificationCenter.default
      notifications.addObserver(
        watcher, selector: #selector(Watcher.tracking(_:)),
        name: NSMenu.didBeginTrackingNotification, object: nil)
      defer { notifications.removeObserver(watcher) }
      let hooks = DesktopLoopHooks(onPrimaryHostReady: { host, _ in
        precondition(pthread_main_np() == 0)
        let center = host.environment.nativeMenus
        watcher.center.withLock { $0 = center }
        let accepted = host.environment.showContextMenu(at: SIMD2(12, 12)) {
          CommandMenuItem("Serena Popup Probe") { selected.withLock { $0 = true } }
        }
        precondition(accepted)
      })
      let stats = try DesktopAppLauncher.runSingleWindow(
        title: "Serena Menu Probe", width: 210, height: 112,
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, enableAccessibility: false, maxDurationSeconds: 8),
        hooks: hooks, controller: watcher.controller
      ) { Text("Popup probe") }
      precondition(stats.windowsOpened == 1)
      precondition(watcher.observed && !selected.withLock({ $0 }))
    }
  }
#endif
