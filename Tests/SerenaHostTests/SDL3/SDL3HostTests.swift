import SerenaHostSPI
import SerenaLayout
import Synchronization
import Testing

@testable import SerenaHost

@Suite("SDL3 Host Types & Validation")
struct SDL3HostTypesTests {
  @Test("Unmonitored SDL drivers cannot enter an indefinite desktop wait")
  func unsupportedExternalDisplaySource() throws {
    for driver in ["kmsdrm", "unknown", ""] {
      #expect(throws: SDL3HostError.unsupportedVideoDriver(driver)) {
        _ = try SDL3WindowHost.nonPOSIXDisplaySource(for: driver)
      }
    }
    let dummy = try SDL3WindowHost.nonPOSIXDisplaySource(for: "dummy")
    #expect(dummy.source == .none)
  }

  @Test("CursorStyle and SDL3HostError cover all cases with deterministic equality")
  func cursorStyleAndErrors() {
    #expect(CursorStyle.allCases.count == 15)
    #expect(CursorStyle.default.rawValue == "default")
    #expect(CursorStyle.notAllowed.rawValue == "notAllowed")
    #expect(CursorStyle.grab.rawValue == "grab")
    #expect(CursorStyle.neswResize.rawValue == "neswResize")

    let errors: [SDL3HostError] = [
      .libraryUnavailable(searchedPaths: ["/tmp/libSDL3.dylib"]),
      .missingSymbol("SDL_Init"),
      .initializationFailed("no video"),
      .windowCreationFailed("invalid"),
      .unsupportedVideoDriver("dummy"),
      .surfaceExtractionFailed("null layer"),
      .alreadyClosed,
      .invalidSize(width: 0, height: 0),
    ]
    for err in errors {
      #expect(!err.description.isEmpty)
      #expect(err == err)
    }
    #expect(SDL3HostError.alreadyClosed != .unsupportedVideoDriver("dummy"))
  }

  @Test("SDL3WindowHost rejects invalid zero or oversized dimensions before opening SDL")
  func invalidSizeRejected() {
    let zeroConfig = WindowConfig(width: 0.0, height: 0.0, minSize: .zero, visible: false)
    #expect(throws: SDL3HostError.invalidSize(width: 0, height: 0)) {
      _ = try SDL3WindowHost(config: zeroConfig, videoDriverOverride: "dummy")
    }

    let oversized = WindowConfig(width: 20_000.0, height: 600.0, minSize: .zero, visible: false)
    #expect(throws: SDL3HostError.invalidSize(width: 20_000, height: 600)) {
      _ = try SDL3WindowHost(config: oversized, videoDriverOverride: "dummy")
    }
  }
}

#if BundledSDL3
  private let runSDL3LiveTests = true
#else
  private let runSDL3LiveTests = SDL3DynamicLoader.probe().isAvailable
#endif

// SDL owns a process-wide window list and event queue, even with the dummy driver.
// MainActor keeps video calls on one thread; the suite prevents overlap across awaits.
@Suite("SDL3WindowHost Live Integration", .serialized, .enabled(if: runSDL3LiveTests))
@MainActor
struct SDL3LiveIntegrationTests {

  @Test("A hidden SDL window publishes visibility only when ordered forward")
  func revealDummyWindow() throws {
    let host = try SDL3WindowHost(visible: false, videoDriverOverride: "dummy")
    defer { host.close() }
    host.bringToFront(unhide: false, deminiaturize: true)
    #expect(!host.windowState.isVisible)
    host.bringToFront(unhide: true, deminiaturize: false)
    #expect(host.windowState.isVisible)
    host.setVisible(false)
    #expect(!host.windowState.isVisible)
  }

  @Test("Live dummy window covers dimensions, title, cursors, IME, clipboard, and surface error")
  func liveDummyWindowCapabilities() throws {
    let config = WindowConfig(
      title: "Serena Dummy Host",
      width: 640.0,
      height: 480.0,
      visible: false
    )
    let host = try SDL3WindowHost(config: config, videoDriverOverride: "dummy")
    defer { host.close() }

    #expect(host.videoDriverName == "dummy")
    #expect(host.sdlVersion.major == 3)
    #expect(host.windowState.isOpen == true)
    #expect(host.windowState.width == 640.0 && host.windowState.height == 480.0)
    #expect(host.windowState.pixelWidth >= 640 && host.windowState.pixelHeight >= 480)

    host.setTitle("Serena Updated Title")
    #expect(host.windowState.title == "Serena Updated Title")
    for style in CursorStyle.allCases {
      host.setCursor(style)
    }
    host.setCursor(.pointer)

    host.startTextInput()
    host.setTextInputArea(
      rect: LayoutRect(x: 16.0, y: 24.0, width: 240.0, height: 32.0),
      cursorOffset: 12
    )
    host.setTextInputArea(
      rect: LayoutRect(x: .nan, y: .infinity, width: -10.0, height: -5.0),
      cursorOffset: -3
    )
    host.stopTextInput()

    host.clipboard.writePlainText("serena-sdl3-roundtrip")
    host.syncClipboardOnMainThread()
    #expect(host.clipboard.readPlainText() == "serena-sdl3-roundtrip")

    var rich = ClipboardPayload(isConcealed: false)
    rich.setString("Serena Rich", for: .plainText)
    rich.setString("<em>Serena Rich</em>", for: .html)
    rich.set([0x89, 0x50, 0x4E, 0x47], for: .png)
    host.clipboard.write(rich)
    host.syncClipboardOnMainThread()
    let readBack = host.clipboard.read()
    #expect(readBack.plainText == "Serena Rich")
    #expect(readBack.html == "<em>Serena Rich</em>")
    #expect(readBack.pngBytes == [0x89, 0x50, 0x4E, 0x47])

    // Non-text PNG-only write clears stale OS text so it is not shadowed after sync.
    let pngOnly = ClipboardPayload(representations: [.png: [1, 2, 3, 4]])
    host.clipboard.write(pngOnly)
    host.syncClipboardOnMainThread()
    #expect(host.clipboard.read().pngBytes == [1, 2, 3, 4])
    #expect(host.clipboard.readPlainText() == nil)

    host.clipboard.clear()
    host.syncClipboardOnMainThread()
    #expect(host.clipboard.read().isEmpty)

    #expect(throws: SDL3HostError.unsupportedVideoDriver("dummy")) {
      _ = try host.extractNativeSurface()
    }
  }

  @Test("Multi-threaded SDL3WakeHandle wakes bounded and indefinite waitEvents and isolates close")
  func multiThreadedWakeAndCloseIsolation() async throws {
    let host = try SDL3WindowHost(
      config: WindowConfig(title: "Wake Test", width: 320.0, height: 240.0, visible: false),
      videoDriverOverride: "dummy"
    )
    defer { host.close() }

    host.enqueueSynthetic(.resize(width: 800.0, height: 600.0))
    #expect(host.pollEvents().contains(.resize(width: 800.0, height: 600.0)))
    #expect(host.windowState.width == 800.0 && host.windowState.height == 600.0)
    host.present(framebuffer: HostFramebuffer(width: 2, height: 2))
    #expect(host.windowState.needsRedraw == false)
    host.requestRedraw()
    #expect(host.windowState.needsRedraw == true)
    _ = host.pollEvents()

    let wake = host.wakeHandle
    let clock = ContinuousClock()

    let boundedStart = clock.now
    let boundedTask = Task.detached {
      try? await Task.sleep(for: .milliseconds(15))
      wake.wake()
    }
    let boundedEvents = host.waitEvents(timeoutMilliseconds: 2_000)
    let boundedElapsed = clock.now - boundedStart
    await boundedTask.value
    #expect(boundedEvents.isEmpty)
    #expect(boundedElapsed < .milliseconds(1_000))

    let indefiniteStart = clock.now
    let indefiniteTask = Task.detached {
      try? await Task.sleep(for: .milliseconds(15))
      wake.wake()
    }
    let indefiniteEvents = host.waitEvents(timeoutMilliseconds: -1)
    let indefiniteElapsed = clock.now - indefiniteStart
    await indefiniteTask.value
    #expect(indefiniteEvents.isEmpty)
    #expect(indefiniteElapsed < .milliseconds(1_000))

    host.close()
    #expect(host.windowState.isOpen == false)
    #expect(throws: SDL3HostError.alreadyClosed) {
      _ = try host.extractNativeSurface()
    }
    wake.wake()
    host.setTitle("Ignored After Close")
    host.setCursor(.wait)
    host.startTextInput()
    host.stopTextInput()
    #expect(host.pollEvents().isEmpty)
    #expect(host.waitEvents(timeoutMilliseconds: 10).isEmpty)
    #expect(host.clipboard.read().isEmpty)
  }

  @Test(
    "Ref-counted sessions survive overlapping close, sequential reopen, and invalid driver error")
  func refCountedSessionLifecycle() throws {
    do {
      _ = try SDL3WindowHost(
        config: WindowConfig(width: 320.0, height: 240.0, visible: false),
        videoDriverOverride: "serena_nonexistent_driver"
      )
      Issue.record("Expected initializationFailed for nonexistent SDL3 video driver")
    } catch {
      if case .initializationFailed = error {
        // Expected.
      } else {
        Issue.record("Unexpected SDL3HostError: \(error)")
      }
    }

    let first = try SDL3WindowHost(
      config: WindowConfig(title: "First", width: 320.0, height: 240.0, visible: false),
      videoDriverOverride: "dummy"
    )
    let second = try SDL3WindowHost(
      config: WindowConfig(title: "Second", width: 400.0, height: 300.0, visible: false),
      videoDriverOverride: "dummy"
    )

    first.close()
    #expect(first.windowState.isOpen == false)
    #expect(second.windowState.isOpen == true)
    second.setTitle("Second Still Alive")
    #expect(second.windowState.title == "Second Still Alive")
    second.clipboard.writePlainText("still-active")
    second.flushClipboardOnMainThread()
    #expect(second.clipboard.readPlainText() == "still-active")
    second.close()

    let third = try SDL3WindowHost(
      config: WindowConfig(title: "Third", width: 512.0, height: 384.0, visible: false),
      videoDriverOverride: "dummy"
    )
    defer { third.close() }
    #expect(third.videoDriverName == "dummy")
    #expect(third.windowState.isOpen == true)
  }

  @Test(
    "Package external event-wait lease defers teardown and signals .stop under concurrent close")
  func externalEventWaitLeaseAndConcurrentClose() async throws {
    final class StopSink: MainLoopWakeSink, Sendable {
      let reasons = Mutex<[MainLoopWakeReason]>([])
      func signal(_ reason: MainLoopWakeReason) { reasons.withLock { $0.append(reason) } }
    }

    for _ in 0..<8 {
      let host = try SDL3WindowHost(
        config: WindowConfig(title: "Lease Test", width: 320.0, height: 240.0, visible: false),
        videoDriverOverride: "dummy"
      )
      let sink = StopSink()
      host.attachExternalWakeSink(sink)

      let leasedValue = host.withEventPumpLease { 42 }
      #expect(leasedValue == 42)
      #expect(host.beginExternalEventWait() == true)

      await withTaskGroup(of: Void.self) { group in
        for _ in 0..<8 {
          group.addTask { host.close() }
        }
      }

      let recorded = sink.reasons.withLock { $0 }
      #expect(recorded == [.stop])
      #expect(host.windowState.isOpen == false)
      #expect(host.beginExternalEventWait() == false)
      #expect(host.withEventPumpLease { 99 } == nil)
      host.endExternalEventWait()
      host.endExternalEventWait()
    }
  }
}
