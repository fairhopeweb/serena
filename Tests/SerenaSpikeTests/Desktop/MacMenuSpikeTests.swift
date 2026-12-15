#if os(macOS)
  import AppKit
  import Darwin
  import SerenaHostSPI
  import SerenaMacShell
  import Testing

  @Suite("Native desktop menu tracking")
  struct MacMenuSpikeTests {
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
  }
#endif
