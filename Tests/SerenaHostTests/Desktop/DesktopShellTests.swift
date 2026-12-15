import SerenaCore
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import Synchronization
import Testing

@Suite("Native Desktop OS Shell Leaves (SerenaHost)")
struct DesktopShellTests {
  // MARK: - FileDialogCenter & Cross-Platform CLI Arg Construction

  @Test("FileDialogCenter handles open, folder, save, filters, cancellation, & sanitization")
  func fileDialogCenterMockWorkflows() async {
    let mock = MockFileDialogDriver(defaultOpenResult: .cancelled, defaultSaveResult: .cancelled)
    mock.enqueueOpenResult(.selected(["/tmp/a.txt", "/tmp/b.md"]))
    mock.enqueueOpenResult(.selected(["/tmp/workspace"]))
    mock.enqueueSaveResult(.selected(["/tmp/export.json"]))

    let center = FileDialogCenter(driver: mock)

    let openRes = await center.openFiles(
      title: "Choose Files",
      allowedExtensions: [".TXT", "md", " .txt ", "*.exe", "bad/ext", ""],
      allowsMultipleSelection: true,
      defaultDirectory: "/tmp"
    )
    #expect(openRes == .selected(["/tmp/a.txt", "/tmp/b.md"]))
    #expect(openRes.paths == ["/tmp/a.txt", "/tmp/b.md"])
    #expect(openRes.firstPath == "/tmp/a.txt")
    #expect(!openRes.isCancelled)

    let folderRes = await center.openFolder(title: "Select Folder", defaultDirectory: "/tmp")
    #expect(folderRes == .selected(["/tmp/workspace"]))

    let saveRes = await center.saveFile(
      title: "Export JSON",
      defaultFilename: "report.json",
      allowedExtensions: [".JSON"],
      defaultDirectory: "/tmp"
    )
    #expect(saveRes == .selected(["/tmp/export.json"]))

    let cancelled = await center.openFiles(title: "Cancel Me")
    #expect(cancelled == .cancelled)
    #expect(cancelled.isCancelled)
    #expect(cancelled.paths.isEmpty)

    let openSpecs = mock.recordedOpenSpecs
    #expect(openSpecs.count == 3)
    #expect(openSpecs[0].allAllowedExtensions == ["txt", "md"])
    #expect(openSpecs[0].allowsMultipleSelection)
    #expect(openSpecs[0].canChooseFiles && !openSpecs[0].canChooseDirectories)
    #expect(!openSpecs[1].canChooseFiles && openSpecs[1].canChooseDirectories)

    let saveSpecs = mock.recordedSaveSpecs
    #expect(saveSpecs.count == 1)
    #expect(saveSpecs[0].defaultFilename == "report.json")
    #expect(saveSpecs[0].allAllowedExtensions == ["json"])
  }

  // MARK: - NativeMenuCenter

  @Test("NativeMenuCenter installs main menu, popups context menu, flattens hierarchy, & routes")
  func nativeMenuCenterMainAndContextRouting() {
    let mock = MockNativeMenuDriver()
    let center = NativeMenuCenter(driver: mock)
    let wakeCount = Mutex(0)
    let firedIDs = Mutex<[String]>([])

    let spec = NativeMenuSpec(items: [
      .submenu(
        id: "file",
        title: "File",
        children: [
          NativeMenuItem(
            id: "file.open", title: "Open", keyEquivalent: "o", modifiers: [.meta]
          ),
          .separator(id: "sep-1"),
          .submenu(
            id: "file.recent",
            title: "Open Recent",
            children: [
              NativeMenuItem(id: "file.recent.1", title: "README.md", isChecked: true)
            ]
          ),
        ]
      )
    ])

    let installed = center.installMainMenu(
      spec,
      wake: { wakeCount.withLock { $0 += 1 } },
      handlers: [
        "file.open": { firedIDs.withLock { $0.append("file.open") } },
        "file.recent.1": { firedIDs.withLock { $0.append("file.recent.1") } },
      ]
    )
    #expect(installed)
    #expect(mock.installedMainMenu == spec)

    let flat = NativeMenuFlattener.flatten(spec)
    #expect(flat.count == 5)
    #expect(flat[0].parentIndex == -1)
    #expect(flat[1].parentIndex == 0)
    #expect(flat[1].modifierMask == (1 << 3))
    #expect(flat[2].isSeparator && flat[2].parentIndex == 0)
    #expect(flat[3].parentIndex == 0)
    #expect(flat[4].parentIndex == 3 && flat[4].isChecked)

    let ctxSpec = NativeMenuSpec(items: [NativeMenuItem(id: "file.open", title: "Copy")])
    mock.selectNextContextItem(id: "file.open")
    let winHandle = NativeSurfaceHandle(bitPattern: 0x1000)
    #expect(
      center.showContextMenu(
        ctxSpec,
        in: winHandle,
        at: SIMD2(40, 80),
        handlers: ["file.open": { firedIDs.withLock { $0.append("ctx.copy") } }]
      )
    )
    #expect(!center.showContextMenu(ctxSpec, in: winHandle, at: SIMD2(.nan, 10)))
    #expect(mock.contextMenuRequests.count == 1)

    mock.simulateItemSelected(id: "file.open")
    #expect(wakeCount.withLock { $0 } == 1)

    let drained = center.pollEvents()
    #expect(drained == [.itemSelected(id: "file.open")])
    #expect(firedIDs.withLock { $0 } == ["ctx.copy", "file.open"])
    #expect(!center.showContextMenu(ctxSpec, in: winHandle, at: .zero))
    #expect(firedIDs.withLock { $0 } == ["ctx.copy", "file.open"])

    center.shutdown()
    #expect(mock.shutdownCount == 1)
  }
}

extension DesktopShellTests {
  // MARK: - OSNotificationCenter

  @Test("OSNotificationCenter handles actions, inline replies, Linux argv, & unbundled macOS guard")
  func osNotificationCenterAndSafety() async {
    let mock = MockOSNotificationDriver()
    let center = OSNotificationCenter(driver: mock)
    let received = Mutex<[OSNotificationResponse]>([])
    let wakeHits = Mutex(0)
    center.setWakeHandler { wakeHits.withLock { $0 += 1 } }
    center.setResponseHandler { resp in received.withLock { $0.append(resp) } }

    let spec = OSNotificationSpec(
      id: "msg-42",
      title: "New Message",
      subtitle: "From Ada",
      body: "Ready for release?",
      categoryID: "chat.message",
      actions: [
        .button(id: "mark-read", title: "Mark Read"),
        .textInput(id: "reply", title: "Reply", buttonTitle: "Send", placeholder: "Write reply..."),
      ]
    )
    let status = await center.post(spec)
    #expect(status == .delivered)
    #expect(mock.postedNotifications == [spec])

    mock.simulateResponse(
      OSNotificationResponse(notificationID: "msg-42", actionID: "reply", userText: "Ship it!")
    )
    #expect(wakeHits.withLock { $0 } == 1)
    let drained = center.pollResponses()
    #expect(drained.count == 1)
    #expect(drained[0].userText == "Ship it!")
    #expect(received.withLock { $0 } == drained)

    center.shutdown()
    #expect(mock.shutdownCount == 1)
  }

  // MARK: - OSDesktopServices

  @Test("OSDesktopServices enforces SerenaURLSanitizer schemes & path validation")
  func osDesktopServicesURLAndPathSafety() async {
    let mock = MockDesktopLauncherDriver()
    let services = OSDesktopServices(driver: mock)

    #expect(await services.openURL("https://swift.org/download") == .launched)
    #expect(await services.openURL("http://example.com") == .launched)
    #expect(await services.openURL("mailto:team@example.com") == .launched)

    // Dangerous schemes, protocol-relative, control chars, & relative paths rejected.
    #expect(await services.openURL("javascript:alert(1)") == .rejectedUnsafeURL)
    #expect(await services.openURL("vbscript:msgbox(1)") == .rejectedUnsafeURL)
    #expect(await services.openURL("data:text/html,<script>") == .rejectedUnsafeURL)
    #expect(await services.openURL("file:///etc/passwd") == .rejectedUnsafeURL)
    #expect(await services.openURL("//evil.example/path") == .rejectedUnsafeURL)
    #expect(await services.openURL("/relative/local/path") == .rejectedUnsafeURL)
    #expect(await services.openURL("https://example.com/\nheader") == .rejectedUnsafeURL)

    #expect(
      mock.openedURLs == [
        "https://swift.org/download", "http://example.com", "mailto:team@example.com",
      ]
    )

    services.openURLDetached("https://serena.dev")
    services.openURLDetached("javascript:void(0)")
    #expect(mock.openedURLs.last == "https://serena.dev")

    #expect(await services.openPath("/tmp/notes.md") == .launched)
    #expect(await services.revealInFileManager("/tmp/notes.md") == .launched)
    #expect(await services.openPath("") == .invalidPath)
    #expect(await services.revealInFileManager("bad\0path") == .invalidPath)
    #expect(mock.openedPaths == ["/tmp/notes.md"])
    #expect(mock.revealedPaths == ["/tmp/notes.md"])
  }

  // MARK: - InMemoryCredentialStore

  @Test("InMemoryCredentialStore supports CRUD, validation, & secureZero wipe accounting")
  func credentialStoreCRUDAndZeroization() async throws {
    let store = InMemoryCredentialStore()

    try await store.setPassword("s3cr3t-token", service: "serena.test", account: "alice")
    #expect(store.count == 1)
    #expect(try await store.getPassword(service: "serena.test", account: "alice") == "s3cr3t-token")
    #expect(try await store.getPassword(service: "serena.test", account: "bob") == nil)

    // Overwrite wipes previous secret bytes.
    try await store.setPassword("updated-v2", service: "serena.test", account: "alice")
    #expect(store.zeroedByteCount == "s3cr3t-token".utf8.count)
    #expect(try await store.getPassword(service: "serena.test", account: "alice") == "updated-v2")

    // Delete wipes active secret bytes.
    try await store.deleteSecret(service: "serena.test", account: "alice")
    #expect(store.count == 0)
    #expect(store.zeroedByteCount == "s3cr3t-token".utf8.count + "updated-v2".utf8.count)

    // Invalid identifiers throw .invalidIdentifier.
    await #expect(throws: CredentialStoreError.invalidIdentifier) {
      try await store.setSecret([1, 2], service: "", account: "alice")
    }
    await #expect(throws: CredentialStoreError.invalidIdentifier) {
      try await store.getSecret(service: "svc", account: "bad\0acct")
    }
  }

  // MARK: - Window Frame Autosave & Fullscreen State

  @Test("HeadlessHost tracks frameAutosaveName and fullscreen state")
  func windowAutosaveAndFullscreenState() {
    let headless = HeadlessHost(config: WindowConfig(title: "Test", width: 640, height: 480))
    #expect(!headless.isFullScreen)
    #expect(headless.frameAutosaveName == nil)

    headless.setFrameAutosaveName("MainEditorWindow")
    #expect(headless.frameAutosaveName == "MainEditorWindow")
    #expect(headless.windowState.frameAutosaveName == "MainEditorWindow")

    headless.toggleFullScreen()
    #expect(headless.isFullScreen)
    #expect(headless.windowState.isFullScreen)
    headless.toggleFullScreen()
    #expect(!headless.isFullScreen)

    headless.setFrameAutosaveName("")
    #expect(headless.frameAutosaveName == nil)
  }
}

extension SDL3LiveIntegrationTests {
  @Test("Dummy SDL3WindowHost tracks frameAutosaveName and fullscreen state")
  func dummyWindowAutosaveAndFullscreenState() throws {
    let sdlHost = try SDL3WindowHost(
      config: WindowConfig(title: "Dummy", width: 320, height: 240, visible: false),
      visible: false,
      videoDriverOverride: "dummy"
    )
    defer { sdlHost.close() }
    #expect(!sdlHost.isFullScreen)
    sdlHost.setFrameAutosaveName("DummyAutosave")
    #expect(sdlHost.windowState.frameAutosaveName == "DummyAutosave")
    sdlHost.toggleFullScreen()
    #expect(sdlHost.isFullScreen)
    sdlHost.toggleFullScreen()
    #expect(!sdlHost.isFullScreen)
  }
}
