import SerenaCore
import SerenaLayout
import Testing

@testable import SerenaHost

@Suite("SDL3 macOS Native Scroll Bridge")
struct SDL3MacScrollBridgeTests {
  @Test("Precise trackpad phases map mayBegin, began, and changed 1:1 with native phases")
  func preciseTrackpadBeginAndChanged() throws {
    let mayBegin = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 120.0,
          y: 240.0,
          deltaX: 0.0,
          deltaY: 0.0,
          phase: 1,
          momentumPhase: 0,
          hasPrecise: 1,
          modifiers: 0,
          timestamp: 10.5
        )
      )
    )
    #expect(mayBegin.position == SIMD2<Float>(120.0, 240.0))
    #expect(mayBegin.delta == .zero)
    #expect(mayBegin.phase == .mayBegin)
    #expect(mayBegin.momentumPhase == .none)
    #expect(mayBegin.isPrecise)
    #expect(mayBegin.hasNativePhases)
    #expect(mayBegin.modifiers == [])
    #expect(mayBegin.timestamp == 10.5)

    let began = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 122.0,
          y: 244.0,
          deltaX: 4.5,
          deltaY: 12.25,
          phase: 2,
          momentumPhase: 0,
          hasPrecise: 1,
          timestamp: 10.51
        )
      )
    )
    #expect(began.phase == .began)
    #expect(began.momentumPhase == .none)
    #expect(began.delta == SIMD2<Float>(4.5, 12.25))
    #expect(began.isPrecise)
    #expect(began.hasNativePhases)

    let changed = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 122.0,
          y: 244.0,
          deltaX: -3.25,
          deltaY: 18.75,
          phase: 3,
          momentumPhase: 0,
          hasPrecise: 1,
          timestamp: 10.52
        )
      )
    )
    #expect(changed.phase == .changed)
    #expect(changed.momentumPhase == .none)
    #expect(changed.delta == SIMD2<Float>(-3.25, 18.75))
    #expect(changed.isPrecise)
    #expect(changed.hasNativePhases)
  }

  @Test("Precise trackpad ended and cancelled phases carry zero delta and .none momentum")
  func preciseTrackpadEndedAndCancelled() throws {
    let ended = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 122.0, y: 244.0, deltaX: 0.0, deltaY: 0.0,
          phase: 4, momentumPhase: 0, hasPrecise: 1, timestamp: 10.53
        )
      )
    )
    #expect(ended.phase == .ended && ended.momentumPhase == .none && ended.delta == .zero)
    #expect(ended.isPrecise && ended.hasNativePhases)

    let cancelled = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 122.0, y: 244.0, deltaX: 0.0, deltaY: 0.0,
          phase: 5, momentumPhase: 0, hasPrecise: 1, timestamp: 10.54
        )
      )
    )
    #expect(cancelled.phase == .cancelled && cancelled.momentumPhase == .none)
    #expect(cancelled.delta == .zero && cancelled.isPrecise && cancelled.hasNativePhases)
  }

  @Test("Momentum phases map to ScrollPhase.momentum with exact ScrollMomentumPhase and 1:1 delta")
  func momentumPhases() throws {
    let cases: [(UInt8, ScrollMomentumPhase, Float)] = [
      (1, .began, 24.0),
      (2, .changed, 14.5),
      (3, .ended, 0.0),
      (4, .cancelled, 0.0),
    ]
    for (rawMomentum, expectedMomentum, dy) in cases {
      let event = try #require(
        SDL3MacScrollBridge.translateSample(
          MacScrollSample(
            x: 300.0,
            y: 180.0,
            deltaX: 1.5,
            deltaY: dy,
            phase: 0,
            momentumPhase: rawMomentum,
            hasPrecise: 1,
            timestamp: 22.0 + Double(rawMomentum)
          )
        )
      )
      #expect(event.phase == .momentum)
      #expect(event.momentumPhase == expectedMomentum)
      #expect(event.delta == SIMD2<Float>(1.5, dy))
      #expect(event.isPrecise)
      #expect(event.hasNativePhases)
    }
  }

  @Test("Stationary zero-delta sample is skipped while non-zero or momentum samples pass through")
  func stationaryHandling() throws {
    let zeroStationary = SDL3MacScrollBridge.translateSample(
      MacScrollSample(
        x: 50.0,
        y: 60.0,
        deltaX: 0.0,
        deltaY: 0.0,
        phase: 6,
        momentumPhase: 0,
        hasPrecise: 1,
        timestamp: 30.0
      )
    )
    #expect(zeroStationary == nil)

    let nanStationary = SDL3MacScrollBridge.translateSample(
      MacScrollSample(
        x: 50.0,
        y: 60.0,
        deltaX: .nan,
        deltaY: .infinity,
        phase: 6,
        momentumPhase: 0,
        hasPrecise: 1,
        timestamp: 30.1
      )
    )
    #expect(nanStationary == nil)

    let movingStationary = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 50.0,
          y: 60.0,
          deltaX: 0.0,
          deltaY: 2.0,
          phase: 6,
          momentumPhase: 0,
          hasPrecise: 1,
          timestamp: 30.2
        )
      )
    )
    #expect(movingStationary.phase == .changed)
    #expect(movingStationary.delta == SIMD2<Float>(0.0, 2.0))
    #expect(movingStationary.hasNativePhases)

    let momentumStationary = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 50.0,
          y: 60.0,
          deltaX: 0.0,
          deltaY: 0.0,
          phase: 6,
          momentumPhase: 3,
          hasPrecise: 1,
          timestamp: 30.3
        )
      )
    )
    #expect(momentumStationary.phase == .momentum)
    #expect(momentumStationary.momentumPhase == .ended)
  }

  @Test("Non-precise notched wheel scales by 32 pt/line with .discrete phase and no native phases")
  func nonPreciseNotchedWheel() throws {
    let wheelDown = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 400.0,
          y: 250.0,
          deltaX: 0.0,
          deltaY: 1.0,
          phase: 0,
          momentumPhase: 0,
          hasPrecise: 0,
          timestamp: 40.0
        )
      )
    )
    #expect(wheelDown.phase == .discrete)
    #expect(wheelDown.momentumPhase == .none)
    #expect(wheelDown.delta == SIMD2<Float>(0.0, SDL3EventTranslator.defaultScrollLinePixels))
    #expect(wheelDown.delta.y == 32.0)
    #expect(!wheelDown.isPrecise)
    #expect(!wheelDown.hasNativePhases)

    let wheelHorizontal = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 400.0,
          y: 250.0,
          deltaX: 2.0,
          deltaY: -1.5,
          phase: 0,
          momentumPhase: 0,
          hasPrecise: 0,
          timestamp: 40.1
        )
      )
    )
    #expect(wheelHorizontal.phase == .discrete)
    #expect(wheelHorizontal.delta == SIMD2<Float>(64.0, -48.0))
    #expect(!wheelHorizontal.isPrecise)
    #expect(!wheelHorizontal.hasNativePhases)

    // Smooth-scroll device without OS phases keeps 1:1 scale and hasNativePhases == false.
    let phaselessPrecise = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 10.0,
          y: 20.0,
          deltaX: 0.0,
          deltaY: 7.5,
          phase: 0,
          momentumPhase: 0,
          hasPrecise: 1,
          timestamp: 40.2
        )
      )
    )
    #expect(phaselessPrecise.phase == .changed)
    #expect(phaselessPrecise.delta == SIMD2<Float>(0.0, 7.5))
    #expect(phaselessPrecise.isPrecise)
    #expect(!phaselessPrecise.hasNativePhases)
  }
}

extension SDL3MacScrollBridgeTests {
  @Test("Non-precise samples with non-zero OS phase stay .discrete and drop zero-delta markers")
  func nonPrecisePhasedMouseDriverNormalization() throws {
    // Zero-delta phase and momentum markers from non-precise wheel drivers are dropped.
    let zeroDeltaCases: [(UInt8, UInt8, Float, Float)] = [
      (1, 0, 0.0, 0.0),
      (2, 0, 0.0, 0.0),
      (4, 0, 0.0, 0.0),
      (5, 0, 0.0, 0.0),
      (6, 0, 0.0, 0.0),
      (0, 1, 0.0, 0.0),
      (0, 3, 0.0, 0.0),
      (3, 0, .nan, .infinity),
    ]
    for (phase, momentum, dx, dy) in zeroDeltaCases {
      let dropped = SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 200.0,
          y: 150.0,
          deltaX: dx,
          deltaY: dy,
          phase: phase,
          momentumPhase: momentum,
          hasPrecise: 0,
          timestamp: 45.0
        )
      )
      #expect(dropped == nil)
    }

    // Non-zero delta non-precise events stay strictly .discrete regardless of phase/momentum bits.
    let phasedWheel = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 200.0,
          y: 150.0,
          deltaX: 0.0,
          deltaY: 2.0,
          phase: 3,
          momentumPhase: 0,
          hasPrecise: 0,
          timestamp: 45.1
        )
      )
    )
    #expect(phasedWheel.phase == .discrete)
    #expect(phasedWheel.momentumPhase == .none)
    #expect(phasedWheel.delta == SIMD2<Float>(0.0, 64.0))
    #expect(!phasedWheel.isPrecise)
    #expect(!phasedWheel.hasNativePhases)

    let momentumWheel = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 200.0,
          y: 150.0,
          deltaX: -1.0,
          deltaY: 1.0,
          phase: 0,
          momentumPhase: 2,
          hasPrecise: 0,
          timestamp: 45.2
        )
      )
    )
    #expect(momentumWheel.phase == .discrete)
    #expect(momentumWheel.momentumPhase == .none)
    #expect(momentumWheel.delta == SIMD2<Float>(-32.0, 32.0))
    #expect(!momentumWheel.isPrecise)
    #expect(!momentumWheel.hasNativePhases)
  }

  @Test("Modifier bitmask decodes shift, control, option/alt, and command/meta cleanly")
  func modifierBitmaskDecoding() throws {
    #expect(SDL3MacScrollBridge.decodeModifiers(0) == [])
    #expect(SDL3MacScrollBridge.decodeModifiers(1 << 0) == [.shift])
    #expect(SDL3MacScrollBridge.decodeModifiers(1 << 1) == [.control])
    #expect(SDL3MacScrollBridge.decodeModifiers(1 << 2) == [.alt])
    #expect(SDL3MacScrollBridge.decodeModifiers(1 << 3) == [.meta])
    #expect(
      SDL3MacScrollBridge.decodeModifiers(0xFF) == [.shift, .control, .alt, .meta]
    )

    let event = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 10.0,
          y: 20.0,
          deltaX: 0.0,
          deltaY: 5.0,
          phase: 3,
          momentumPhase: 0,
          hasPrecise: 1,
          modifiers: (1 << 0) | (1 << 3),
          timestamp: 50.0
        )
      )
    )
    #expect(event.modifiers == [.shift, .meta])
  }

  @Test("hasNativeMacScrollMonitor suppresses duplicate SDL_EVENT_FINGER_* synthetic scroll phases")
  func nativeMacMonitorSuppressesSDLTouchFingers() {
    var translator = SDL3EventTranslator(
      activeWindowID: 1,
      hasNativeMacScrollMonitor: true
    )
    let pos = SIMD2<Float>(180.0, 140.0)
    _ = translator.translateSynthetic(
      .mouseMotion(windowID: 1, x: pos.x, y: pos.y, timestampNS: 100_000_000)
    )

    // Two fingers down, lift, and cancel emit zero synthetic scroll events.
    #expect(
      translator.translateSynthetic(
        .finger(windowID: 1, touchID: 1, fingerID: 1, phase: .down, timestampNS: 200_000_000)
      ).events.isEmpty
    )
    #expect(
      translator.translateSynthetic(
        .finger(windowID: 1, touchID: 1, fingerID: 2, phase: .down, timestampNS: 205_000_000)
      ).events.isEmpty
    )
    #expect(!translator.isTwoFingerTrackpadContact)
    #expect(translator.activeTouchFingers.isEmpty)

    #expect(
      translator.translateSynthetic(
        .finger(windowID: 1, touchID: 1, fingerID: 2, phase: .up, timestampNS: 250_000_000)
      ).events.isEmpty
    )
    #expect(
      translator.translateSynthetic(
        .finger(windowID: 1, touchID: 1, fingerID: 1, phase: .canceled, timestampNS: 260_000_000)
      ).events.isEmpty
    )

    // Focus loss and mouse leave emit only their own events with zero spurious scroll cancel.
    let focusLost = translator.translateSynthetic(.windowFocusLost(windowID: 1))
    #expect(focusLost.events == [.focusChange(false), .scenePhaseChange(.inactive)])
    let mouseLeave = translator.translateSynthetic(
      .windowMouseLeave(windowID: 1, timestampNS: 270_000_000)
    )
    #expect(
      mouseLeave.events == [
        .pointer(PointerEvent(position: pos, phase: .exited, timestamp: 0.27))
      ]
    )
  }

  static var isMacOS: Bool {
    #if os(macOS)
      true
    #else
      false
    #endif
  }

  @Test("Pure-Swift SerenaMacWindow scroll sample translation runs cleanly on macOS")
  func macScrollPureSwiftSampleTranslation() throws {
    let event = try #require(
      SDL3MacScrollBridge.translateSample(
        MacScrollSample(
          x: 64.0, y: 96.0, deltaX: -2.5, deltaY: 11.25,
          phase: 3, momentumPhase: 0, hasPrecise: 1,
          modifiers: (1 << 0) | (1 << 2), timestamp: 123.456
        )
      )
    )
    #expect(event.position == SIMD2<Float>(64.0, 96.0))
    #expect(event.delta == SIMD2<Float>(-2.5, 11.25))
    #expect(event.phase == .changed && event.momentumPhase == .none)
    #expect(event.isPrecise && event.hasNativePhases && event.modifiers == [.shift, .alt])
    #expect(MemoryLayout<MacScrollSample>.size == 32)
  }

  @Test("Native scroll draining syncs translator.lastPointerPosition and MacScrollSample is 32B")
  func pointerSyncAndSampleLayout() {
    #expect(MemoryLayout<MacScrollSample>.size == 32)

    var translator = SDL3EventTranslator(activeWindowID: 1, hasNativeMacScrollMonitor: true)
    var windowState = WindowState(config: WindowConfig(width: 800.0, height: 600.0))
    var output: [HostEvent] = []
    let scroll = ScrollEvent(
      position: SIMD2<Float>(312.5, 428.0),
      delta: SIMD2<Float>(0.0, 16.0),
      phase: .changed,
      momentumPhase: .none,
      isPrecise: true,
      hasNativePhases: true,
      timestamp: 99.0
    )
    SDL3WindowHost.appendNativeScrollEvents(
      [.scroll(scroll)],
      translator: &translator,
      windowState: &windowState,
      output: &output
    )
    #expect(translator.lastPointerPosition == SIMD2<Float>(312.5, 428.0))
    #expect(output == [.scroll(scroll)])
  }
}

extension SDL3LiveIntegrationTests {
  @Test(
    "Dummy video driver skips macOS scroll monitor install and null NSWindow is rejected",
    .enabled(if: SDL3TestEnv.isSDL3Available)
  )
  func dummyDriverAndNullWindowSafety() throws {
    let host = try SDL3WindowHost(
      config: WindowConfig(
        title: "Dummy Scroll Bridge", width: 320.0, height: 240.0, visible: false),
      videoDriverOverride: "dummy"
    )
    defer { host.close() }

    #expect(host.videoDriverName == "dummy")
    #expect(!host.hasNativeMacScrollMonitor)
    #expect(
      SDL3MacScrollBridge.install(
        nsWindow: NativeSurfaceHandle(bitPattern: 0),
        wakeShared: host.wakeShared
      ) == nil
    )
    _ = host.pollEvents()
    _ = host.waitEvents(timeoutMilliseconds: 0)
  }

  @Test(
    "SDL3MacScrollBridge install, concurrent drain, idempotent uninstall, and deinit",
    .enabled(if: SDL3MacScrollBridgeTests.isMacOS && SDL3TestEnv.isSDL3Available)
  )
  func macScrollBridgeLifecycleAndConcurrentUninstall() async throws {
    #if os(macOS)
      let host = try SDL3WindowHost(
        config: WindowConfig(
          title: "Scroll Bridge Lifecycle", width: 320.0, height: 240.0, visible: false),
        videoDriverOverride: "dummy"
      )
      defer { host.close() }

      // Off-main synthetic pointer is defensively rejected without dereferencing memory.
      #expect(
        SDL3MacScrollBridge.install(
          nsWindow: NativeSurfaceHandle(bitPattern: 0x1000),
          wakeShared: host.wakeShared
        ) == nil
      )

      let panelHandle = try #require(
        await MainActor.run {
          MacOverlayPanel.createNativePanel(
            frame: LayoutRect(x: 0, y: 0, width: 320, height: 240),
            spec: .floatingHUD
          )
        }
      )
      let bridge = try #require(
        await MainActor.run {
          SDL3MacScrollBridge.install(nsWindow: panelHandle, wakeShared: host.wakeShared)
        }
      )
      #expect(bridge.drainEvents().isEmpty)

      await withTaskGroup(of: Void.self) { group in
        for _ in 0..<4 {
          group.addTask {
            for _ in 0..<32 {
              _ = bridge.drainEvents()
            }
          }
        }
        group.addTask {
          bridge.uninstall()
          bridge.uninstall()
        }
      }
      #expect(bridge.drainEvents().isEmpty)

      // Dropping without explicit uninstall exercises deinit without leaking or retain cycles.
      do {
        let transient = await MainActor.run {
          SDL3MacScrollBridge.install(nsWindow: panelHandle, wakeShared: host.wakeShared)
        }
        #expect(transient != nil)
        #expect(transient?.drainEvents().isEmpty == true)
      }
      await MainActor.run {
        MacOverlayPanel.destroyNativePanel(panelHandle)
      }
    #endif
  }
}
