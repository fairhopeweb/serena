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

    @Test
    func editingKeysHaveOneOwner() async throws {
      try await #require(processExitsWith: .success) {
        _ = alarm(10)
        await MainActor.run { Self.checkEditRouting() }
      }
    }

    @MainActor
    private final class PasteResponder: NSObject, NSApplicationDelegate {
      var count = 0
      @objc func paste(_ sender: Any?) { count += 1 }
    }

    @MainActor
    private static func checkEditRouting() {
      let app = NSApplication.shared
      let driver = MacNativeMenuDriver()
      defer { driver.shutdown() }

      let edits: [(NativeMenuRole, String, UInt16)] = [
        (.undo, "z", 6), (.redo, "z", 6), (.cut, "x", 7),
        (.copy, "c", 8), (.paste, "v", 9), (.selectAll, "a", 0),
      ]
      let commands = edits.map { role, key, _ in
        NativeMenuItem(
          id: role.id, title: role.id, keyEquivalent: key, role: role,
          modifiers: role == .redo ? [.meta, .shift] : [.meta])
      }
      let custom = NativeMenuItem(
        id: "print", title: "Print", keyEquivalent: "p", modifiers: .meta)
      let spec = NativeMenuSpec(items: [
        .submenu(id: "app", title: "Notes", children: []),
        .submenu(id: "edit", title: "Edit", children: commands + [custom]),
      ])
      precondition(driver.installMainMenu(spec, wake: nil))
      guard let menu = app.mainMenu else { preconditionFailure("No main menu") }

      func press(_ key: String, _ code: UInt16, shift: Bool = false) {
        let character = shift ? key.uppercased() : key
        guard
          let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: shift ? [.command, .shift] : .command,
            timestamp: 1, windowNumber: 0, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)
        else { preconditionFailure("No key event") }
        precondition(menu.performKeyEquivalent(with: event))
      }

      for (role, key, code) in edits {
        press(key, code, shift: role == .redo)
        press(key, code, shift: role == .redo)
        precondition(driver.drainEvents().isEmpty)
        for _ in 0..<2 {
          precondition(driver.performItemForTesting(id: role.id))
          precondition(driver.drainEvents() == [.itemSelected(id: role.id)])
        }
      }
      press("p", 35)
      precondition(driver.drainEvents() == [.itemSelected(id: custom.id)])

      let responder = PasteResponder()
      app.delegate = responder
      press("v", 9)
      precondition(driver.performItemForTesting(id: NativeMenuRole.paste.id))
      precondition(responder.count == 2 && driver.drainEvents().isEmpty)
      app.delegate = nil

      guard let edit = menu.item(withTitle: "Edit")?.submenu,
        let paste = edit.item(withTitle: NativeMenuRole.paste.id),
        let redo = edit.item(withTitle: NativeMenuRole.redo.id)
      else { preconditionFailure("Missing Edit commands") }
      checkRootDispatch(menu, edit: edit, paste: paste)
      press("v", 9)
      precondition(driver.drainEvents().isEmpty)

      // Both alternate bindings perform the same edit on the SDL path.
      paste.keyEquivalent = "V"
      paste.keyEquivalentModifierMask = [.command, .shift]
      press("v", 9, shift: true)
      redo.keyEquivalentModifierMask = .command
      redo.keyEquivalent = "y"
      press("y", 16)
      precondition(driver.drainEvents().isEmpty)
      precondition(driver.performItemForTesting(id: NativeMenuRole.redo.id))
      precondition(driver.drainEvents() == [.itemSelected(id: NativeMenuRole.redo.id)])

      // A shortcut outside the editor's key map needs a menu command.
      paste.keyEquivalentModifierMask = .command
      paste.keyEquivalent = "k"
      press("k", 40)
      precondition(driver.drainEvents() == [.itemSelected(id: NativeMenuRole.paste.id)])
    }

    /// AppKit can look up a nested command directly from the root menu. Force that path by
    /// hosting Paste in a plain submenu with no key-equivalent override of its own.
    @MainActor
    private static func checkRootDispatch(_ menu: NSMenu, edit: NSMenu, paste: NSMenuItem) {
      let plain = NSMenu(title: "More")
      edit.removeItem(paste)
      plain.addItem(paste)
      menu.addItem(withTitle: plain.title, action: nil, keyEquivalent: "").submenu = plain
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
