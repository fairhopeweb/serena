import SerenaCore
import SerenaHostSPI
import Testing

@testable import SerenaHost

@Suite("SDL3 Event Translator")
struct SDL3EventTranslatorTests {
  @Test("Translates quit, window close, window ID filtering, focus, exposed, and restored")
  func windowLifecycleAndFocus() {
    var translator = SDL3EventTranslator(
      activeWindowID: 1,
      logicalWidth: 800.0,
      logicalHeight: 600.0,
      scaleFactor: 1.0,
      wakeEventType: 0x8001
    )

    let quit = translator.translateSynthetic(.quit(timestampNS: 1_000_000_000))
    #expect(quit.events == [.closeRequested])
    #expect(quit.wasWakeEvent == false)

    #expect(
      translator.translateSynthetic(.windowCloseRequested(windowID: 1)).events == [.closeRequested]
    )
    #expect(translator.translateSynthetic(.windowCloseRequested(windowID: 99)).events.isEmpty)

    let exposed = translator.translateSynthetic(.windowExposed(windowID: 1))
    #expect(exposed.events.isEmpty && exposed.needsRedraw == true)
    let restored = translator.translateSynthetic(.windowRestored(windowID: 1))
    #expect(restored.events.isEmpty && restored.needsRedraw == true)

    #expect(
      translator.translateSynthetic(.windowFocusGained(windowID: 1)).events == [.focusChange(true)]
    )
    #expect(
      translator.translateSynthetic(.windowFocusLost(windowID: 1)).events
        == [.focusChange(false), .scenePhaseChange(.inactive)]
    )
  }

  @Test("Translates resize, pixel-size HiDPI derivation, display scale, and system theme")
  func resizeScaleAndTheme() {
    var translator = SDL3EventTranslator(
      activeWindowID: 1,
      logicalWidth: 800.0,
      logicalHeight: 600.0,
      scaleFactor: 1.0
    )

    let resized = translator.translateSynthetic(
      .windowResized(windowID: 1, width: 1000, height: 700)
    )
    #expect(resized.events == [.resize(width: 1000.0, height: 700.0)])
    #expect(resized.needsRedraw == true)

    let pixelChanged = translator.translateSynthetic(
      .windowPixelSizeChanged(windowID: 1, pixelWidth: 2000, pixelHeight: 1400)
    )
    #expect(pixelChanged.events == [.scaleChange(2.0)])
    #expect(translator.scaleFactor == 2.0)

    let samePixel = translator.translateSynthetic(
      .windowPixelSizeChanged(windowID: 1, pixelWidth: 2000, pixelHeight: 1400)
    )
    #expect(samePixel.events.isEmpty && samePixel.needsRedraw == true)

    let lightQueries = SDL3WindowEventQueries(
      queryDisplayScale: { 1.5 },
      querySystemTheme: { 1 },
      queryWindowSize: { nil }
    )
    let scaleChanged = translator.translateSynthetic(
      .windowDisplayScaleChanged(windowID: 1),
      queries: lightQueries
    )
    #expect(scaleChanged.events == [.scaleChange(1.5)])
    #expect(translator.scaleFactor == 1.5)

    let lightTheme = translator.translateSynthetic(.systemThemeChanged, queries: lightQueries)
    #expect(lightTheme.events == [.themeChange(.light)] && lightTheme.needsRedraw == true)

    let darkQueries = SDL3WindowEventQueries(
      queryDisplayScale: { nil },
      querySystemTheme: { 2 },
      queryWindowSize: { nil }
    )
    #expect(
      translator.translateSynthetic(.systemThemeChanged, queries: darkQueries).events
        == [.themeChange(.dark)]
    )
    let unknownQueries = SDL3WindowEventQueries(
      queryDisplayScale: { nil },
      querySystemTheme: { 0 },
      queryWindowSize: { nil }
    )
    #expect(
      translator.translateSynthetic(.systemThemeChanged, queries: unknownQueries).events.isEmpty
    )
  }

  @Test("Translates mouse motion, enter/leave, and NaN safety")
  func pointerMotionAndCrossing() {
    var translator = SDL3EventTranslator(activeWindowID: 1)

    let moved = translator.translateSynthetic(
      .mouseMotion(windowID: 1, x: 120.5, y: 84.25, timestampNS: 500_000_000)
    )
    #expect(
      moved.events == [
        .pointer(PointerEvent(position: SIMD2(120.5, 84.25), phase: .moved, timestamp: 0.5))
      ]
    )
    #expect(translator.lastPointerPosition == SIMD2(120.5, 84.25))

    let entered = translator.translateSynthetic(
      .windowMouseEnter(windowID: 1, timestampNS: 600_000_000)
    )
    #expect(
      entered.events == [
        .pointer(PointerEvent(position: SIMD2(120.5, 84.25), phase: .entered, timestamp: 0.6))
      ]
    )
    let exited = translator.translateSynthetic(
      .windowMouseLeave(windowID: 1, timestampNS: 700_000_000)
    )
    #expect(
      exited.events == [
        .pointer(PointerEvent(position: SIMD2(120.5, 84.25), phase: .exited, timestamp: 0.7))
      ]
    )

    let nanMove = translator.translateSynthetic(.mouseMotion(windowID: 1, x: .nan, y: .infinity))
    #expect(nanMove.events == [.pointer(PointerEvent(position: .zero, phase: .moved))])
  }

  @Test("Translates all 5 mouse buttons and multi-click counts")
  func pointerButtonsAndClickCounts() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    let buttons: [(UInt8, PointerButton)] = [
      (1, .primary), (2, .auxiliary), (3, .secondary), (4, .back), (5, .forward),
    ]
    for (sdlBtn, expected) in buttons {
      let down = translator.translateSynthetic(
        .mouseButton(
          windowID: 1,
          button: sdlBtn,
          down: true,
          clicks: 2,
          x: 10.0,
          y: 20.0,
          timestampNS: 1_000_000_000
        )
      )
      #expect(
        down.events == [
          .pointer(
            PointerEvent(
              position: SIMD2(10.0, 20.0),
              button: expected,
              phase: .down,
              clickCount: 2,
              timestamp: 1.0
            )
          )
        ]
      )
      let up = translator.translateSynthetic(
        .mouseButton(
          windowID: 1,
          button: sdlBtn,
          down: false,
          clicks: 2,
          x: 10.0,
          y: 20.0,
          timestampNS: 1_100_000_000
        )
      )
      #expect(
        up.events == [
          .pointer(
            PointerEvent(
              position: SIMD2(10.0, 20.0),
              button: expected,
              phase: .up,
              clickCount: 2,
              timestamp: 1.1
            )
          )
        ]
      )
    }
  }
}

extension SDL3EventTranslatorTests {
  @Test("Translates normal, natural-scroll flipped, fractional, and non-finite wheel events")
  func scrollWheelTranslation() {
    var translator = SDL3EventTranslator(activeWindowID: 1)

    let normal = translator.translateSynthetic(
      .mouseWheel(
        windowID: 1,
        x: 1.0,
        y: -1.0,
        flipped: false,
        mouseX: 40.0,
        mouseY: 50.0,
        timestampNS: 2_000_000_000
      )
    )
    #expect(
      normal.events == [
        .scroll(
          ScrollEvent(
            position: SIMD2(40.0, 50.0),
            delta: SIMD2(32.0, 32.0),
            phase: .discrete,
            isPrecise: false,
            timestamp: 2.0
          )
        )
      ]
    )

    // SDL3 already applies natural scrolling to wheel x/y when flipped == true.
    let flipped = translator.translateSynthetic(
      .mouseWheel(
        windowID: 1,
        x: 0.5,
        y: 0.25,
        flipped: true,
        mouseX: 40.0,
        mouseY: 50.0,
        timestampNS: 2_500_000_000
      )
    )
    #expect(
      flipped.events == [
        .scroll(
          ScrollEvent(
            position: SIMD2(40.0, 50.0),
            delta: SIMD2(5.0, -2.5),
            phase: .changed,
            isPrecise: true,
            isDirectionInvertedFromDevice: true,
            timestamp: 2.5
          )
        )
      ]
    )

    let nonFinite = translator.translateSynthetic(
      .mouseWheel(windowID: 1, x: .nan, y: .infinity, flipped: false, mouseX: .nan, mouseY: .nan)
    )
    #expect(
      nonFinite.events == [
        .scroll(
          ScrollEvent(position: SIMD2(40.0, 50.0), delta: .zero, phase: .discrete, isPrecise: false)
        )
      ]
    )
  }

  @Test("Trackpad precise scaling keeps mid-gesture integer deltas smooth and expires after 250ms")
  func preciseTrackpadScalingAndGestureWindow() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    let pos = SIMD2<Float>(120.0, 80.0)

    func wheel(_ x: Float, _ y: Float, flipped: Bool, tsNS: UInt64) -> [HostEvent] {
      translator.translateSynthetic(
        .mouseWheel(
          windowID: 1, x: x, y: y, flipped: flipped,
          mouseX: pos.x, mouseY: pos.y, timestampNS: tsNS
        )
      ).events
    }

    // 1. Fractional trackpad swipe uses 1:1 preciseScrollPixels (10.0) and opens gesture window.
    #expect(
      wheel(0.0, -0.5, flipped: true, tsNS: 1_000_000_000) == [
        .scroll(
          ScrollEvent(
            position: pos, delta: SIMD2(0.0, 5.0), phase: .changed, isPrecise: true,
            isDirectionInvertedFromDevice: true, timestamp: 1.0
          )
        )
      ]
    )

    // 2. Mid-gesture integer trackpad event 16 ms later stays in precise mode (10.0, no spike).
    #expect(
      wheel(0.0, -1.0, flipped: true, tsNS: 1_016_000_000) == [
        .scroll(
          ScrollEvent(
            position: pos, delta: SIMD2(0.0, 10.0), phase: .changed, isPrecise: true,
            isDirectionInvertedFromDevice: true, velocity: SIMD2(0, 625), timestamp: 1.016
          )
        )
      ]
    )

    // 3. Zero/non-finite wheel inside the gesture window stays discrete with zero delta.
    #expect(
      wheel(.nan, .infinity, flipped: false, tsNS: 1_032_000_000) == [
        .scroll(
          ScrollEvent(
            position: pos, delta: .zero, phase: .discrete, isPrecise: false, timestamp: 1.032
          )
        )
      ]
    )

    // 4. Discrete mouse wheel > 250 ms later uses scrollLinePixels (32.0).
    #expect(
      wheel(0.0, -1.0, flipped: false, tsNS: 1_300_000_000) == [
        .scroll(
          ScrollEvent(
            position: pos, delta: SIMD2(0.0, 32.0), phase: .discrete, isPrecise: false,
            timestamp: 1.3
          )
        )
      ]
    )
  }

  @Test("Precise scroll init sanitization, boundary timestamps, zero sign, and focus/leave resets")
  func preciseScrollEdgeCasesAndResets() throws {
    for invalid: Float in [.nan, .infinity, -.infinity, 0.0, -5.0] {
      let t = SDL3EventTranslator(activeWindowID: 1, preciseScrollPixels: invalid)
      #expect(t.preciseScrollPixels == SDL3EventTranslator.defaultPreciseScrollPixels)
    }
    #expect(
      SDL3EventTranslator(activeWindowID: 1, preciseScrollPixels: 12.5).preciseScrollPixels == 12.5)

    var t = SDL3EventTranslator(activeWindowID: 1)
    func nextScroll(_ x: Float, _ y: Float, flipped: Bool, tsNS: UInt64) throws -> ScrollEvent {
      let res = t.translateSynthetic(
        .mouseWheel(
          windowID: 1, x: x, y: y, flipped: flipped, mouseX: 10, mouseY: 20, timestampNS: tsNS
        )
      )
      guard case .scroll(let ev)? = res.events.first, res.events.count == 1 else {
        Issue.record("Expected single scroll event")
        throw CancellationError()
      }
      return ev
    }

    // timestampNS == 0 does not arm gesture window; horizontal-only wheel avoids -0.0.
    let tsZero = try nextScroll(0.5, 0.0, flipped: true, tsNS: 0)
    #expect(tsZero.delta == SIMD2(5.0, 0.0) && tsZero.delta.y.sign == .plus && tsZero.isPrecise)
    #expect(t.lastPreciseWheelTimestampNS == 0)
    let afterZero = try nextScroll(0.0, -1.0, flipped: false, tsNS: 0)
    #expect(
      afterZero.delta == SIMD2(0.0, 32.0) && !afterZero.isPrecise && afterZero.phase == .discrete)

    // Exact 250_000_000 ns boundary stays precise; 250_000_001 ns & non-monotonic are discrete.
    let base: UInt64 = 2_000_000_000
    _ = try nextScroll(0.0, -0.5, flipped: true, tsNS: base)
    let atBound = try nextScroll(0.0, -1.0, flipped: true, tsNS: base + 250_000_000)
    #expect(atBound.delta == SIMD2(0.0, 10.0) && atBound.isPrecise && atBound.phase == .changed)
    let pastBound = try nextScroll(0.0, -1.0, flipped: false, tsNS: base + 250_000_001)
    #expect(
      pastBound.delta == SIMD2(0.0, 32.0) && !pastBound.isPrecise && pastBound.phase == .discrete)
    let nonMono = try nextScroll(0.0, -1.0, flipped: false, tsNS: base - 1)
    #expect(nonMono.delta == SIMD2(0.0, 32.0) && !nonMono.isPrecise && nonMono.phase == .discrete)

    // windowFocusLost & windowMouseLeave reset gesture window; other window leave does not.
    _ = t.translateSynthetic(.windowMouseLeave(windowID: 99, timestampNS: base + 5_000_000))
    #expect(t.lastPreciseWheelTimestampNS == base)
    _ = t.translateSynthetic(.windowMouseLeave(windowID: 1, timestampNS: base + 5_000_000))
    #expect(t.lastPreciseWheelTimestampNS == 0)
    let afterLeave = try nextScroll(0.0, -1.0, flipped: false, tsNS: base + 10_000_000)
    #expect(afterLeave.delta == SIMD2(0.0, 32.0) && !afterLeave.isPrecise)

    _ = try nextScroll(0.0, -0.5, flipped: true, tsNS: base + 20_000_000)
    #expect(t.lastPreciseWheelTimestampNS == base + 20_000_000)
    _ = t.translateSynthetic(.windowFocusLost(windowID: 1))
    #expect(t.lastPreciseWheelTimestampNS == 0)
    let afterBlur = try nextScroll(0.0, -1.0, flipped: false, tsNS: base + 30_000_000)
    #expect(afterBlur.delta == SIMD2(0.0, 32.0) && !afterBlur.isPrecise)
  }

  @Test("Translates all SDL3 scancodes, modifiers, key repeat, and clears state on focus loss")
  func keyboardScancodesAndModifiers() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    let checks: [(UInt32, KeyCode)] = [
      (4, .a), (29, .z), (30, .digit1), (38, .digit9), (39, .digit0),
      (40, .enter), (88, .numpadEnter), (41, .escape), (42, .backspace), (43, .tab),
      (44, .space), (58, .f1), (69, .f12), (74, .home), (75, .pageUp),
      (76, .delete), (77, .end), (78, .pageDown), (79, .arrowRight),
      (80, .arrowLeft), (81, .arrowDown), (82, .arrowUp), (999, .unknown),
    ]
    for (scancode, expected) in checks {
      #expect(SDL3EventTranslator.mapScancode(scancode) == expected)
    }

    let combinedMods: UInt16 = 0x0002 | 0x0040 | 0x0200 | 0x0400 | 0x2000
    let expectedMods: KeyModifiers = [.shift, .control, .alt, .meta, .capsLock]
    let down = translator.translateSynthetic(
      .key(
        windowID: 1,
        scancode: 4,
        mod: combinedMods,
        down: true,
        repeatKey: true,
        timestampNS: 1_250_000_000
      )
    )
    #expect(
      down.events == [
        .modifiersChanged(expectedMods),
        .key(
          KeyEvent(
            code: .a,
            text: nil,
            modifiers: expectedMods,
            isRepeat: true,
            isDown: true,
            timestamp: 1.25
          )
        ),
      ]
    )

    let up = translator.translateSynthetic(
      .key(
        windowID: 1,
        scancode: 4,
        mod: 0,
        down: false,
        repeatKey: true,
        timestampNS: 1_500_000_000
      )
    )
    #expect(
      up.events == [
        .modifiersChanged([]),
        .key(
          KeyEvent(
            code: .a,
            text: nil,
            modifiers: [],
            isRepeat: false,
            isDown: false,
            timestamp: 1.5
          )
        ),
      ]
    )

    _ = translator.translateSynthetic(.key(windowID: 1, scancode: 42, mod: 0x0001, down: true))
    #expect(translator.pressedModifiers == [.shift])
    _ = translator.translateSynthetic(.windowFocusLost(windowID: 1))
    #expect(translator.pressedModifiers.isEmpty)
  }

  @Test("IME preedit/cancel/commit, multi-byte UTF-8 ranges, text-input deduplication, and wake")
  func imeAndWakeSuppression() {
    let wakeType: UInt32 = 0x8042
    var translator = SDL3EventTranslator(activeWindowID: 1, wakeEventType: wakeType)

    let wake = translator.translateSynthetic(.user(type: wakeType, windowID: 1))
    #expect(wake.events.isEmpty && !wake.needsRedraw && wake.wasWakeEvent)

    let otherUser = translator.translateSynthetic(.user(type: 0x8099, windowID: 1))
    #expect(otherUser.events.isEmpty && !otherUser.wasWakeEvent)

    translator.setTextInputActive(true)
    var physical = KeyEvent(code: .a)
    physical.awaitsTextInput = true
    #expect(
      translator.translateSynthetic(.key(windowID: 1, scancode: 4, down: true)).events
        == [.key(physical)]
    )
    #expect(
      translator.translateSynthetic(.key(windowID: 1, scancode: 4, down: false)).events
        == [.key(KeyEvent(code: .a, isDown: false))]
    )
    #expect(
      translator.translateSynthetic(.textInput(windowID: 1, text: "a")).events
        == [.ime(.commit("a", isIMECommit: false))]
    )

    let cmdZ = translator.translateSynthetic(
      .key(windowID: 1, scancode: 29, mod: 0x0400, down: true)
    )
    #expect(
      cmdZ.events == [
        .modifiersChanged([.meta]), .key(KeyEvent(code: .z, modifiers: [.meta], isDown: true)),
      ])
    let bs = translator.translateSynthetic(.key(windowID: 1, scancode: 42, down: true))
    #expect(bs.events == [.modifiersChanged([]), .key(KeyEvent(code: .backspace, isDown: true))])

    let cjk = translator.translateSynthetic(
      .textEditing(windowID: 1, text: "日本語", start: 1, length: 1)
    )
    #expect(cjk.events == [.ime(.preedit("日本語", 3..<6))])
    let endCaret = translator.translateSynthetic(
      .textEditing(windowID: 1, text: "日本", start: -1, length: -1)
    )
    #expect(endCaret.events == [.ime(.preedit("日本", 6..<6))])

    #expect(
      translator.translateSynthetic(.textEditing(windowID: 1, text: "", start: 0, length: 0)).events
        == [.ime(.cancel)]
    )
    #expect(
      translator.translateSynthetic(.textEditing(windowID: 1, text: nil, start: 0, length: 0))
        .events == [.ime(.cancel)]
    )
    #expect(translator.translateSynthetic(.textInput(windowID: 1, text: "")).events.isEmpty)
    #expect(translator.translateSynthetic(.textInput(windowID: 1, text: nil)).events.isEmpty)

    translator.setTextInputActive(false)
    let space = translator.translateSynthetic(.key(windowID: 1, scancode: 44, down: true))
    #expect(space.events == [.key(KeyEvent(code: .space, isDown: true))])
  }
}
