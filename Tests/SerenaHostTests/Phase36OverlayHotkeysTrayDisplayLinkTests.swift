import SerenaCore
import SerenaHostSPI
import SerenaLayout
import Synchronization
import Testing

@testable import SerenaHost

@Suite("Phase 36 Overlays, Global Shortcuts, System Tray, & 120 Hz DisplayLink")
struct Phase36OverlayHotkeysTrayDisplayLinkTests {
  @Test("OverlaySpec, WindowFrame, InputRegionRects, & SDL3 transparent/nonActivating flags")
  func overlayAndWindowTypesSanitization() {
    let frame = WindowFrame(x: .nan, y: 40, width: -10, height: 320)
    #expect(frame.x == 0 && frame.y == 40 && frame.width == 0 && frame.height == 320)
    #expect(frame.layoutRect == LayoutRect(x: 0, y: 40, width: 0, height: 320))

    let regions: InputRegionRects = [
      LayoutRect(x: 10, y: 20, width: 120, height: 40),
      LayoutRect(x: 0, y: 0, width: 0, height: 10),
      LayoutRect(x: .infinity, y: 0, width: 50, height: 50),
    ]
    #expect(regions.count == 1)
    #expect(regions.contains(x: 10, y: 20))
    #expect(regions.contains(x: 129.9, y: 59.9))
    #expect(!regions.contains(x: 130, y: 20))
    #expect(!regions.contains(x: .nan, y: 30))

    let hud = OverlaySpec.floatingHUD
    #expect(hud.nonActivating && hud.passThroughPointer && hud.windowLevel == .overlay)
    #expect(hud.behindWindowMaterial == .hudWindow)

    let palette = OverlaySpec.commandPalette
    #expect(palette.nonActivating && !palette.passThroughPointer && palette.canBecomeKey)
    #expect(palette.windowLevel == .floating)

    let cfg = WindowConfig(
      width: 400, height: 240, transparent: true, decorations: false, visible: false
    )
    let flags = SDL3WindowHost.buildWindowFlags(
      config: cfg, visible: false, overlaySpec: hud, videoDriverName: "cocoa"
    )
    #expect((flags & 0x4000_0000) != 0)
    #expect((flags & 0x0000_0010) != 0)
    #expect((flags & 0x0000_0008) != 0)
    #expect((flags & 0x0001_0000) != 0)
    #expect((flags & 0x0002_0000) != 0)
    #expect((flags & 0x8000_0000) != 0)
    let paletteFlags = SDL3WindowHost.buildWindowFlags(
      config: cfg, visible: false, overlaySpec: palette, videoDriverName: "cocoa"
    )
    #expect((paletteFlags & 0x8000_0000) == 0)
    #expect((paletteFlags & 0x0002_0000) != 0)
  }

  @Test("GlobalShortcutHoldMachine guarantees 1:1 Pressed/Released under repeat bursts")
  func chordHoldToTalkZeroRepeatDuplicates() {
    var state: GlobalShortcutHoldMachine.State = .idle
    var seq = AttemptSequence()

    let e1 = GlobalShortcutHoldMachine.step(
      state: &state, sequence: &seq, event: .chordDown(id: "ptt", timestamp: 1.0)
    )
    #expect(e1 == .one(.emitPressed(id: "ptt", timestamp: 1.0)))
    #expect(state == .chordHeld(id: "ptt"))

    for t in [1.05, 1.10, 1.15, 1.20] {
      let rep = GlobalShortcutHoldMachine.step(
        state: &state, sequence: &seq, event: .chordDown(id: "ptt", timestamp: t)
      )
      #expect(rep == .none)
    }

    let up = GlobalShortcutHoldMachine.step(
      state: &state, sequence: &seq, event: .chordUp(id: "ptt", timestamp: 1.4)
    )
    #expect(up == .one(.emitReleased(id: "ptt", timestamp: 1.4)))
    #expect(state == .idle)

    let strayUp = GlobalShortcutHoldMachine.step(
      state: &state, sequence: &seq, event: .chordUp(id: "ptt", timestamp: 1.5)
    )
    #expect(strayUp == .none)
  }

  @Test("GlobalShortcutHoldMachine handles double-tap-and-hold & intervening-key cancellation")
  func modifierDoubleTapAndHoldStateMachine() {
    var state: GlobalShortcutHoldMachine.State = .idle
    var seq = AttemptSequence()

    _ = GlobalShortcutHoldMachine.step(
      state: &state, sequence: &seq,
      event: .modifierDown(
        id: "voice", side: .rightAlt, mode: .doubleTapAndHold, window: 0.30, timestamp: 1.0
      )
    )
    let afterUp = GlobalShortcutHoldMachine.step(
      state: &state, sequence: &seq,
      event: .modifierUp(id: "voice", side: .rightAlt, timestamp: 1.08)
    )
    var scheduledAttempt: Attempt?
    afterUp.forEachEffect { eff in
      if case .scheduleWindowExpiry(let attempt, _) = eff { scheduledAttempt = attempt }
    }
    #expect(scheduledAttempt != nil)

    let stale = GlobalShortcutHoldMachine.step(
      state: &state, sequence: &seq,
      event: .windowExpired(attempt: Attempt(rawValue: 999), now: 10.0)
    )
    #expect(stale == .none)

    let secondDown = GlobalShortcutHoldMachine.step(
      state: &state, sequence: &seq,
      event: .modifierDown(
        id: "voice", side: .rightAlt, mode: .doubleTapAndHold, window: 0.30, timestamp: 1.20
      )
    )
    #expect(
      secondDown
        == .two(
          .cancelWindowExpiry(attempt: scheduledAttempt!),
          .emitPressed(id: "voice", timestamp: 1.20)
        )
    )
    let secondUp = GlobalShortcutHoldMachine.step(
      state: &state, sequence: &seq,
      event: .modifierUp(id: "voice", side: .rightAlt, timestamp: 2.10)
    )
    #expect(secondUp == .one(.emitReleased(id: "voice", timestamp: 2.10)))

    _ = GlobalShortcutHoldMachine.step(
      state: &state, sequence: &seq,
      event: .modifierDown(
        id: "tap", side: .function, mode: .doubleTap, window: 0.30, timestamp: 3.0
      )
    )
    _ = GlobalShortcutHoldMachine.step(
      state: &state, sequence: &seq,
      event: .modifierUp(id: "tap", side: .function, timestamp: 3.05)
    )
    let cancelled = GlobalShortcutHoldMachine.step(
      state: &state, sequence: &seq, event: .interveningKeyDown(timestamp: 3.10)
    )
    #expect(cancelled.count == 1 && state == .idle)
  }

  @Test("GlobalShortcutCenter detects conflicts, wakes, and pairs chord & modifier callbacks")
  func shortcutCenterConflictAndDispatch() {
    let mock = MockGlobalShortcutDriver()
    let spotlight = GlobalShortcut(key: .space, modifiers: [.meta])
    mock.setSimulatedConflict("Spotlight conflict", for: spotlight)

    let center = GlobalShortcutCenter(driver: mock)
    let wakes = Mutex(0)
    center.setWakeHandler { wakes.withLock { $0 += 1 } }
    #expect(center.checkConflict(for: spotlight, id: "launcher")?.reason == "Spotlight conflict")

    let received = Mutex<[GlobalShortcutEvent]>([])
    #expect(
      center.register(id: "launcher", shortcut: spotlight) { ev in
        received.withLock { $0.append(ev) }
      }
    )
    center.registerModifier(
      id: "fn-tap",
      trigger: GlobalModifierTrigger(side: .function, mode: .doubleTap, doubleTapWindowSeconds: 0.3)
    ) { ev in
      received.withLock { $0.append(ev) }
    }

    let nativeID = mock.registeredChords.keys.first!
    mock.injectNativeEvent(.chordDown(nativeID: nativeID, timestamp: 1.0))
    mock.injectNativeEvent(.chordDown(nativeID: nativeID, timestamp: 1.05))
    mock.injectNativeEvent(.chordUp(nativeID: nativeID, timestamp: 1.2))
    mock.injectNativeEvent(.modifierChanged(side: .function, isPressed: true, timestamp: 2.0))
    mock.injectNativeEvent(.modifierChanged(side: .function, isPressed: false, timestamp: 2.05))
    mock.injectNativeEvent(.modifierChanged(side: .function, isPressed: true, timestamp: 2.15))
    mock.injectNativeEvent(.modifierChanged(side: .function, isPressed: false, timestamp: 2.20))

    let polled = center.pollEvents(now: 2.25)
    #expect(
      polled == [
        .pressed(id: "launcher", timestamp: 1.0),
        .released(id: "launcher", timestamp: 1.2),
        .triggered(id: "fn-tap", timestamp: 2.15),
      ]
    )
    #expect(received.withLock { $0 } == polled && wakes.withLock { $0 } == 7)
    center.shutdown()
    #expect(mock.shutdownCount == 1)
  }

  @Test("SystemTrayCenter installs, updates, dispatches click/menu events, & shuts down cleanly")
  func systemTrayLifecycle() {
    let driver = MockSystemTrayDriver()
    let center = SystemTrayCenter(driver: driver)
    let events = Mutex<[SystemTrayEvent]>([])
    let spec = SystemTrayItemSpec(
      id: "status", title: "Serena", symbolName: "sparkles",
      iconRGBA: [UInt8](repeating: 255, count: 16), iconWidth: 2, iconHeight: 2,
      tooltip: "Serena Launcher",
      menuItems: [
        SystemTrayMenuItem(id: "open", title: "Open"),
        .separator(id: "sep"),
        SystemTrayMenuItem(id: "quit", title: "Quit"),
      ]
    )
    #expect(spec.iconRGBA?.count == 16)
    let installed = center.install(spec: spec, handler: { ev in events.withLock { $0.append(ev) } })
    #expect(installed)
    driver.simulateClick(itemID: "status")
    driver.simulateMenuSelection(itemID: "status", menuItemID: "quit")
    let drained = center.pollEvents()
    #expect(
      drained == [
        .clicked(itemID: "status"),
        .menuItemSelected(itemID: "status", menuItemID: "quit"),
      ]
    )
    #expect(events.withLock { $0 } == drained)
    center.shutdown()
    #expect(driver.shutdownCount == 1)
  }

  @Test("DisplayLinkStateMachine enforces Low Power, thermal, & ambient FPS caps")
  func displayLinkThermalAndPowerCaps() {
    var state = DisplayLinkStateMachine.State(
      policy: DisplayLinkPacingPolicy(coastDurationSeconds: 0.150),
      environment: DisplayEnvironmentInfo(maxRefreshHz: 120.0),
      isFocused: true
    )
    var seq = AttemptSequence()

    let started = DisplayLinkStateMachine.step(
      state: &state, sequence: &seq, event: .demandChanged(.interactive, now: 1.0)
    )
    #expect(started == .one(.startDisplayLink(targetFPS: 120.0)))
    let lp = DisplayLinkStateMachine.step(
      state: &state, sequence: &seq,
      event: .environmentChanged(
        DisplayEnvironmentInfo(maxRefreshHz: 120.0, isLowPowerMode: true), isFocused: true, now: 1.1
      )
    )
    #expect(lp == .one(.updateTargetFPS(60.0)))
    let crit = DisplayLinkStateMachine.step(
      state: &state, sequence: &seq,
      event: .environmentChanged(
        DisplayEnvironmentInfo(maxRefreshHz: 120.0, thermalState: .critical),
        isFocused: true, now: 1.2
      )
    )
    #expect(crit == .one(.updateTargetFPS(30.0)))
    _ = DisplayLinkStateMachine.step(
      state: &state, sequence: &seq,
      event: .environmentChanged(
        DisplayEnvironmentInfo(maxRefreshHz: 120.0), isFocused: true, now: 1.3
      )
    )
    let amb = DisplayLinkStateMachine.step(
      state: &state, sequence: &seq, event: .demandChanged(.ambient, now: 1.4)
    )
    #expect(amb == .one(.updateTargetFPS(30.0)))
  }

  @Test("DisplayLinkStateMachine enforces 150 ms warm coast -> idle with Attempt fencing")
  func displayLinkCoastAndAttemptFencing() {
    var state = DisplayLinkStateMachine.State(
      policy: DisplayLinkPacingPolicy(coastDurationSeconds: 0.150),
      environment: DisplayEnvironmentInfo(maxRefreshHz: 120.0)
    )
    var seq = AttemptSequence()
    _ = DisplayLinkStateMachine.step(
      state: &state, sequence: &seq, event: .demandChanged(.interactive, now: 1.0)
    )
    let coastEff = DisplayLinkStateMachine.step(
      state: &state, sequence: &seq, event: .demandChanged(.none, now: 2.0)
    )
    var coastAttempt: Attempt?
    coastEff.forEachEffect { eff in
      if case .scheduleCoastTimeout(let attempt, let due) = eff {
        coastAttempt = attempt
        #expect(abs(due - 2.150) < 1e-6)
      }
    }
    #expect(coastAttempt != nil && state.isRunning)
    #expect(
      DisplayLinkStateMachine.step(
        state: &state, sequence: &seq, event: .coastTimeout(attempt: coastAttempt!, now: 2.10)
      ) == .none
    )
    #expect(
      DisplayLinkStateMachine.step(
        state: &state, sequence: &seq,
        event: .coastTimeout(attempt: Attempt(rawValue: 999), now: 3.0)
      ) == .none
    )
    #expect(
      DisplayLinkStateMachine.step(
        state: &state, sequence: &seq, event: .coastTimeout(attempt: coastAttempt!, now: 2.150)
      ) == .one(.stopDisplayLink)
    )
    #expect(!state.isRunning)
  }

  @Test("DisplayLinkPacer produces strictly monotonic predicted scanout timestamps")
  func displayLinkPacerMonotonicTimestamps() {
    let pacer = DisplayLinkPacer(
      initialEnvironment: DisplayEnvironmentInfo(maxRefreshHz: 120.0),
      useNativeDisplayLink: false
    )
    pacer.setDemand(.interactive, now: 0.0)
    #expect(abs(pacer.effectiveRefreshHz - 120.0) < 1e-6)
    let t1 = pacer.nextPresentationTimestamp(now: 0.0)
    let t2 = pacer.nextPresentationTimestamp(now: 0.0)
    let t3 = pacer.nextPresentationTimestamp(now: 0.008)
    #expect(t1 > 0.0 && t2 > t1 && t3 > t2)
    pacer.setDemand(.none, now: 1.0)
    #expect(pacer.isRunning)
    pacer.pollCoasting(now: 1.20)
    #expect(!pacer.isRunning)
  }
}
