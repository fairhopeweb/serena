import CSDL3
import SerenaCore
import SerenaHostSPI
import Testing

@testable import SerenaHost

@Suite("SDL3 Touch Finger ABI, Routing & Trackpad Lifecycle")
struct SDL3TouchFingerTests {
  @Test("SerenaSDLTouchFingerEvent matches exact 56-byte SDL 3.4 ABI and decodes 0x700/701/703")
  func touchFingerCStructABIAndDecode() {
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.size == 56)
    let eventUnionSize = unsafe MemoryLayout<SerenaSDLEvent>.size
    #expect(eventUnionSize == 128)
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.offset(of: \.type) == 0)
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.offset(of: \.reserved) == 4)
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.offset(of: \.timestamp) == 8)
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.offset(of: \.touchID) == 16)
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.offset(of: \.fingerID) == 24)
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.offset(of: \.x) == 32)
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.offset(of: \.y) == 36)
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.offset(of: \.dx) == 40)
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.offset(of: \.dy) == 44)
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.offset(of: \.pressure) == 48)
    #expect(MemoryLayout<SerenaSDLTouchFingerEvent>.offset(of: \.windowID) == 52)

    let cases: [(UInt32, SDL3FingerPhase)] = [
      (0x700, .down),
      (0x701, .up),
      (0x703, .canceled),
    ]
    for (rawType, expectedPhase) in cases {
      let decoded = SDL3EventCodec.roundTripThroughCStruct(
        .finger(
          windowID: 7,
          touchID: 0x0102_0304_0506_0708,
          fingerID: 42,
          phase: expectedPhase,
          timestampNS: 1_234_567_890
        )
      )
      #expect(
        decoded
          == .finger(
            windowID: 7,
            touchID: 0x0102_0304_0506_0708,
            fingerID: 42,
            phase: expectedPhase,
            timestampNS: 1_234_567_890
          )
      )
      var raw = unsafe SerenaSDLEvent()
      unsafe raw.tfinger = SerenaSDLTouchFingerEvent(
        type: rawType,
        reserved: 0,
        timestamp: 9_000_000,
        touchID: 11,
        fingerID: 22,
        x: 0.5,
        y: 0.25,
        dx: 0.01,
        dy: -0.02,
        pressure: 1.0,
        windowID: 3
      )
      let fromRaw = unsafe SDL3EventCodec.decode(raw)
      #expect(
        fromRaw
          == .finger(
            windowID: 3,
            touchID: 11,
            fingerID: 22,
            phase: expectedPhase,
            timestampNS: 9_000_000
          )
      )
    }
  }

  @Test("SDL3EventRouter routes targeted finger events by windowID and broadcasts windowID == 0")
  func fingerEventRouting() {
    let targeted = SDL3DecodedEvent.finger(
      windowID: 2, touchID: 1, fingerID: 10, phase: .down, timestampNS: 100
    )
    let global = SDL3DecodedEvent.finger(
      windowID: 0, touchID: 1, fingerID: 11, phase: .down, timestampNS: 200
    )
    #expect(targeted.routeTarget == .window(2))
    #expect(global.routeTarget == .broadcast)

    let router = SDL3EventRouter()
    router.register(windowID: 1)
    router.register(windowID: 2)

    let directFor1 = router.routePolledBatch([targeted, global], forWindowID: 1)
    #expect(directFor1 == [global])
    #expect(router.drainInbox(forWindowID: 2) == [targeted, global])
  }

  @Test("1-finger touches, duplicate downs, and 3rd finger transitions emit no spurious events")
  func singleAndThreeFingerContactGuards() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    let pos = SIMD2<Float>(160.0, 90.0)
    _ = translator.translateSynthetic(
      .mouseMotion(windowID: 1, x: pos.x, y: pos.y, timestampNS: 100_000_000)
    )

    // 1-finger touch down + up emits nothing.
    #expect(
      translator.translateSynthetic(
        .finger(windowID: 1, touchID: 1, fingerID: 1, phase: .down, timestampNS: 200_000_000)
      ).events.isEmpty
    )
    #expect(
      translator.translateSynthetic(
        .finger(windowID: 1, touchID: 1, fingerID: 1, phase: .up, timestampNS: 210_000_000)
      ).events.isEmpty
    )

    // Duplicate down for same finger does not trigger 2-finger contact.
    #expect(
      translator.translateSynthetic(
        .finger(windowID: 1, touchID: 1, fingerID: 1, phase: .down, timestampNS: 300_000_000)
      ).events.isEmpty
    )
    #expect(
      translator.translateSynthetic(
        .finger(windowID: 1, touchID: 1, fingerID: 1, phase: .down, timestampNS: 305_000_000)
      ).events.isEmpty
    )

    // Enter 2-finger contact, then add & lift a 3rd finger with zero duplicate scroll events.
    _ = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 2, phase: .down, timestampNS: 310_000_000)
    )
    #expect(
      translator.translateSynthetic(
        .finger(windowID: 1, touchID: 1, fingerID: 3, phase: .down, timestampNS: 330_000_000)
      ).events.isEmpty
    )
    #expect(
      translator.translateSynthetic(
        .finger(windowID: 1, touchID: 1, fingerID: 3, phase: .up, timestampNS: 335_000_000)
      ).events.isEmpty
    )
    #expect(translator.isTwoFingerTrackpadContact)
  }
}

extension SDL3TouchFingerTests {
  @Test("2-finger trackpad lifecycle emits .began/.changed/.ended, keeps integer ticks precise")
  func twoFingerTrackpadLifecycle() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    let pos = SIMD2<Float>(160.0, 90.0)
    _ = translator.translateSynthetic(
      .mouseMotion(windowID: 1, x: pos.x, y: pos.y, timestampNS: 100_000_000)
    )

    _ = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 1, phase: .down, timestampNS: 300_000_000)
    )

    // 2nd finger down transitions 1 -> 2 and immediately emits .began.
    let began = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 2, phase: .down, timestampNS: 310_000_000)
    )
    #expect(
      began.events == [
        .scroll(
          ScrollEvent(
            position: pos, delta: .zero, phase: .began, isPrecise: true, timestamp: 0.31
          )
        )
      ]
    )

    // Integer wheel delta while 2 fingers are down stays precise (10.0 pt, zero 3.2x spike).
    let intWheel = translator.translateSynthetic(
      .mouseWheel(
        windowID: 1, x: 0.0, y: -1.0, flipped: true,
        mouseX: pos.x, mouseY: pos.y, timestampNS: 320_000_000
      )
    )
    #expect(
      intWheel.events == [
        .scroll(
          ScrollEvent(
            position: pos, delta: SIMD2(0.0, 10.0), phase: .changed, isPrecise: true,
            isDirectionInvertedFromDevice: true, timestamp: 0.32
          )
        )
      ]
    )

    // Lifting 2nd finger (2 -> 1) emits .ended immediately; lifting 1st emits nothing.
    let ended = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 2, phase: .up, timestampNS: 340_000_000)
    )
    #expect(
      ended.events == [
        .scroll(
          ScrollEvent(
            position: pos, delta: .zero, phase: .ended, isPrecise: true, timestamp: 0.34
          )
        )
      ]
    )
    #expect(
      translator.translateSynthetic(
        .finger(windowID: 1, touchID: 1, fingerID: 1, phase: .up, timestampNS: 345_000_000)
      ).events.isEmpty
    )
  }

  @Test("Finger cancel, focus loss, mouse leave, and 16-finger cap behave cleanly")
  func fingerCancelFocusLossLeaveAndCap() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    let pos = SIMD2<Float>(40.0, 60.0)
    _ = translator.translateSynthetic(
      .mouseMotion(windowID: 1, x: pos.x, y: pos.y, timestampNS: 10_000_000)
    )

    // 1. Finger canceled transitions 2 -> 1 and emits .cancelled.
    _ = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 1, phase: .down, timestampNS: 20_000_000)
    )
    _ = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 2, phase: .down, timestampNS: 25_000_000)
    )
    let canceled = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 2, phase: .canceled, timestampNS: 30_000_000)
    )
    #expect(
      canceled.events == [
        .scroll(
          ScrollEvent(
            position: pos, delta: .zero, phase: .cancelled, isPrecise: true, timestamp: 0.03
          )
        )
      ]
    )

    // 2. Focus loss while 2 fingers active emits .cancelled scroll then .focusChange(false).
    _ = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 3, phase: .down, timestampNS: 40_000_000)
    )
    let focusLost = translator.translateSynthetic(.windowFocusLost(windowID: 1))
    #expect(
      focusLost.events == [
        .scroll(
          ScrollEvent(
            position: pos, delta: .zero, phase: .cancelled, isPrecise: true, timestamp: 0.0
          )
        ),
        .focusChange(false),
        .scenePhaseChange(.inactive),
      ]
    )
    #expect(translator.activeTouchFingers.isEmpty)
    #expect(!translator.isTwoFingerTrackpadContact)

    // 3. Mouse leave while 2 fingers active emits .cancelled scroll then .pointer(.exited).
    _ = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 2, fingerID: 1, phase: .down, timestampNS: 50_000_000)
    )
    _ = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 2, fingerID: 2, phase: .down, timestampNS: 55_000_000)
    )
    let left = translator.translateSynthetic(
      .windowMouseLeave(windowID: 1, timestampNS: 60_000_000)
    )
    #expect(
      left.events == [
        .scroll(
          ScrollEvent(
            position: pos, delta: .zero, phase: .cancelled, isPrecise: true, timestamp: 0.06
          )
        ),
        .pointer(PointerEvent(position: pos, phase: .exited, timestamp: 0.06)),
      ]
    )
    #expect(translator.activeTouchFingers.isEmpty)

    // 4. Active finger tracking caps strictly at 16 entries.
    for fingerID: UInt64 in 1...24 {
      _ = translator.translateSynthetic(
        .finger(
          windowID: 1, touchID: 3, fingerID: fingerID, phase: .down,
          timestampNS: 100_000_000 + fingerID * 1_000_000
        )
      )
    }
    #expect(translator.activeTouchFingers.count == SDL3EventTranslator.maxTrackedTouchFingers)
  }

  @Test("Stale activeTouchFingers prune after 2s while active wheel scrolling refreshes contact")
  func staleTouchFingerPruningAndActiveScrollRefresh() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    let pos = SIMD2<Float>(80.0, 90.0)
    _ = translator.translateSynthetic(
      .mouseMotion(windowID: 1, x: pos.x, y: pos.y, timestampNS: 100_000_000)
    )

    // 1. Two fingers down at 1.0 s, dropped FINGER_UP, then discrete wheel at 3.5 s (> 2 s).
    _ = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 1, phase: .down, timestampNS: 1_000_000_000)
    )
    _ = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 2, phase: .down, timestampNS: 1_005_000_000)
    )
    let afterStale = translator.translateSynthetic(
      .mouseWheel(
        windowID: 1, x: 0.0, y: -1.0, flipped: false,
        mouseX: pos.x, mouseY: pos.y, timestampNS: 3_500_000_000
      )
    )
    #expect(
      afterStale.events == [
        .scroll(
          ScrollEvent(
            position: pos, delta: .zero, phase: .cancelled, isPrecise: true, timestamp: 3.5
          )
        ),
        .scroll(
          ScrollEvent(
            position: pos, delta: SIMD2(0.0, 32.0), phase: .discrete, isPrecise: false,
            timestamp: 3.5
          )
        ),
      ]
    )
    #expect(translator.activeTouchFingers.isEmpty)
    #expect(!translator.isTwoFingerTrackpadContact)

    // 2. Dropped 1-finger down at 4.0 s is pruned before a new 1-finger down at 6.5 s (no .began).
    _ = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 10, phase: .down, timestampNS: 4_000_000_000)
    )
    let freshSingle = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 11, phase: .down, timestampNS: 6_500_000_000)
    )
    #expect(freshSingle.events.isEmpty)
    #expect(translator.activeTouchFingers.count == 1)

    // 3. Continuous slow scrolling over 3 s refreshes finger timestamps without false pruning.
    _ = translator.translateSynthetic(
      .finger(windowID: 1, touchID: 1, fingerID: 12, phase: .down, timestampNS: 6_510_000_000)
    )
    #expect(translator.isTwoFingerTrackpadContact)
    for step: UInt64 in 1...6 {
      let ts = 6_510_000_000 + step * 500_000_000
      let wheel = translator.translateSynthetic(
        .mouseWheel(
          windowID: 1, x: 0.0, y: -1.0, flipped: true,
          mouseX: pos.x, mouseY: pos.y, timestampNS: ts
        )
      )
      #expect(wheel.events.count == 1)
      #expect(translator.isTwoFingerTrackpadContact)
    }
  }
}
