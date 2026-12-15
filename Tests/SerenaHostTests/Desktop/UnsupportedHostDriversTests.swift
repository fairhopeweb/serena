import SerenaCore
import SerenaHostSPI
import Synchronization
import Testing

@Suite("Unsupported OS-Shell Drivers & Production Factory Defaults")
struct UnsupportedHostDriversTests {
  @Test("UnsupportedSystemTrayDriver refuses installation and emits no events")
  func unsupportedSystemTrayDriver() {
    let driver = UnsupportedSystemTrayDriver()
    let wakeFired = Mutex(false)
    let spec = SystemTrayItemSpec(
      id: "main-tray",
      title: "Serena",
      menuItems: [SystemTrayMenuItem(id: "quit", title: "Quit")]
    )

    let installed = driver.install(spec: spec, wake: { wakeFired.withLock { $0 = true } })
    #expect(!installed)
    driver.update(spec: spec)
    #expect(driver.drainEvents().isEmpty)
    driver.remove(id: "main-tray")
    driver.shutdown()
    #expect(!wakeFired.withLock { $0 })

    let center = SystemTrayCenter(driver: driver)
    #expect(!center.install(spec: spec))
    #expect(center.pollEvents().isEmpty)
    center.shutdown()
  }

  @Test("UnsupportedGlobalShortcutDriver refuses registration and emits no events")
  func unsupportedGlobalShortcutDriver() {
    let driver = UnsupportedGlobalShortcutDriver()
    let shortcut = GlobalShortcut(key: .k, modifiers: [.control, .shift])

    driver.setWakeHandler {}
    driver.activateModifierMonitoring()
    #expect(!driver.registerChord(id: 1, shortcut: shortcut))
    #expect(driver.checkConflict(for: shortcut) == nil)
    #expect(driver.drainNativeEvents().isEmpty)
    driver.unregisterChord(id: 1)
    driver.shutdown()

    let center = GlobalShortcutCenter(driver: driver)
    #expect(!center.register(id: "cmd.palette", shortcut: shortcut))
    #expect(center.checkConflict(for: shortcut, id: "cmd.palette") == nil)
    #expect(center.pollEvents(now: 1.0).isEmpty)
    center.shutdown()
  }

  @Test("UnsupportedOSNotificationDriver returns .unsupported and drains no responses")
  func unsupportedOSNotificationDriver() async {
    let driver = UnsupportedOSNotificationDriver()
    let wakeFired = Mutex(false)
    let spec = OSNotificationSpec(
      id: "notif-1",
      title: "Build Finished",
      body: "All checks passed",
      actions: [.button(id: "open", title: "Open")]
    )

    let directStatus = await driver.post(spec, wake: { wakeFired.withLock { $0 = true } })
    #expect(directStatus == .unsupported)
    #expect(driver.drainResponses().isEmpty)
    driver.shutdown()
    #expect(!wakeFired.withLock { $0 })

    let center = OSNotificationCenter(driver: driver)
    #expect(await center.post(spec) == .unsupported)
    #expect(center.pollResponses().isEmpty)
    center.shutdown()
  }

  @Test("UnsupportedCredentialStore throws .unavailable on all operations")
  func unsupportedCredentialStore() async {
    let store = UnsupportedCredentialStore(reason: "No native keychain")
    let expected = CredentialStoreError.unavailable("No native keychain")

    await #expect(throws: expected) {
      try await store.setSecret([1, 2, 3], service: "serena.app", account: "token")
    }
    await #expect(throws: expected) {
      _ = try await store.getSecret(service: "serena.app", account: "token")
    }
    await #expect(throws: expected) {
      try await store.deleteSecret(service: "serena.app", account: "token")
    }
    await #expect(throws: expected) {
      try await store.setPassword("secret", service: "serena.app", account: "token")
    }
    await #expect(throws: expected) {
      _ = try await store.getPassword(service: "serena.app", account: "token")
    }

    let defaultStore = UnsupportedCredentialStore()
    do {
      try await defaultStore.setSecret([9], service: "svc", account: "acct")
      Issue.record("Expected UnsupportedCredentialStore.setSecret to throw .unavailable")
    } catch let error {
      if case .unavailable(let detail) = error {
        #expect(!detail.isEmpty)
      } else {
        Issue.record("Unexpected error: \(error)")
      }
    }
  }

  @Test("UnsupportedNativeMenuDriver refuses menu installation and context menus")
  func unsupportedNativeMenuDriver() {
    let driver = UnsupportedNativeMenuDriver()
    let spec = NativeMenuSpec(items: [NativeMenuItem(id: "file.open", title: "Open")])
    let windowHandle = NativeSurfaceHandle(bitPattern: 0x1000)

    #expect(!driver.installMainMenu(spec, wake: nil))
    #expect(driver.showContextMenu(spec, in: windowHandle, at: SIMD2<Float>(10, 20)) == nil)
    #expect(driver.drainEvents().isEmpty)
    driver.shutdown()

    let center = NativeMenuCenter(driver: driver)
    #expect(!center.installMainMenu(spec))
    #expect(!center.showContextMenu(spec, in: windowHandle, at: SIMD2<Float>(10, 20)))
    #expect(center.pollEvents().isEmpty)
    center.shutdown()
  }

  @Test("UnsupportedFileDialogDriver returns .unavailable for open and save panels")
  func unsupportedFileDialogDriver() async {
    let driver = UnsupportedFileDialogDriver(reason: "Dialogs unsupported")
    let openResult = await driver.showOpenPanel(.files(title: "Open"))
    let saveResult = await driver.showSavePanel(SaveDialogSpec(title: "Save"))

    #expect(openResult == .unavailable("Dialogs unsupported"))
    #expect(saveResult == .unavailable("Dialogs unsupported"))

    let center = FileDialogCenter(driver: UnsupportedFileDialogDriver())
    if case .unavailable(let detail) = await center.openFiles(title: "Open") {
      #expect(!detail.isEmpty)
    } else {
      Issue.record("Expected .unavailable from UnsupportedFileDialogDriver")
    }
    if case .unavailable(let detail) = await center.saveFile(title: "Save") {
      #expect(!detail.isEmpty)
    } else {
      Issue.record("Expected .unavailable from UnsupportedFileDialogDriver")
    }
  }

  @Test("Local shell overrides leave unsupported defaults and other factories intact")
  func isolatedShellFactories() {
    let defaults = DesktopShellDriverRegistry.Factories()
    var overrides = defaults
    overrides.fileDialog = { MockFileDialogDriver() }
    overrides.desktopLauncher = { MockDesktopLauncherDriver() }

    #expect(FileDialogCenter(driver: overrides.fileDialog()).driver is MockFileDialogDriver)
    let services = OSDesktopServices(driver: overrides.desktopLauncher())
    #expect(services.driver is MockDesktopLauncherDriver)
    #expect(overrides.systemTray() is UnsupportedSystemTrayDriver)
    #expect(overrides.globalShortcut() is UnsupportedGlobalShortcutDriver)
    #expect(overrides.osNotification() is UnsupportedOSNotificationDriver)
    #expect(overrides.nativeMenu() is UnsupportedNativeMenuDriver)
    #expect(defaults.fileDialog() is UnsupportedFileDialogDriver)
    #expect(defaults.desktopLauncher() is UnsupportedDesktopLauncherDriver)
  }
}
