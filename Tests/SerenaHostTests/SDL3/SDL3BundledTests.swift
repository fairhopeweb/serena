import SerenaCore
import SerenaHostSPI
import SerenaLayout
import Synchronization
import Testing

@testable import SerenaHost

@Suite("SDL3 Bundled Static Loader")
struct SDL3BundledTests {
  static var isBundledStaticActiveWithoutEnvOverride: Bool {
    SDL3LibraryBox.isBundledStaticAvailable
      && (SerenaConfiguration.environmentVariable("SERENA_SDL3_LIB")?.isEmpty ?? true)
  }

  @Test("Bundled static SDL3 availability matches BundledSDL3 trait")
  func bundledStaticAvailabilityMatchesTrait() {
    #if BundledSDL3 && (os(macOS) || os(Linux) || os(Windows))
      #expect(SDL3LibraryBox.isBundledStaticAvailable == true)
    #else
      #expect(SDL3LibraryBox.isBundledStaticAvailable == false)
      let box = SDL3LibraryBox(bundledPath: SDL3LibraryBox.bundledLibrarySentinel)
      #expect(box.hasSymbol("SDL_Init") == false)
      #expect(box.hasSymbol("") == false)
      #expect(box.hasSymbol("SDL_Init\0evil") == false)
      let merged = SDL3LibraryDiscovery.mergeCandidatePaths(
        explicit: [],
        includeDefaultCandidates: true,
        fallback: []
      )
      #expect(!merged.contains(SDL3LibraryBox.bundledLibrarySentinel))
    #endif
  }

  @Test(
    "Bundled static libSDL3.a probes as <bundled:SDL3> without external dylibs",
    .enabled(if: SDL3BundledTests.isBundledStaticActiveWithoutEnvOverride)
  )
  func bundledStaticProbeAndLoader() throws {
    let probe = SDL3DynamicLoader.probe()
    #expect(probe.isAvailable == true)
    #expect(probe.libraryPath == SDL3LibraryBox.bundledLibrarySentinel)
    #expect(probe.libraryPath == "<bundled:SDL3>")
    #expect(probe.version?.major == 3)
    #expect(probe.procTable?.isComplete == true)
    #expect(probe.procTable?.supportsClipboard == true)
    #expect(probe.probedCandidates.contains("<bundled:SDL3>"))

    let loader = SDL3DynamicLoader()
    #expect(loader.isAvailable == true)
    #expect(loader.probeResult.libraryPath == "<bundled:SDL3>")
    #expect(loader.queryVersion()?.major == 3)
    #expect(loader.hasSymbol("SDL_Init") == true)
    #expect(loader.hasSymbol("SDL_Quit") == true)
    #expect(loader.hasSymbol("SDL_CreateWindow") == true)
    #expect(loader.hasSymbol("") == false)
    #expect(loader.hasSymbol("SDL_Init\0evil") == false)
    #expect(loader.hasSymbol("SDL_Serena_Nonexistent_Symbol") == false)

    let (box, procs) = try SDL3LibraryDiscovery.openFirstAvailable()
    #expect(box.path == "<bundled:SDL3>")
    #expect(box.hasSymbol("") == false)
    #expect(box.hasSymbol("SDL_Init\0evil") == false)
    #expect(SDL3Version(packed: procs.getVersion()).major == 3)
  }

  @Test("Dynamic proc lookup never borrows missing symbols from bundled SDL3")
  func dynamicProcLookupIsProviderLocal() throws {
    #if os(macOS) || os(iOS)
      let candidates = ["/usr/lib/libSystem.B.dylib"]
    #elseif os(Linux)
      let candidates = ["libc.so.6", "libc.so", "libc.musl-x86_64.so.1", "libc.musl-aarch64.so.1"]
    #elseif os(Windows)
      let candidates = ["ucrtbase.dll"]
    #else
      let candidates: [String] = []
    #endif
    guard !candidates.isEmpty else { return }
    let box = try #require(candidates.lazy.compactMap(SDL3LibraryBox.openDynamic).first)
    typealias Absolute = @convention(c) (Int32) -> Int32
    let absolute: Absolute? = unsafe box.loadSymbol("abs")
    #expect(withExtendedLifetime(box) { absolute?(-42) } == 42)
    let invalid: Absolute? = unsafe box.loadSymbol("abs\0ignored")
    #expect(invalid == nil)
    #expect(!box.hasSymbol("abs\0ignored"))
    #expect(throws: SDL3HostError.missingSymbol("SDL_Init")) {
      _ = try SDL3NativeProcs.load(from: box)
    }
  }

  @Test("Negative probe and embedded-NUL paths are rejected without falling back to bundled")
  func negativeProbeAndEmbeddedNULRejected() {
    let missingFile = SDL3DynamicLoader.probe(
      searchPaths: ["/nonexistent/libSDL3.dylib"],
      includeDefaultCandidates: false
    )
    #expect(missingFile.isAvailable == false)
    #expect(missingFile.libraryPath == nil)
    #expect(missingFile.version == nil)
    #expect(missingFile.procTable == nil)
    #expect(missingFile.probedCandidates == ["/nonexistent/libSDL3.dylib"])
    #expect(!missingFile.probedCandidates.contains(SDL3LibraryBox.bundledLibrarySentinel))

    let missingDir = SDL3DynamicLoader.probe(
      searchPaths: ["/nonexistent/serena-bundled-negative"],
      includeDefaultCandidates: false
    )
    #expect(missingDir.isAvailable == false)
    #expect(missingDir.libraryPath == nil)
    #expect(!missingDir.probedCandidates.isEmpty)
    #expect(!missingDir.probedCandidates.contains(SDL3LibraryBox.bundledLibrarySentinel))

    let emptySearch = SDL3DynamicLoader.probe(searchPaths: [], includeDefaultCandidates: false)
    #expect(emptySearch.isAvailable == false)
    #expect(emptySearch.libraryPath == nil)
    #expect(emptySearch.probedCandidates.isEmpty)

    #expect(
      throws: SDL3HostError.libraryUnavailable(searchedPaths: ["/nonexistent/libSDL3.dylib"])
    ) {
      _ = try SDL3LibraryDiscovery.openFirstAvailable(
        searchPaths: ["/nonexistent/libSDL3.dylib"],
        includeDefaultCandidates: false
      )
    }

    // Embedded-NUL paths must be rejected before C `dlopen` rather than truncated at `\0`.
    let nulTruncatedPath = "/usr/lib/libSystem.B.dylib\0.dylib"
    let nulProbe = SDL3DynamicLoader.probe(
      searchPaths: [nulTruncatedPath],
      includeDefaultCandidates: false
    )
    #expect(nulProbe.isAvailable == false)
    #expect(nulProbe.libraryPath == nil)
    #expect(
      throws: SDL3HostError.libraryUnavailable(searchedPaths: [nulTruncatedPath])
    ) {
      _ = try SDL3LibraryDiscovery.openFirstAvailable(
        searchPaths: [nulTruncatedPath],
        includeDefaultCandidates: false
      )
    }
  }

  @Test(
    "Tier 1 explicit searchPaths precede Tier 2 bundled static and fall through when absent",
    .enabled(if: SDL3BundledTests.isBundledStaticActiveWithoutEnvOverride)
  )
  func tierOrderingWithMissingExplicitOverride() {
    let probe = SDL3DynamicLoader.probe(
      searchPaths: ["/nonexistent/override/libSDL3.dylib"],
      includeDefaultCandidates: true
    )
    #expect(probe.isAvailable == true)
    #expect(probe.libraryPath == "<bundled:SDL3>")
    #expect(probe.probedCandidates.first == "/nonexistent/override/libSDL3.dylib")
    let bundledIndex = probe.probedCandidates.firstIndex(of: "<bundled:SDL3>")
    #expect(bundledIndex == 1)
  }

  @Test(
    "Without BundledSDL3, candidate merge omits the bundled sentinel",
    .enabled(if: !SDL3LibraryBox.isBundledStaticAvailable)
  )
  func tierOrderingWithoutBundledStatic() {
    let merged = SDL3LibraryDiscovery.mergeCandidatePaths(
      explicit: ["/nonexistent/override/libSDL3.dylib"],
      includeDefaultCandidates: true,
      fallback: ["libSDL3.dylib"]
    )
    #expect(merged == ["/nonexistent/override/libSDL3.dylib", "libSDL3.dylib"])
  }

  @Test("SDL3LibraryDiscovery and WaylandDynamicProbe honor SerenaConfiguration overrides")
  func configurationOverridesForSDL3AndWayland() {
    SerenaConfiguration.withValues([
      "SERENA_SDL3_LIB": "/opt/custom/libSDL3.dylib",
      "WAYLAND_DISPLAY": "wayland-7",
    ]) {
      let candidates = SDL3LibraryDiscovery.explicitCandidates()
      #expect(candidates == ["/opt/custom/libSDL3.dylib"])
      #expect(WaylandDynamicProbe.readWaylandDisplayEnvironment() == "wayland-7")
    }

    SerenaConfiguration.withValues(["WAYLAND_DISPLAY": ""]) {
      #expect(WaylandDynamicProbe.readWaylandDisplayEnvironment() == nil)
    }

    SerenaConfiguration.withValues([:]) {
      #expect(SDL3LibraryDiscovery.explicitCandidates().isEmpty)
      #expect(WaylandDynamicProbe.readWaylandDisplayEnvironment() == nil)
    }
  }
}

extension SDL3LiveIntegrationTests {
  @Test("Live SDL keeps layout symbols in letter and number-row keyboard events")
  func liveLayoutSymbols() throws {
    let driver = try SDL3Driver.acquire(videoDriverOverride: "dummy")
    defer { driver.release() }
    typealias GetHint = @convention(c) (UnsafePointer<CChar>?) -> UnsafePointer<CChar>?
    typealias KeyFromScan = @convention(c) (UInt32, UInt16, Bool) -> UInt32
    guard let getHint: GetHint = unsafe driver.box.loadSymbol("SDL_GetHint"),
      let keyFromScan: KeyFromScan = unsafe driver.box.loadSymbol("SDL_GetKeyFromScancode")
    else {
      Issue.record("SDL is missing the layout or hint queries")
      return
    }
    let options = "SDL_KEYCODE_OPTIONS".withCString { name -> String? in
      guard let value = unsafe getHint(name) else { return nil }
      return unsafe String(cString: value)
    }
    #expect(options == "none")
    var translator = SDL3EventTranslator(activeWindowID: 1)
    for scan in UInt32(4)...39 {
      let unmodified = keyFromScan(scan, 0, false)
      let eventKey = keyFromScan(scan, 0, true)
      #expect(eventKey == unmodified)
      guard let scalar = UnicodeScalar(unmodified), unmodified != 0 else {
        Issue.record("No base symbol at scancode \(scan)")
        continue
      }
      let result = translator.translate(.key(scancode: scan, key: eventKey, down: true))
      guard case .key(let key)? = result.events.first else {
        Issue.record("No keyboard event for scancode \(scan)")
        continue
      }
      #expect(key.unshiftedCharacter == String(scalar))
    }
  }

  @Test(
    "Bundled static libSDL3.a runs SDL3WindowHost dummy lifecycle, IME, clipboard, and wake",
    .enabled(if: SDL3BundledTests.isBundledStaticActiveWithoutEnvOverride)
  )
  func bundledStaticDummyWindowLifecycle() async throws {
    let host = try SDL3WindowHost(
      config: WindowConfig(
        title: "Bundled Static Host",
        width: 640.0,
        height: 480.0,
        visible: false
      ),
      videoDriverOverride: "dummy"
    )
    defer { host.close() }

    let activePath = host.state.withLock { $0.driver?.libraryPath }
    #expect(activePath == "<bundled:SDL3>")
    #expect(host.videoDriverName == "dummy")
    #expect(host.sdlVersion.major == 3)
    #expect(host.windowState.isOpen == true)
    #expect(host.windowState.width == 640.0)
    #expect(host.windowState.height == 480.0)
    #expect(host.windowState.pixelWidth >= 640)
    #expect(host.windowState.pixelHeight >= 480)

    host.setTitle("Bundled Static Renamed")
    #expect(host.windowState.title == "Bundled Static Renamed")

    host.startTextInput()
    host.setTextInputArea(
      rect: LayoutRect(x: 12.0, y: 18.0, width: 200.0, height: 28.0),
      cursorOffset: 8
    )
    host.stopTextInput()

    host.clipboard.writePlainText("bundled-sdl3-clipboard")
    host.syncClipboardOnMainThread()
    #expect(host.clipboard.readPlainText() == "bundled-sdl3-clipboard")
    host.clipboard.clear()
    host.syncClipboardOnMainThread()
    #expect(host.clipboard.read().isEmpty)

    let wake = host.wakeHandle
    let clock = ContinuousClock()
    let start = clock.now
    let wakeTask = Task.detached {
      try? await Task.sleep(for: .milliseconds(15))
      wake.wake()
    }
    let events = host.waitEvents(timeoutMilliseconds: 2_000)
    let elapsed = clock.now - start
    await wakeTask.value
    #expect(events.isEmpty)
    #expect(elapsed < .milliseconds(250))

    // Verify overlapping and sequential reopen cleanly cycle SDL_Quit without dlclose.
    let peer = try SDL3WindowHost(
      config: WindowConfig(title: "Bundled Peer", width: 320.0, height: 240.0, visible: false),
      videoDriverOverride: "dummy"
    )
    host.close()
    #expect(host.windowState.isOpen == false)
    #expect(peer.windowState.isOpen == true)
    peer.close()

    let reopened = try SDL3WindowHost(
      config: WindowConfig(title: "Bundled Reopen", width: 512.0, height: 384.0, visible: false),
      videoDriverOverride: "dummy"
    )
    defer { reopened.close() }
    #expect(reopened.state.withLock { $0.driver?.libraryPath } == "<bundled:SDL3>")
    #expect(reopened.videoDriverName == "dummy")
    #expect(reopened.windowState.isOpen == true)
  }
}
