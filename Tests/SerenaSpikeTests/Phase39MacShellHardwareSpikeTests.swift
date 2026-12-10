import Serena
import Synchronization
import Testing

@Suite("Phase 39 Native Desktop OS Shell Hardware Spike")
struct Phase39MacShellHardwareSpikeTests {
  @Test("Umbrella Serena exports Phase 39 OS shell services & declarative modifiers")
  func umbrellaExportsPhase39ShellAPIs() async throws {
    let dialogs = FileDialogCenter(driver: MockFileDialogDriver(defaultOpenResult: .cancelled))
    #expect(await dialogs.openFiles().isCancelled)

    let menus = NativeMenuCenter(driver: MockNativeMenuDriver())
    #expect(menus.installMainMenu(NativeMenuSpec(items: [])))
    menus.shutdown()

    let drag = DragOutCenter(driver: MockDragOutDriver())
    #expect(drag.dragText("hello", in: NativeSurfaceHandle(bitPattern: 1), at: .zero) == .started)

    let notifs = OSNotificationCenter(driver: MockOSNotificationDriver())
    let delivered = await notifs.post(OSNotificationSpec(id: "id", title: "Title"))
    #expect(delivered == .delivered)
    notifs.shutdown()

    let desktop = OSDesktopServices(driver: MockDesktopLauncherDriver())
    #expect(await desktop.openURL("https://swift.org") == .launched)

    let creds = InMemoryCredentialStore()
    try await creds.setPassword("pw", service: "svc", account: "acct")
    #expect(try await creds.getPassword(service: "svc", account: "acct") == "pw")
  }

  #if os(macOS)
    @Test("macOS hardware proof: native NSMenu creation & real action event draining")
    func macNativeMenuCreationAndEventDrainingProof() async {
      let wakeCount = Mutex(0)
      let result: (installed: Bool, performed: Bool, events: [NativeMenuEvent]) =
        await MainActor.run {
          let driver = MacNativeMenuDriver()
          defer { driver.shutdown() }
          let spec = NativeMenuSpec(items: [
            .submenu(
              id: "app",
              title: "SerenaSpike",
              children: [
                NativeMenuItem(
                  id: "app.about", title: "About Serena", keyEquivalent: "", modifiers: []
                )
              ]
            ),
            .submenu(
              id: "file",
              title: "File",
              children: [
                NativeMenuItem(
                  id: "file.save", title: "Save", keyEquivalent: "s", modifiers: [.meta]
                ),
                .separator(id: "file.sep"),
                .submenu(
                  id: "file.export",
                  title: "Export",
                  children: [
                    NativeMenuItem(
                      id: "file.export.png", title: "PNG", keyEquivalent: "e",
                      modifiers: [.meta, .shift], isChecked: true
                    )
                  ]
                ),
              ]
            ),
          ])
          let installed = driver.installMainMenu(spec) {
            wakeCount.withLock { $0 += 1 }
          }
          let performed = driver.performItemForTesting(id: "file.export.png")
          let events = driver.drainEvents()
          return (installed, performed, events)
        }
      #expect(result.installed)
      #expect(result.performed)
      #expect(result.events == [.itemSelected(id: "file.export.png")])
      #expect(wakeCount.withLock { $0 } == 1)
    }

    @Test("macOS hardware proof: window frame autosave & fullscreen query on real hidden panel")
    func macWindowAutosaveAndFullscreenQueryProof() async {
      let outcome: (created: Bool, autosaveSet: Bool, autosaveCleared: Bool, isFS: Bool) =
        await MainActor.run {
          guard
            let panel = MacPanelBridge.createNativePanel(
              frame: LayoutRect(x: 100, y: 100, width: 220, height: 140),
              spec: .commandPalette
            )
          else {
            return (false, false, false, true)
          }
          defer { MacPanelBridge.destroyNativePanel(panel) }

          let autosaveSet = MacShellBridge.setWindowFrameAutosaveName(
            "SerenaPhase39SpikePanel", on: panel
          )
          let isFS = MacShellBridge.isWindowFullScreen(panel)
          let autosaveCleared = MacShellBridge.setWindowFrameAutosaveName("", on: panel)
          return (true, autosaveSet, autosaveCleared, isFS)
        }
      #expect(outcome.created)
      #expect(outcome.autosaveSet)
      #expect(outcome.autosaveCleared)
      #expect(!outcome.isFS)

      // Null handles are safely rejected without crashing.
      let nullHandle = NativeSurfaceHandle(bitPattern: 0)
      #expect(!MacShellBridge.setWindowFrameAutosaveName("NullTest", on: nullHandle))
      #expect(!MacShellBridge.toggleWindowFullScreen(on: nullHandle))
      #expect(!MacShellBridge.isWindowFullScreen(nullHandle))
    }

    @Test("macOS hardware proof: unbundled UNUserNotificationCenter returns unbundled safely")
    func macUnbundledNotificationGuardProof() async {
      #expect(!MacShellBridge.isAppBundledForNotifications)
      let driver = MacOSNotificationDriver()
      defer { driver.shutdown() }
      #expect(!driver.isBundledApp)

      let spec = OSNotificationSpec(
        id: "p39-spike",
        title: "Spike Notification",
        body: "Must never throw NSInternalInconsistencyException in CLI tests",
        actions: [.textInput(id: "reply", title: "Reply", placeholder: "Message...")]
      )
      let status = await driver.post(spec, wake: nil)
      #expect(status == .unbundledExecutable)
      #expect(driver.drainResponses().isEmpty)
    }

    @Test("macOS hardware proof: Keychain C-ABI rejects invalid/empty args without GUI prompt")
    func macKeychainInvalidArgsAndURLDefenseProof() async {
      #expect(
        MacShellBridge.keychainSet(service: "", account: "acct", secret: [1, 2, 3]) == .invalidArgs
      )
      #expect(
        MacShellBridge.keychainSet(service: "svc", account: "", secret: [1, 2, 3]) == .invalidArgs
      )
      #expect(
        MacShellBridge.keychainSet(service: "bad\0svc", account: "acct", secret: [1])
          == .invalidArgs
      )
      let getEmpty = MacShellBridge.keychainGet(service: "", account: "acct")
      #expect(getEmpty.status == .invalidArgs && getEmpty.bytes == nil)
      #expect(MacShellBridge.keychainDelete(service: "", account: "") == .invalidArgs)

      // High-level MacKeychainStore mirrors invalidIdentifier without invoking Security UI.
      let store = MacKeychainStore()
      await #expect(throws: CredentialStoreError.invalidIdentifier) {
        try await store.setSecret([0x41], service: "", account: "acct")
      }
      await #expect(throws: CredentialStoreError.invalidIdentifier) {
        try await store.deleteSecret(service: "svc", account: "")
      }

      // Workspace URL sanitizer defense-in-depth at C boundary.
      #expect(!MacShellBridge.workspaceOpenURL(""))
      #expect(!MacShellBridge.workspaceOpenURL("javascript:alert(1)"))
      #expect(!MacShellBridge.workspaceOpenPath(""))
      #expect(!MacShellBridge.workspaceRevealPath(""))
    }

    @Test("B2: macOS C workspace URL validator accepts UTF-8 URLs & rejects file:// & C1 controls")
    func macWorkspaceURLValidatorUTF8AndC1GuardProof() {
      #expect(MacShellBridge.validateWorkspaceExternalURL("https://example.com/日本語"))
      #expect(MacShellBridge.validateWorkspaceExternalURL("https://example.com/Ü"))
      #expect(MacShellBridge.validateWorkspaceExternalURL("http://example.com/path?q=1"))
      #expect(MacShellBridge.validateWorkspaceExternalURL("mailto:team@example.com"))

      #expect(!MacShellBridge.validateWorkspaceExternalURL("file:///etc/passwd"))
      #expect(!MacShellBridge.validateWorkspaceExternalURL("FILE:///tmp/test"))
      #expect(!MacShellBridge.validateWorkspaceExternalURL("https://example.com/\u{0085}"))
      #expect(!MacShellBridge.validateWorkspaceExternalURL("https://example.com/\u{009B}31m"))
      #expect(!MacShellBridge.validateWorkspaceExternalURL("javascript:alert(1)"))
      #expect(!MacShellBridge.validateWorkspaceExternalURL(""))
    }

    @Test("B3: macOS notification categories preserve prior registrations with bounded cap 64")
    func macNotificationCategoryPreservationProof() {
      let driver = MacOSNotificationDriver()
      defer { driver.shutdown() }

      let btn = OSNotificationAction.button(id: "ok", title: "OK")
      let reply = OSNotificationAction.textInput(id: "reply", title: "Reply", placeholder: "Hi")

      let c1 = driver.registerCategoryForTesting(
        OSNotificationSpec(id: "n1", title: "T1", categoryID: "cat.alpha", actions: [btn])
      )
      let c2 = driver.registerCategoryForTesting(
        OSNotificationSpec(id: "n2", title: "T2", categoryID: "cat.beta", actions: [reply])
      )
      // Nil categoryID falls back to notification ID and preserves prior categories.
      let c3 = driver.registerCategoryForTesting(
        OSNotificationSpec(id: "notif.gamma", title: "T3", categoryID: nil, actions: [btn])
      )
      let c4 = driver.registerCategoryForTesting(
        OSNotificationSpec(id: "notif.delta", title: "T4", categoryID: nil, actions: [reply])
      )
      // Updating existing category does not duplicate count.
      let c4Updated = driver.registerCategoryForTesting(
        OSNotificationSpec(id: "n5", title: "T5", categoryID: "cat.alpha", actions: [btn, reply])
      )

      #expect(c1 == 1)
      #expect(c2 == 2)
      #expect(c3 == 3)
      #expect(c4 == 4)
      #expect(c4Updated == 4)

      // Exceeding cap 64 remains bounded at 64.
      var finalCount = c4Updated
      for idx in 0..<72 {
        finalCount = driver.registerCategoryForTesting(
          OSNotificationSpec(id: "cap-\(idx)", title: "Cap", actions: [btn])
        )
      }
      #expect(finalCount == 64)
    }

    @Test("B1: Multi-thread menu/notification wake callbacks racing shutdown/deinit never UAF")
    func macMenuAndNotifyWakeVsDestroyRaceStressProof() async {
      let wakeHits = Mutex(0)

      // 1. Race MacOSNotificationDriver wake callbacks against concurrent shutdown() / deinit.
      for iter in 0..<24 {
        let driver = MacOSNotificationDriver()
        driver.setWakeForTesting {
          wakeHits.withLock { $0 += 1 }
        }
        await withTaskGroup(of: Void.self) { group in
          for worker in 0..<4 {
            group.addTask {
              for step in 0..<20 {
                _ = driver.simulateResponseForTesting(
                  notificationID: "n-\(iter)-\(worker)-\(step)",
                  actionID: "act"
                )
              }
            }
          }
          group.addTask {
            try? await Task.sleep(for: .microseconds(100))
            driver.shutdown()
          }
        }
        driver.shutdown()
      }

      // 2. Race MacNativeMenuDriver wake callbacks against concurrent off-main-thread teardown.
      for iter in 0..<12 {
        let driver = MacNativeMenuDriver()
        let installed = await MainActor.run {
          let spec = NativeMenuSpec(items: [
            .submenu(
              id: "stress-\(iter)",
              title: "Stress",
              children: [NativeMenuItem(id: "stress.item", title: "Ping")]
            )
          ])
          return driver.installMainMenu(spec) {
            wakeHits.withLock { $0 += 1 }
          }
        }
        #expect(installed)
        await withTaskGroup(of: Void.self) { group in
          for worker in 0..<4 {
            group.addTask {
              for step in 0..<20 {
                _ = driver.simulateItemForTesting(id: "item-\(worker)-\(step)")
              }
            }
          }
          group.addTask {
            try? await Task.sleep(for: .microseconds(100))
            driver.shutdown()
          }
        }
        driver.shutdown()
      }

      // Drain any main-RunLoop deferred NSMenu cleanup blocks cleanly on Thread 0.
      await MainActor.run {
        _ = MacPanelBridge.waitAppEvents(timeoutMilliseconds: 10)
      }
      #expect(wakeHits.withLock { $0 } > 0)
    }
  #endif
}
