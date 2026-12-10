import Synchronization
import Testing

@testable import SerenaHost

@Suite("Phase 39 Review Blocker Regressions (SerenaHost)")
struct Phase39DesktopShellRegressionTests {
  // MARK: - B4: Linux CLI Option & Delimiter Injection Guards

  @Test("B4: LinuxSecretStore, xdg-open, and FileDialogFilter neutralize option/delimiter vectors")
  func linuxCLIOptionAndDelimiterInjectionGuards() {
    // 1. Leading-dash service & account arguments stay after `--` terminator.
    let storeArgs = LinuxSecretStore.buildStoreArguments(
      service: "--collection=evil", account: "-h"
    )
    let storeDash = storeArgs.firstIndex(of: "--")
    let storeSvc = storeArgs.firstIndex(of: "service")
    #expect(storeDash != nil && storeSvc != nil && storeDash! < storeSvc!)
    #expect(storeArgs.contains("--collection=evil"))
    #expect(storeArgs.contains("-h"))

    let lookupArgs = LinuxSecretStore.buildLookupArguments(
      service: "--collection=evil", account: "-h"
    )
    #expect(lookupArgs == ["lookup", "--", "service", "--collection=evil", "account", "-h"])

    let clearArgs = LinuxSecretStore.buildClearArguments(
      service: "--collection=evil", account: "-h"
    )
    #expect(clearArgs == ["clear", "--", "service", "--collection=evil", "account", "-h"])

    // 2. Leading-dash local paths passed to xdg-open are prefixed with "./".
    #expect(
      SystemDesktopLauncherDriver.buildLinuxXDGOpenArguments(target: "-report.pdf")
        == ["./-report.pdf"]
    )
    #expect(
      SystemDesktopLauncherDriver.buildLinuxXDGOpenArguments(target: "--manual")
        == ["./--manual"]
    )
    #expect(
      SystemDesktopLauncherDriver.buildLinuxXDGOpenArguments(target: "https://swift.org")
        == ["https://swift.org"]
    )
    #expect(
      SystemDesktopLauncherDriver.buildLinuxXDGOpenArguments(target: "/tmp/file.pdf")
        == ["/tmp/file.pdf"]
    )

    // 3. FileDialogFilter strips control chars & zenity filter builder strips "|" from labels.
    let hostileFilter = FileDialogFilter(
      name: "Docs | *.sh\n\r\u{0007}\u{007F}",
      extensions: ["txt", "md"]
    )
    #expect(!hostileFilter.name.contains("\n"))
    #expect(!hostileFilter.name.contains("\r"))
    #expect(!hostileFilter.name.contains("\u{0007}"))
    #expect(!hostileFilter.name.contains("\u{007F}"))

    let zenityArgs = LinuxFileDialogDriver.buildZenityOpenArguments(
      OpenDialogSpec(filters: [hostileFilter])
    )
    let filterArg = zenityArgs.first { $0.hasPrefix("--file-filter=") }
    #expect(filterArg != nil)
    if let filterArg {
      let pipeCount = filterArg.filter { $0 == "|" }.count
      #expect(pipeCount == 1)
      #expect(filterArg.hasSuffix(" | *.txt *.md"))
    }

    // Label consisting solely of pipes/whitespace falls back to glob string.
    let pipeOnly = FileDialogFilter(name: " ||| ", extensions: ["json"])
    let fallbackArgs = LinuxFileDialogDriver.buildZenityOpenArguments(
      OpenDialogSpec(filters: [pipeOnly])
    )
    #expect(fallbackArgs.contains("--file-filter=*.json | *.json"))
  }

  // MARK: - B5: Bundled SDL3 SDL_SetWindowFullscreen Export

  #if BundledSDL3
    @Test("B5: Bundled SDL3 resolves SDL_SetWindowFullscreen symbol non-nil")
    func bundledSDL3ResolvesSetWindowFullscreen() throws {
      #expect(SDL3LibraryBox.isBundledStaticAvailable)
      let driver = try SDL3Driver.acquire(videoDriverOverride: "dummy")
      defer { driver.release() }
      #expect(unsafe driver.procs.setWindowFullscreen != nil)
    }
  #endif

  // MARK: - B6: Win32 OPENFILENAMEW UTF-16 Buffer Decoding (All Platforms)

  @Test("B6: Win32FileDialogDriver.decodeWin32Paths handles single, multi, and root-drive buffers")
  func win32DecodePathsAcrossSingleMultiAndRootDrive() {
    func utf16Buffer(_ segments: [String]) -> [UInt16] {
      var units: [UInt16] = []
      for seg in segments {
        units.append(contentsOf: seg.utf16)
        units.append(0)
      }
      units.append(0)
      return units
    }

    // Single file selection.
    let single = utf16Buffer(["C:\\Users\\ada\\notes.txt"])
    #expect(
      Win32FileDialogDriver.decodeWin32Paths(single, allowMulti: false)
        == ["C:\\Users\\ada\\notes.txt"]
    )
    #expect(
      Win32FileDialogDriver.decodeWin32Paths(single, allowMulti: true)
        == ["C:\\Users\\ada\\notes.txt"]
    )

    // Multi-file selection inside a subdirectory.
    let multiSubdir = utf16Buffer(["C:\\Users\\ada", "alpha.txt", "beta.md"])
    #expect(
      Win32FileDialogDriver.decodeWin32Paths(multiSubdir, allowMulti: true)
        == ["C:\\Users\\ada\\alpha.txt", "C:\\Users\\ada\\beta.md"]
    )

    // Multi-file selection inside a root drive ("C:\") must not produce "C:\\file.txt".
    let multiRoot = utf16Buffer(["C:\\", "autoexec.bat", "readme.txt"])
    #expect(
      Win32FileDialogDriver.decodeWin32Paths(multiRoot, allowMulti: true)
        == ["C:\\autoexec.bat", "C:\\readme.txt"]
    )

    // Empty buffer yields empty list.
    #expect(Win32FileDialogDriver.decodeWin32Paths([0, 0], allowMulti: true).isEmpty)
  }

  // MARK: - B8: LinuxOSNotificationDriver appName Sanitization & Wake Outside Mutex

  @Test("B8: LinuxOSNotificationDriver sanitizes appName & invokes wake outside mutex")
  func linuxNotificationAppNameAndWakeDelivery() {
    let driver = LinuxOSNotificationDriver(appName: "My\nApp\0\u{0007}\u{007F} ")
    #expect(driver.appName == "MyApp")

    let fallback = LinuxOSNotificationDriver(appName: "\n\r\t\0")
    #expect(fallback.appName == "Serena")

    let args = LinuxOSNotificationDriver.buildNotifySendArguments(
      OSNotificationSpec(id: "n1", title: "Hello"),
      appName: "Evil\n--urgency=critical\0"
    )
    #expect(args.first == "--app-name=Evil--urgency=critical")

    // Calling drainResponses() INSIDE wake verifies wake is invoked strictly outside the lock.
    let drainedInWake = Mutex<[OSNotificationResponse]>([])
    driver.recordActionResponse(notificationID: "n1", actionID: "  reply \n") {
      let drained = driver.drainResponses()
      drainedInWake.withLock { $0.append(contentsOf: drained) }
    }
    #expect(
      drainedInWake.withLock { $0 }
        == [OSNotificationResponse(notificationID: "n1", actionID: "reply")]
    )

    // Blank output does not record an empty response or wake.
    let blankWakeCount = Mutex(0)
    driver.recordActionResponse(notificationID: "n1", actionID: "  \n ") {
      blankWakeCount.withLock { $0 += 1 }
    }
    #expect(blankWakeCount.withLock { $0 } == 0)
    #expect(driver.drainResponses().isEmpty)
  }
}
