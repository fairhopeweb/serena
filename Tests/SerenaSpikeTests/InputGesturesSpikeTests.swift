import SerenaCore
import SerenaHostSPI
import Testing

@testable import SerenaHost
@testable import SerenaUI

@Suite("Desktop input key maps and pinch ABI")
struct InputGesturesSpikeTests {
  @Test("SDL, keyboard shortcuts, Carbon and native menu equivalents agree on all added keys")
  func keyMap() throws {
    let rows: [(KeyCode, UInt32, UInt32, KeyEquivalent)] = [
      (.minus, 45, 0x1B, .minus),
      (.equal, 46, 0x18, .equal),
      (.leftBracket, 47, 0x21, .leftBracket),
      (.rightBracket, 48, 0x1E, .rightBracket),
      (.backslash, 49, 0x2A, .backslash),
      (.nonUSBackslash, 100, 0x0A, .nonUSBackslash),
      (.semicolon, 51, 0x29, .semicolon),
      (.quote, 52, 0x27, .quote),
      (.grave, 53, 0x32, .grave),
      (.comma, 54, 0x2B, .comma),
      (.period, 55, 0x2F, .period),
      (.slash, 56, 0x2C, .slash),
      (.capsLock, 57, 0x39, .capsLock),
      (.numpadEnter, 88, 0x4C, .numpadEnter),
      (.numpadPlus, 87, 0x45, .numpadPlus),
      (.numpadMinus, 86, 0x4E, .numpadMinus),
      (.numpadMultiply, 85, 0x43, .numpadMultiply),
      (.numpadDivide, 84, 0x4B, .numpadDivide),
      (.numpadDecimal, 99, 0x41, .numpadDecimal),
    ]
    #expect(rows.count == 19)
    for (code, scan, carbon, equivalent) in rows {
      #expect(SDL3EventTranslator.mapScancode(scan) == code)
      #expect(MacCarbonKeyMap.carbonKeyCode(for: code) == carbon)
      #expect(equivalent.matches(KeyEvent(code: code)))
      let item = CommandMenuItem("Shortcut", shortcut: code) {}
      #expect(item.keyEquivalent == code.menuCharacter)
      #expect(item.shortcutCode == code)
      #expect(item.keyEquivalent != nil)
      #expect(
        SDL3EventTranslator.isPrintableCharacterKey(code)
          == (code != .capsLock && code != .numpadEnter)
      )
    }
    #expect(!KeyEquivalent.numpadMinus.matches(KeyEvent(code: .minus)))
    #expect(!KeyEquivalent.minus.matches(KeyEvent(code: .numpadMinus)))
    #expect(!KeyEquivalent.period.matches(KeyEvent(code: .numpadDecimal)))
    #expect(!KeyEquivalent.slash.matches(KeyEvent(code: .numpadDivide)))
    #expect(!KeyEquivalent.numpadEnter.matches(KeyEvent(code: .enter)))
  }

  @Test("Layout characters drive shortcuts independently of physical key positions")
  func internationalKeyboards() throws {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    let rows: [(UInt32, UInt32, KeyCode, String, KeyEquivalent)] = [
      (28, 0x7A, .z, "z", "z"), (29, 0x79, .y, "y", "y"),
      (20, 0x61, .a, "a", "a"), (4, 0x71, .q, "q", "q"),
      (30, 0x26, .digit1, "&", "&"), (45, 0xDF, .minus, "ß", "ß"),
      (100, 0x3C, .nonUSBackslash, "<", .nonUSBackslash),
    ]
    for (scancode, symbol, expectedCode, character, equivalent) in rows {
      let translated = translator.translateSynthetic(
        .key(scancode: scancode, key: symbol, mod: 0x0400, down: true)
      )
      guard case .key(let event)? = translated.events.last else {
        Issue.record("Expected a physical event")
        continue
      }
      #expect(event.code == expectedCode)
      #expect(event.unshiftedCharacter == character)
      #expect(KeyboardShortcut(equivalent).matches(event))
      if character == "ß" { #expect(!KeyboardShortcut(.minus).matches(event)) }
    }
  }

  @Test("SDL pinch ABI preserves window, phase and relative scale at the last pointer")
  func pinch() {
    var translator = SDL3EventTranslator(activeWindowID: 4)
    let point = SIMD2<Float>(7, 9)
    _ = translator.translateSynthetic(.mouseMotion(windowID: 4, x: point.x, y: point.y))
    let phases: [(GestureInputPhase, Float, Float)] = [
      (.began, 0, 0), (.changed, 1.25, 0.25), (.changed, 1, 0), (.ended, 0, 0),
    ]
    for (phase, scale, delta) in phases {
      let value = SDL3DecodedEvent.pinch(windowID: 4, phase: phase, scale: scale, timestampNS: 42)
      #expect(SDL3EventCodec.roundTripThroughCStruct(value) == value)
      let result = translator.translateSynthetic(value)
      #expect(
        result.events == [.magnify(MagnifyEvent(delta: delta, position: point, phase: phase))])
    }
    let foreign = SDL3DecodedEvent.pinch(windowID: 7, phase: .changed, scale: 1.2, timestampNS: 43)
    #expect(translator.translateSynthetic(foreign).events.isEmpty)
    var native = SDL3EventTranslator(activeWindowID: 7, hasNativeMacScrollMonitor: true)
    #expect(native.translateSynthetic(foreign).events.isEmpty)
    #expect(
      native.translateSynthetic(
        .mouseWheel(windowID: 7, x: 0, y: 1, mouseX: 7, mouseY: 9)
      ).events.isEmpty)
  }

  @Test("Inactive hover tracking is opt-in and reaches the native window configuration")
  @AppActor
  func trackingOptIn() throws {
    let window = Window("Tracking", id: "tracking", width: 200, height: 100) { Color.red }
    let standard = try #require(AppSceneCatalog.resolve(scene: window).windows.first)
    let tracked = try #require(
      AppSceneCatalog.resolve(scene: window.drawsWhileInactive()).windows.first)
    #expect(!standard.makeWindowConfig().drawsWhileInactive)
    #expect(tracked.makeWindowConfig().drawsWhileInactive)
  }

  @Test("Late native modifier batches cannot restore held keys after resigning focus")
  func lateModifiers() {
    var translator = SDL3EventTranslator(activeWindowID: 1, hasNativeMacScrollMonitor: true)
    var state = WindowState(config: WindowConfig(width: 200, height: 100))
    var output: [HostEvent] = []
    func drain() {
      SDL3WindowHost.appendNativeScrollEvents(
        [.modifiersChanged(.meta)], translator: &translator, windowState: &state, output: &output
      )
    }
    drain()
    #expect(output == [.modifiersChanged(.meta)])
    #expect(translator.pressedModifiers == .meta)
    let inactive = translator.translateSynthetic(.appWillEnterBackground)
    #expect(inactive.events.contains(.modifiersChanged([])))
    drain()
    #expect(output.count == 1)
    #expect(translator.pressedModifiers.isEmpty)
    _ = translator.translateSynthetic(.appDidEnterForeground)
    state.isFocused = false
    drain()
    #expect(output.count == 1)
  }

  @Test("Native logical-point velocity, natural scroll and phase survive bridge translation")
  func nativeSamples() throws {
    var sampler = ScrollVelocitySampler()
    #expect(sampler.sample(.zero, at: 1) == .zero)
    let velocity = sampler.sample(SIMD2(2, 4), at: 1.125)
    #expect(velocity == SIMD2(16, 32))
    #expect(sampler.sample(SIMD2(2, 4), at: 1.125) == .zero)
    #expect(sampler.sample(SIMD2(2, 4), at: 3) == .zero)
    let sample = MacScrollSample(
      deltaX: 2, deltaY: 4, phase: MacScrollPhase.changed.rawValue, isPrecise: true,
      isDirectionInvertedFromDevice: true, velocity: velocity, timestamp: 1.125
    )
    let event = try #require(SDL3MacScrollBridge.translateSample(sample))
    #expect(event.phase == .changed && event.hasNativePhases)
    #expect(event.velocity == velocity)
    #expect(event.isDirectionInvertedFromDevice && event.isPrecise)
  }
}
