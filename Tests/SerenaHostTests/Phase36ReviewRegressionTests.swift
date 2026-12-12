import SerenaCore
import SerenaHostSPI
import SerenaLayout
import Synchronization
import Testing

@testable import SerenaHost

#if os(macOS)
  import SerenaMacWindow
#endif

@Suite("Phase 36 Independent Review Blocker Regressions")
struct Phase36ReviewRegressionTests {
  @Test("Blocker 4: Modifier-only registration activates driver without registering any chord")
  func modifierOnlyRegistrationActivatesDriverWithoutChord() {
    let mock = MockGlobalShortcutDriver()
    let center = GlobalShortcutCenter(driver: mock)
    #expect(mock.modifierActivationCount == 0)

    center.registerModifier(
      id: "ptt-fn",
      trigger: GlobalModifierTrigger(side: .function, mode: .hold)
    )
    #expect(mock.modifierActivationCount == 1)
    #expect(mock.registeredChords.isEmpty)

    let received = Mutex<[GlobalShortcutEvent]>([])
    center.registerModifier(
      id: "ptt-opt",
      trigger: GlobalModifierTrigger(side: .rightAlt, mode: .hold)
    ) { ev in received.withLock { $0.append(ev) } }
    #expect(mock.modifierActivationCount == 2)

    mock.injectNativeEvent(.modifierChanged(side: .rightAlt, isPressed: true, timestamp: 1.0))
    mock.injectNativeEvent(.modifierChanged(side: .rightAlt, isPressed: false, timestamp: 1.5))
    let polled = center.pollEvents(now: 1.6)
    #expect(
      polled == [.pressed(id: "ptt-opt", timestamp: 1.0), .released(id: "ptt-opt", timestamp: 1.5)]
    )
    center.shutdown()
  }

  @Test("Blocker 7: DisplayLinkPacer automatically stops after coast window without pollCoasting")
  func displayLinkPacerAutoStopsAfterCoastWindow() async {
    let pacer = DisplayLinkPacer(
      policy: DisplayLinkPacingPolicy(coastDurationSeconds: 0.025),
      initialEnvironment: DisplayEnvironmentInfo(maxRefreshHz: 120.0),
      useNativeDisplayLink: true
    )
    let ticks = Atomic<Int>(0)
    pacer.setOnTick { ticks.add(1, ordering: .relaxed) }
    pacer.setDemand(.interactive, now: 1.0)
    #expect(pacer.isRunning)

    pacer.setDemand(.none, now: 1.01)
    #expect(pacer.isRunning)

    let deadline = ContinuousClock.now + .milliseconds(1_000)
    while pacer.isRunning && ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(5))
    }
    #expect(!pacer.isRunning)
    #expect(pacer.state.phase == .idle)

    let afterStopTicks = ticks.load(ordering: .acquiring)
    try? await Task.sleep(for: .milliseconds(45))
    let laterTicks = ticks.load(ordering: .acquiring)
    #expect(laterTicks == afterStopTicks)
  }

  #if os(macOS)
    @Test(
      "Blocker 1: MacDisplayLink produces zero torn snapshots under concurrent stress")
    func macDisplayLinkSnapshotConcurrentStress() async {
      let bridge = await MainActor.run { MacDisplayLink() }
      let readerStarted = Atomic<Bool>(false)
      let done = Atomic<Bool>(false)
      let tornCount = Atomic<Int>(0)
      let readCount = Atomic<Int>(0)

      let writer = Task.detached {
        while !readerStarted.load(ordering: .acquiring) {
          await Task.yield()
        }
        for idx in 1...4_000 {
          let fired = Double(idx)
          let target = fired + (1.0 / 120.0)
          let hz = idx.isMultiple(of: 2) ? 120.0 : 60.0
          _ = bridge.simulateTickForTesting(
            targetScanoutSeconds: target, firedAtSeconds: fired, nominalRefreshHz: hz
          )
        }
        done.store(true, ordering: .releasing)
      }

      let reader = Task.detached {
        var lastTick: UInt64 = 0
        let inspectSnapshot = {
          if let snap = bridge.readSnapshot(), snap.tickCount > 0 {
            readCount.add(1, ordering: .relaxed)
            if snap.tickCount < lastTick {
              tornCount.add(1, ordering: .relaxed)
            }
            lastTick = snap.tickCount
            let expectedTarget = snap.firedAtSeconds + (1.0 / 120.0)
            let validHz = snap.nominalRefreshHz == 120.0 || snap.nominalRefreshHz == 60.0
            if abs(snap.targetScanoutSeconds - expectedTarget) > 1e-9 || !validHz {
              tornCount.add(1, ordering: .relaxed)
            }
          }
        }
        readerStarted.store(true, ordering: .releasing)
        repeat {
          inspectSnapshot()
        } while !done.load(ordering: .acquiring)
        inspectSnapshot()
      }

      await writer.value
      await reader.value
      bridge.invalidate()
      #expect(tornCount.load(ordering: .acquiring) == 0)
      #expect(readCount.load(ordering: .acquiring) > 0)
    }

    @Test("Blocker 2: Concurrent handle read/drain vs destroy/shutdown never UAFs or deadlocks")
    func macConcurrentHandleLeaseAndStopDeadlockSafety() async {
      let stopBridge = await MainActor.run { MacDisplayLink() }
      if stopBridge.isAvailable {
        let onTickCalls = Atomic<Int>(0)
        stopBridge.setOnTick {
          onTickCalls.add(1, ordering: .relaxed)
          _ = stopBridge.isRunning
          _ = stopBridge.readSnapshot()
        }
        #expect(stopBridge.start())
        try? await Task.sleep(for: .milliseconds(35))
        #expect(stopBridge.stop())
        stopBridge.invalidate()
      }

      for _ in 0..<8 {
        let bridge = await MainActor.run { MacDisplayLink() }
        let reader = Task.detached {
          for _ in 0..<400 { _ = bridge.readSnapshot() }
        }
        let destroyer = Task.detached {
          try? await Task.sleep(for: .milliseconds(1))
          bridge.invalidate()
        }
        await reader.value
        await destroyer.value
      }
    }

    @Test("macOS defensive NULL, non-NSWindow, & off-main-thread safety guards")
    func macDesktopBridgeDefensiveSafety() async {
      let nullHandle = NativeSurfaceHandle(bitPattern: 0)
      #expect(!MacOverlayPanel.configureOverlay(.floatingHUD, on: nullHandle))
      #expect(
        !MacOverlayPanel.setFrame(LayoutRect(x: 0, y: 0, width: 100, height: 100), on: nullHandle))
      #expect(MacOverlayPanel.getFrame(of: nullHandle) == nil)
      #expect(!MacOverlayPanel.setVisible(true, nonActivating: true, on: nullHandle))
      #expect(
        !MacOverlayPanel.setBehindWindowMaterial(.hudWindow, cornerRadius: 12.0, on: nullHandle))
      #expect(MacOverlayPanel.metalLayer(for: nullHandle) == nil)

      let nonWinOk = await MainActor.run { MacOverlayPanel.verifyNonWindowSafety() }
      #expect(nonWinOk)

      let bgOk = await Task.detached {
        let sentinel = NativeSurfaceHandle(bitPattern: 0x1000)
        return !MacOverlayPanel.configureOverlay(.floatingHUD, on: sentinel)
          && !MacOverlayPanel.setFrame(
            LayoutRect(x: 0, y: 0, width: 100, height: 100), on: sentinel
          )
          && MacOverlayPanel.getFrame(of: sentinel) == nil
          && !MacOverlayPanel.setVisible(true, nonActivating: true, on: sentinel)
          && !MacOverlayPanel.setBehindWindowMaterial(
            .hudWindow, cornerRadius: 8.0, on: sentinel
          )
          && MacOverlayPanel.metalLayer(for: sentinel) == nil
      }.value
      #expect(bgOk)
    }
  #endif
}
