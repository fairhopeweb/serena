import SerenaHostSPI
import Synchronization
import Testing

@testable import SerenaHost

@Suite("SDL3 Host Pure Regressions")
struct SDL3HostPureRegressionTests {
  @Test("Raising an existing SDL window preserves maximization and only restores when minimized")
  func raisingPreservesMaximization() {
    let minimized: UInt64 = 0x40
    let maximized: UInt64 = 0x80
    let focused: UInt64 = 0x200
    for flags in [0, maximized, maximized | focused] {
      #expect(SDL3WindowHost.raiseAction(flags: flags, deminiaturize: true) == .raise)
      #expect(SDL3WindowHost.raiseAction(flags: flags, deminiaturize: false) == .raise)
    }
    #expect(SDL3WindowHost.raiseAction(flags: minimized, deminiaturize: true) == .restoreAndRaise)
    #expect(SDL3WindowHost.raiseAction(flags: minimized, deminiaturize: false) == .skip)
  }

  @Test("Logical SDL_Keycode overrides physical scancode for non-QWERTY layouts and numpad digits")
  func logicalKeycodeOverridesPhysicalScancode() {
    var translator = SDL3EventTranslator(activeWindowID: 1)

    // AZERTY Cmd+Z: physical scancode is W (26), logical SDL_Keycode is 'z' (0x7A).
    let azertyCmdZ = translator.translateSynthetic(
      .key(
        windowID: 1,
        scancode: 26,
        key: 0x0000_007A,
        mod: 0x0400,
        down: true,
        timestampNS: 1_000_000_000
      )
    )
    #expect(
      azertyCmdZ.events == [
        .modifiersChanged([.meta]),
        .key(KeyEvent(code: .z, modifiers: [.meta], isDown: true, timestamp: 1.0)),
      ]
    )

    // Special SDLK_SCANCODE_MASK keycode (0x4000_004F == Right Arrow) overrides scancode.
    let maskedArrow = translator.translateSynthetic(
      .key(windowID: 1, scancode: 4, key: 0x4000_004F, down: true)
    )
    #expect(
      maskedArrow.events == [
        .modifiersChanged([]), .key(KeyEvent(code: .arrowRight, isDown: true)),
      ])

    // Numpad scancodes 89...98 map to .digit1 ... .digit9 and .digit0.
    let numpadChecks: [(UInt32, KeyCode)] = [
      (89, .digit1), (90, .digit2), (91, .digit3), (92, .digit4), (93, .digit5),
      (94, .digit6), (95, .digit7), (96, .digit8), (97, .digit9), (98, .digit0),
    ]
    for (scancode, expected) in numpadChecks {
      #expect(SDL3EventTranslator.mapKey(keycode: 0, scancode: scancode) == expected)
      #expect(
        SDL3EventTranslator.mapKey(keycode: 0x4000_0000 | scancode, scancode: 0) == expected
      )
    }

    // ASCII keycodes for control/editing keys resolve directly.
    #expect(SDL3EventTranslator.mapKey(keycode: 0x0D, scancode: 0) == .enter)
    #expect(SDL3EventTranslator.mapKey(keycode: 0x1B, scancode: 0) == .escape)
    #expect(SDL3EventTranslator.mapKey(keycode: 0x08, scancode: 0) == .backspace)
    #expect(SDL3EventTranslator.mapKey(keycode: 0x09, scancode: 0) == .tab)
    #expect(SDL3EventTranslator.mapKey(keycode: 0x20, scancode: 0) == .space)
    #expect(SDL3EventTranslator.mapKey(keycode: 0x7F, scancode: 0) == .delete)
  }

  @Test("Natural-scroll wheel events preserve SDL3 pre-flipped scroll direction")
  func naturalScrollPreservesPreFlippedDirection() {
    var translator = SDL3EventTranslator(activeWindowID: 1)

    let normalDown = translator.translateSynthetic(
      .mouseWheel(windowID: 1, x: 0.25, y: -0.5, flipped: false, mouseX: 10.0, mouseY: 20.0)
    )
    let naturalDown = translator.translateSynthetic(
      .mouseWheel(windowID: 1, x: 0.25, y: -0.5, flipped: true, mouseX: 10.0, mouseY: 20.0)
    )
    guard case .scroll(let normal)? = normalDown.events.first,
      case .scroll(let flipped)? = naturalDown.events.first
    else {
      Issue.record("Expected both wheel events")
      return
    }
    #expect(normal.delta == flipped.delta)
    #expect(!normal.isDirectionInvertedFromDevice)
    #expect(
      naturalDown.events == [
        .scroll(
          ScrollEvent(
            position: SIMD2(10.0, 20.0),
            delta: SIMD2(2.5, 5.0),
            phase: .changed,
            isPrecise: true, isDirectionInvertedFromDevice: true
          )
        )
      ]
    )
  }

  @Test("X11 Window ID helper preserves unsigned high-bit values and rejects zero")
  func x11WindowIDBitPattern() {
    let highBitRaw = Int64(bitPattern: 0x8000_0000_0000_0001)
    #expect(highBitRaw < 0)
    #expect(SDL3WindowHost.decodeX11WindowID(highBitRaw) == 0x8000_0000_0000_0001)
    #expect(SDL3WindowHost.decodeX11WindowID(0x0040_0007) == 0x0040_0007)
    #expect(SDL3WindowHost.decodeX11WindowID(0) == nil)
  }

  @Test("Fractional HiDPI PIXEL_SIZE_CHANGED avoids odd-width jitter and handles 0x0 minimize")
  func fractionalScaleJitterAndMinimize() {
    var translator = SDL3EventTranslator(
      activeWindowID: 1,
      logicalWidth: 301.0,
      logicalHeight: 200.0,
      scaleFactor: 1.5
    )

    // 301 * 1.5 = 451.5 -> rounded to 452 pixels; fallback ratio must not emit spurious jitter.
    let oddResize = translator.translateSynthetic(
      .windowPixelSizeChanged(windowID: 1, pixelWidth: 452, pixelHeight: 300)
    )
    #expect(oddResize.events.isEmpty)
    #expect(oddResize.needsRedraw == true)
    #expect(translator.scaleFactor == 1.5)

    // With live displayScale query returning 1.5, scale stays locked at exact 1.5.
    let queries = SDL3WindowEventQueries(
      queryDisplayScale: { 1.5 },
      querySystemTheme: { nil },
      queryWindowSize: { nil }
    )
    let queriedResize = translator.translateSynthetic(
      .windowPixelSizeChanged(windowID: 1, pixelWidth: 452, pixelHeight: 300),
      queries: queries
    )
    #expect(queriedResize.events.isEmpty)
    #expect(translator.scaleFactor == 1.5)

    // Minimized 0x0 pixel size marks needsRedraw == false and preserves scaleFactor.
    let minimized = translator.translateSynthetic(
      .windowPixelSizeChanged(windowID: 1, pixelWidth: 0, pixelHeight: 0)
    )
    #expect(minimized.events.isEmpty)
    #expect(minimized.needsRedraw == false)
    #expect(translator.scaleFactor == 1.5)
  }
}

extension SDL3LiveIntegrationTests {
  @Test("Calling close() from another thread unblocks indefinite waitEvents(-1) safely")
  func closeUnblocksIndefiniteWaitEvents() async throws {
    let host = try SDL3WindowHost(
      config: WindowConfig(title: "Close Wake", width: 320.0, height: 240.0, visible: false),
      videoDriverOverride: "dummy"
    )
    _ = host.pollEvents()

    // Keep teardown on the owner even if the close task runs before waitEvents enters SDL.
    _ = try #require(host.beginEventPump())
    let clock = ContinuousClock()
    let start = clock.now
    let closeTask = Task.detached {
      try? await Task.sleep(for: .milliseconds(20))
      host.close()
    }
    let events = host.waitEvents(timeoutMilliseconds: -1)
    let elapsed = clock.now - start
    await closeTask.value

    #expect(host.state.withLock { $0.activeEventPumpCount } == 1)
    host.endEventPump()
    #expect(host.state.withLock { $0.window == nil && $0.driver == nil })
    #expect(events.isEmpty)
    #expect(elapsed < .milliseconds(500))
    #expect(host.windowState.isOpen == false)
    #expect(host.pollEvents().isEmpty)
  }

  @Test("Background close leaves native destruction to the pump owner across peer close and reopen")
  func backgroundCloseDefersWindowTeardown() async throws {
    let config = WindowConfig(width: 320, height: 240, visible: false)
    let first = try SDL3WindowHost(config: config, videoDriverOverride: "dummy")
    defer { first.close() }
    let peer = try SDL3WindowHost(config: config, videoDriverOverride: "dummy")
    defer { peer.close() }

    // Hold a pump lease across the close request so the two sides cannot race past one another.
    _ = try #require(first.beginEventPump())
    await Task.detached { first.close() }.value
    #expect(!first.windowState.isOpen)
    #expect(first.state.withLock { $0.window != nil && $0.driver != nil })
    first.endEventPump()
    #expect(first.state.withLock { $0.window == nil && $0.driver == nil })

    peer.setTitle("Peer")
    #expect(peer.windowState.title == "Peer")
    peer.close()
    let reopened = try SDL3WindowHost(config: config, videoDriverOverride: "dummy")
    defer { reopened.close() }
    #expect(reopened.windowState.isOpen)
  }

  @Test("Concurrent wakeHandle.wake() calls racing close() never crash or trap")
  func concurrentWakeRacingClose() async throws {
    let host = try SDL3WindowHost(
      config: WindowConfig(title: "Race Test", width: 320.0, height: 240.0, visible: false),
      videoDriverOverride: "dummy"
    )
    let wake = host.wakeHandle

    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<8 {
        group.addTask {
          for _ in 0..<64 {
            wake.wake()
          }
        }
      }
      // Wait for actual wakes, then close on the video owner without joining the other producers.
      _ = await group.next()
      host.close()
      group.addTask { wake.wake() }
    }

    #expect(host.windowState.isOpen == false)
  }

  @Test("SDL3Clipboard handles off-main-thread writes/reads and main-thread OS sync safely")
  func threadSafeClipboardAndMainThreadSync() async throws {
    let host = try SDL3WindowHost(
      config: WindowConfig(title: "Clipboard Sync", width: 320.0, height: 240.0, visible: false),
      videoDriverOverride: "dummy"
    )
    defer { host.close() }

    let clipboard = host.clipboard
    await withTaskGroup(of: Void.self) { group in
      for idx in 0..<16 {
        group.addTask {
          var payload = ClipboardPayload(isConcealed: idx.isMultiple(of: 2))
          payload.setString("bg-text-\(idx)", for: .plainText)
          payload.setString("<b>\(idx)</b>", for: .html)
          clipboard.write(payload)
          _ = clipboard.read()
          _ = clipboard.availableTypes()
        }
      }
    }

    // Flush queued off-main-thread write onto OS Thread 0 and confirm rich MIME preserved.
    host.syncClipboardOnMainThread()
    let synced = clipboard.read()
    #expect(synced.plainText?.hasPrefix("bg-text-") == true)
    #expect(synced.html?.hasPrefix("<b>") == true)

    // Clear from background task, then sync on Thread 0.
    await Task.detached {
      clipboard.clear()
    }.value
    #expect(clipboard.read().isEmpty)
    host.syncClipboardOnMainThread()
    #expect(clipboard.read().isEmpty)
  }

  @Test("SDL3WindowHost synthetic queue drains in FIFO order with zero duplicate retention")
  func syntheticEventDrainingFifoAndReset() throws {
    let host = try SDL3WindowHost(
      config: WindowConfig(title: "Synthetic Drain", width: 320.0, height: 240.0, visible: false),
      videoDriverOverride: "dummy"
    )
    defer { host.close() }

    let firstBatch: [HostEvent] = [
      .resize(width: 640.0, height: 480.0),
      .focusChange(true),
      .key(KeyEvent(code: .a, modifiers: [.shift], isDown: true, timestamp: 1.25)),
      .scroll(ScrollEvent(position: SIMD2(10.0, 20.0), delta: SIMD2(0.0, 12.0), timestamp: 1.5)),
    ]
    for event in firstBatch {
      host.enqueueSynthetic(event)
    }

    let drainedFirst = host.pollEvents()
    #expect(drainedFirst == firstBatch)
    #expect(host.windowState.width == 640.0)
    #expect(host.windowState.height == 480.0)
    #expect(host.windowState.isFocused == true)
    #expect(host.pollEvents().isEmpty)

    let secondBatch: [HostEvent] = [
      .focusChange(false),
      .resize(width: 800.0, height: 600.0),
    ]
    for event in secondBatch {
      host.enqueueSynthetic(event)
    }

    let drainedSecond = host.waitEvents(timeoutMilliseconds: 1_000)
    #expect(drainedSecond == secondBatch)
    #expect(host.windowState.isFocused == false)
    #expect(host.windowState.width == 800.0)
    #expect(host.windowState.height == 600.0)
    #expect(host.pollEvents().isEmpty)
  }
}
