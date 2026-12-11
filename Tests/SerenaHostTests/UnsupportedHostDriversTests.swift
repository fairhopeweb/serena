import SerenaCore
import Synchronization
import Testing

@testable import SerenaHost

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
    #expect(!driver.showContextMenu(spec, in: windowHandle, at: SIMD2<Float>(10, 20)))
    #expect(driver.drainEvents().isEmpty)
    driver.shutdown()

    let center = NativeMenuCenter(driver: driver)
    #expect(!center.installMainMenu(spec))
    #expect(!center.showContextMenu(spec, in: windowHandle, at: SIMD2<Float>(10, 20)))
    #expect(center.pollEvents().isEmpty)
    center.shutdown()
  }

  @Test("UnsupportedDragOutDriver returns .unsupported without recording state")
  func unsupportedDragOutDriver() {
    let driver = UnsupportedDragOutDriver()
    let windowHandle = NativeSurfaceHandle(bitPattern: 0x2000)
    #expect(
      driver.beginDrag(.files(["/tmp/a.txt"]), in: windowHandle, at: SIMD2<Float>(4, 8))
        == .unsupported
    )
    #expect(
      driver.beginDrag(.text("hello"), in: windowHandle, at: SIMD2<Float>(4, 8)) == .unsupported
    )

    let center = DragOutCenter(driver: driver)
    #expect(
      center.dragFiles(["/tmp/a.txt"], in: windowHandle, at: SIMD2<Float>(4, 8)) == .unsupported
    )
    #expect(center.dragText("hello", in: windowHandle, at: SIMD2<Float>(4, 8)) == .unsupported)
    #expect(center.dragText("", in: windowHandle, at: SIMD2<Float>(4, 8)) == .emptyPayload)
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

  @Test("Production default factories never return Mock or InMemory test drivers")
  func productionFactoriesNeverReturnMocks() {
    let tray = SystemTrayDriverFactory.makeDefault()
    #expect(!(tray is MockSystemTrayDriver))
    #if os(macOS) && canImport(CSerenaMacDesktop)
      #expect(tray is MacSystemTrayDriver)
    #else
      #expect(tray is UnsupportedSystemTrayDriver)
    #endif

    let shortcuts = GlobalShortcutDriverFactory.makeDefault()
    #expect(!(shortcuts is MockGlobalShortcutDriver))
    #if os(macOS) && canImport(CSerenaMacDesktop)
      #expect(shortcuts is MacGlobalShortcutDriver)
    #else
      #expect(shortcuts is UnsupportedGlobalShortcutDriver)
    #endif

    let notifications = OSNotificationDriverFactory.makeDefault()
    #expect(!(notifications is MockOSNotificationDriver))
    #if os(macOS) && canImport(CSerenaMacDesktop)
      #expect(notifications is MacOSNotificationDriver)
    #elseif os(Linux)
      #expect(notifications is LinuxOSNotificationDriver)
    #else
      #expect(notifications is UnsupportedOSNotificationDriver)
    #endif

    let credentials = SecureCredentialStoreFactory.makeDefault()
    #expect(!(credentials is InMemoryCredentialStore))
    #if os(macOS) && canImport(CSerenaMacDesktop)
      #expect(credentials is MacKeychainStore)
    #elseif os(Linux)
      #expect(credentials is LinuxSecretStore)
    #else
      #expect(credentials is UnsupportedCredentialStore)
    #endif

    let menus = NativeMenuDriverFactory.makeDefault()
    #expect(!(menus is MockNativeMenuDriver))
    #if os(macOS) && canImport(CSerenaMacDesktop)
      #expect(menus is MacNativeMenuDriver)
    #else
      #expect(menus is UnsupportedNativeMenuDriver)
    #endif

    let dragOut = DragOutDriverFactory.makeDefault()
    #expect(!(dragOut is MockDragOutDriver))
    #if os(macOS) && canImport(CSerenaMacDesktop)
      #expect(dragOut is MacDragOutDriver)
    #else
      #expect(dragOut is UnsupportedDragOutDriver)
    #endif

    let dialogs = FileDialogDriverFactory.makeDefault()
    #expect(!(dialogs is MockFileDialogDriver))
    #if os(macOS) && canImport(CSerenaMacDesktop)
      #expect(dialogs is MacFileDialogDriver)
    #elseif os(Linux)
      #expect(dialogs is LinuxFileDialogDriver)
    #elseif os(Windows)
      #expect(dialogs is Win32FileDialogDriver)
    #else
      #expect(dialogs is UnsupportedFileDialogDriver)
    #endif
  }
}
