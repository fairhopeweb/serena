import SerenaCore
import SerenaGPU
import SerenaHost
import SerenaLayout
import Synchronization
import Testing

@Suite("Phase 39 Native Desktop OS Shell Leaves (SerenaHost)")
struct Phase39DesktopShellTests {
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

  @Test("LinuxFileDialogDriver builds shell-injection-safe zenity/kdialog argv & parses stdout")
  func linuxFileDialogArgBuilders() {
    let hostileTitle = "Open; rm -rf / $(whoami) `id`\n\r"
    let spec = OpenDialogSpec(
      title: hostileTitle,
      defaultDirectory: "/tmp/dir with spaces",
      filters: [FileDialogFilter(name: "Docs", extensions: ["txt", "md"])],
      canChooseFiles: true,
      canChooseDirectories: false,
      allowsMultipleSelection: true
    )

    let zenityArgs = LinuxFileDialogDriver.buildZenityOpenArguments(spec)
    #expect(zenityArgs.contains("--file-selection"))
    #expect(zenityArgs.contains("--multiple"))
    #expect(zenityArgs.contains("--separator=\(LinuxFileDialogDriver.zenityPathSeparator)"))
    #expect(zenityArgs.contains("--filename=/tmp/dir with spaces/"))
    #expect(zenityArgs.contains("--file-filter=Docs | *.txt *.md"))
    // Hostile payload stays confined inside a single argv option without control chars.
    let titleArg = zenityArgs.first { $0.hasPrefix("--title=") }
    #expect(titleArg == "--title=Open; rm -rf / $(whoami) `id`")

    let kdialogOpen = LinuxFileDialogDriver.buildKDialogOpenArguments(spec)
    #expect(kdialogOpen.contains("--getopenfilename"))
    #expect(kdialogOpen.contains("--multiple"))
    #expect(kdialogOpen.contains("--separate-output"))
    #expect(kdialogOpen.contains("--"))
    if let dashIdx = kdialogOpen.firstIndex(of: "--") {
      #expect(kdialogOpen[dashIdx + 1] == "/tmp/dir with spaces")
    }

    let folderSpec = OpenDialogSpec.folder(title: "Folder", defaultDirectory: "/var/tmp")
    #expect(LinuxFileDialogDriver.buildZenityOpenArguments(folderSpec).contains("--directory"))
    #expect(
      LinuxFileDialogDriver.buildKDialogOpenArguments(folderSpec).contains("--getexistingdirectory")
    )

    let saveSpec = SaveDialogSpec(
      title: "Save",
      defaultDirectory: "/tmp/out",
      defaultFilename: "data.json",
      filters: [FileDialogFilter(name: "JSON", extensions: ["json"])]
    )
    let zenitySave = LinuxFileDialogDriver.buildZenitySaveArguments(saveSpec)
    #expect(zenitySave.contains("--save"))
    #expect(zenitySave.contains("--confirm-overwrite"))
    #expect(zenitySave.contains("--filename=/tmp/out/data.json"))

    // Traversal filename with slashes is rejected from defaultFilename composition.
    let badSave = SaveDialogSpec(defaultDirectory: "/tmp", defaultFilename: "../../etc/passwd")
    let badZenity = LinuxFileDialogDriver.buildZenitySaveArguments(badSave)
    #expect(badZenity.contains("--filename=/tmp/"))

    let sep = LinuxFileDialogDriver.zenityPathSeparator
    let parsed = LinuxFileDialogDriver.parseSelectedPaths(
      "/tmp/a b.txt\(sep)/tmp/c;d.md\n", separator: sep
    )
    #expect(parsed == ["/tmp/a b.txt", "/tmp/c;d.md"])

    let winFilter = Win32FileDialogDriver.buildWin32FilterUTF16([
      FileDialogFilter(name: "Text", extensions: ["txt", "md"])
    ])
    #expect(winFilter.suffix(2) == [0, 0])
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

    let ctxSpec = NativeMenuSpec(items: [NativeMenuItem(id: "ctx.copy", title: "Copy")])
    let winHandle = NativeSurfaceHandle(bitPattern: 0x1000)
    #expect(
      center.showContextMenu(
        ctxSpec,
        in: winHandle,
        at: SIMD2(40, 80),
        handlers: ["ctx.copy": { firedIDs.withLock { $0.append("ctx.copy") } }]
      )
    )
    #expect(!center.showContextMenu(ctxSpec, in: winHandle, at: SIMD2(.nan, 10)))
    #expect(mock.contextMenuRequests.count == 1)

    mock.simulateItemSelected(id: "file.open")
    mock.simulateItemSelected(id: "ctx.copy")
    #expect(wakeCount.withLock { $0 } == 2)

    let drained = center.pollEvents()
    #expect(drained == [.itemSelected(id: "file.open"), .itemSelected(id: "ctx.copy")])
    #expect(firedIDs.withLock { $0 } == ["file.open", "ctx.copy"])

    center.shutdown()
    #expect(mock.shutdownCount == 1)
  }
}

extension Phase39DesktopShellTests {
  // MARK: - DragOutCenter

  @Test("DragOutCenter dispatches file/text drags & rejects empty or non-finite requests")
  func dragOutCenterValidationAndDispatch() {
    let mock = MockDragOutDriver()
    let center = DragOutCenter(driver: mock)
    let win = NativeSurfaceHandle(bitPattern: 0x2000)

    #expect(center.dragFiles([], in: win, at: SIMD2(10, 20)) == .emptyPayload)
    #expect(center.dragFiles(["", "bad\0path"], in: win, at: SIMD2(10, 20)) == .emptyPayload)
    #expect(center.dragText("", in: win, at: SIMD2(10, 20)) == .emptyPayload)

    #expect(center.dragFiles(["/tmp/a.png", "/tmp/b.png"], in: win, at: SIMD2(12, 34)) == .started)
    #expect(center.dragText("hello world", in: win, at: SIMD2(50, 60)) == .started)
    #expect(mock.recordedRequests.count == 2)
    #expect(mock.recordedRequests[0].payload == .files(["/tmp/a.png", "/tmp/b.png"]))
    #expect(mock.recordedRequests[1].payload == .text("hello world"))

    let nanRes = center.dragText("bad-pos", in: win, at: SIMD2(.nan, 0))
    if case .failed = nanRes {
      #expect(true)
    } else {
      Issue.record("Expected non-finite drag position to fail")
    }
  }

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

    let linuxArgs = LinuxOSNotificationDriver.buildNotifySendArguments(spec, appName: "Serena")
    #expect(linuxArgs.contains("--app-name=Serena"))
    #expect(linuxArgs.contains("--action=mark-read=Mark Read"))
    #expect(linuxArgs.contains("--action=reply=Reply"))
    #expect(linuxArgs.contains("--"))
    #expect(linuxArgs.contains("New Message"))
    #expect(linuxArgs.contains("From Ada\nReady for release?"))

    #if os(macOS)
      // Unbundled swift test executable MUST safely return .unbundledExecutable with zero crash.
      let macDriver = MacOSNotificationDriver()
      #expect(!macDriver.isBundledApp)
      let macStatus = await macDriver.post(spec, wake: nil)
      #expect(macStatus == .unbundledExecutable)
      #expect(macDriver.drainResponses().isEmpty)
      macDriver.shutdown()
    #endif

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

    #expect(SystemDesktopLauncherDriver.parentDirectory(for: "/a/b/c.txt") == "/a/b")
    #expect(SystemDesktopLauncherDriver.parentDirectory(for: "/rootfile") == "/")
    #expect(SystemDesktopLauncherDriver.parentDirectory(for: "local.txt") == ".")
  }

  // MARK: - InMemoryCredentialStore & LinuxSecretStore Argv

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

    // Linux secret-tool args include `--` option termination and never contain secret material.
    let storeArgs = LinuxSecretStore.buildStoreArguments(service: "serena", account: "dev")
    #expect(
      storeArgs == ["store", "--label=serena:dev", "--", "service", "serena", "account", "dev"]
    )
    #expect(
      LinuxSecretStore.buildLookupArguments(service: "serena", account: "dev")
        == ["lookup", "--", "service", "serena", "account", "dev"]
    )
    #expect(
      LinuxSecretStore.buildClearArguments(service: "serena", account: "dev")
        == ["clear", "--", "service", "serena", "account", "dev"]
    )
  }

  // MARK: - Window Frame Autosave & Fullscreen State (HeadlessHost & SDL3WindowHost)

  @Test("HeadlessHost and dummy SDL3WindowHost track frameAutosaveName and fullscreen state")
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

    if let sdlHost = try? SDL3WindowHost(
      config: WindowConfig(title: "Dummy", width: 320, height: 240, visible: false),
      visible: false,
      videoDriverOverride: "dummy"
    ) {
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
}
