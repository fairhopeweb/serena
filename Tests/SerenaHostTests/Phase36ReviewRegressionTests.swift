import SerenaCore
import SerenaLayout
import Synchronization
import Testing

@testable import SerenaHost

@Suite("Phase 36 Independent Review Blocker Regressions (Host, C Bridges, Wayland, Win32)")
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

  @Test("Blocker 5: Wayland WLInterfaceC/WLMessageC ABI layout & wl_region encoding invariants")
  func waylandABIAndRegionEncodingInvariants() {
    #expect(MemoryLayout<WLArgument>.size == 8)
    let ptrSize = MemoryLayout<UInt>.size
    #expect(MemoryLayout<WLMessageC>.size == 3 * ptrSize)
    if ptrSize == 8 {
      let nameOff = unsafe MemoryLayout<WLInterfaceC>.offset(of: \.name)
      let versionOff = MemoryLayout<WLInterfaceC>.offset(of: \.version)
      let methodCountOff = MemoryLayout<WLInterfaceC>.offset(of: \.methodCount)
      let methodsOff = unsafe MemoryLayout<WLInterfaceC>.offset(of: \.methods)
      let eventCountOff = MemoryLayout<WLInterfaceC>.offset(of: \.eventCount)
      let eventsOff = unsafe MemoryLayout<WLInterfaceC>.offset(of: \.events)
      #expect(MemoryLayout<WLInterfaceC>.size == 40)
      #expect(nameOff == 0)
      #expect(versionOff == 8)
      #expect(methodCountOff == 12)
      #expect(methodsOff == 16)
      #expect(eventCountOff == 24)
      #expect(eventsOff == 32)
    }

    let table = WaylandProtocolTable.shared
    #expect(unsafe table.wlRegistry.pointee.methodCount == 1)
    #expect(unsafe table.wlCompositor.pointee.methodCount == 2)
    #expect(unsafe table.wlrLayerShell.pointee.methodCount == 2)
    #expect(unsafe table.wlrLayerSurface.pointee.methodCount == 9)

    #expect(
      WaylandRegionEncoder.encodeInputRegion(regions: InputRegionRects(), passThroughPointer: false)
        == nil
    )
    #expect(
      WaylandRegionEncoder.encodeInputRegion(regions: InputRegionRects(), passThroughPointer: true)
        == []
    )
    let encoded = WaylandRegionEncoder.encodeInputRegion(
      regions: [LayoutRect(x: 10.4, y: 20.6, width: 100.2, height: 44.1)],
      passThroughPointer: true
    )
    #expect(encoded == [WaylandRegionRect(x: 10, y: 20, width: 101, height: 45)])

    let fallback = X11OverrideRedirectFallbackSpec(from: .floatingHUD)
    #expect(fallback.overrideRedirect && !fallback.acceptsInput)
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

    try? await Task.sleep(for: .milliseconds(90))
    #expect(!pacer.isRunning)
    #expect(pacer.state.phase == .idle)

    let afterStopTicks = ticks.load(ordering: .acquiring)
    try? await Task.sleep(for: .milliseconds(45))
    let laterTicks = ticks.load(ordering: .acquiring)
    #expect(laterTicks == afterStopTicks)
  }

  @Test(
    "Blocker 9: Win32OverlayStyleFlags.merged clears stale WS_EX_TRANSPARENT & WS_EX_NOACTIVATE")
  func win32OverlayStyleMergedClearsStaleBits() {
    let appWindowBit: UInt32 = 0x0004_0000
    let hudFlags = Win32OverlayStyleFlags(spec: .floatingHUD, transparentSwapchain: true)
    let afterHUD = hudFlags.merged(into: appWindowBit)
    #expect((afterHUD & appWindowBit) != 0)
    #expect((afterHUD & Win32OverlayStyleFlags.wsExTransparent) != 0)
    #expect((afterHUD & Win32OverlayStyleFlags.wsExNoActivate) != 0)

    let paletteFlags = Win32OverlayStyleFlags(spec: .commandPalette, transparentSwapchain: true)
    let afterPalette = paletteFlags.merged(into: afterHUD)
    #expect((afterPalette & appWindowBit) != 0)
    #expect((afterPalette & Win32OverlayStyleFlags.wsExTransparent) == 0)
    #expect((afterPalette & Win32OverlayStyleFlags.wsExNoActivate) != 0)

    var activatingSpec = OverlaySpec.commandPalette
    activatingSpec.nonActivating = false
    let activatingFlags = Win32OverlayStyleFlags(spec: activatingSpec, transparentSwapchain: false)
    let afterActivating = activatingFlags.merged(into: afterPalette)
    #expect((afterActivating & appWindowBit) != 0)
    #expect((afterActivating & Win32OverlayStyleFlags.wsExNoActivate) == 0)
    #expect((afterActivating & Win32OverlayStyleFlags.wsExLayered) == 0)

    let hk = Win32HotKeySpec(key: .space, modifiers: [.meta, .shift])
    #expect(hk?.virtualKey == 0x20)
    #expect(((hk?.modifiers ?? 0) & Win32HotKeySpec.modWin) != 0)
  }

  #if os(macOS)
    @Test(
      "Blocker 1: MacDisplayLink produces zero torn snapshots under concurrent stress")
    func macDisplayLinkSnapshotConcurrentStress() async {
      let bridge = MacDisplayLink()
      guard bridge.isAvailable else { return }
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
        readerStarted.store(true, ordering: .releasing)
        repeat {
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
        } while !done.load(ordering: .acquiring)
      }

      await writer.value
      await reader.value
      bridge.invalidate()
      #expect(tornCount.load(ordering: .acquiring) == 0)
      #expect(readCount.load(ordering: .acquiring) > 0)
    }

    @Test("Blocker 2: Concurrent handle read/drain vs destroy/shutdown never UAFs or deadlocks")
    func macConcurrentHandleLeaseAndStopDeadlockSafety() async {
      let stopBridge = MacDisplayLink()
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
        let bridge = MacDisplayLink()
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

      let shortcutDriver = MacGlobalShortcutDriver()
      await MainActor.run { shortcutDriver.activateModifierMonitoring() }
      let drainShortcuts = Task.detached {
        for _ in 0..<300 { _ = shortcutDriver.drainNativeEvents() }
      }
      await MainActor.run { shortcutDriver.shutdown() }
      await drainShortcuts.value

      let trayDriver = MacSystemTrayDriver()
      let trayInstalled = await MainActor.run {
        trayDriver.install(
          spec: SystemTrayItemSpec(id: "race-tray", title: "S"), wake: nil
        )
      }
      #expect(trayInstalled)
      let drainTray = Task.detached {
        for _ in 0..<300 { _ = trayDriver.drainEvents() }
      }
      await MainActor.run {
        trayDriver.remove(id: "race-tray")
        trayDriver.shutdown()
      }
      await drainTray.value
    }

    @Test("Blocker 4: macOS Left+Right device modifier flags track overlapping release accurately")
    func macLeftRightModifierDeviceMasks() {
      let genericOpt: UInt64 = 1 << 19
      let leftOpt: UInt64 = 0x0000_0020
      let rightOpt: UInt64 = 0x0000_0040
      let both = genericOpt | leftOpt | rightOpt
      #expect(
        MacGlobalShortcutDriver.evaluateModifierSideDown(side: .leftAlt, rawModifierFlags: both))
      #expect(
        MacGlobalShortcutDriver.evaluateModifierSideDown(side: .rightAlt, rawModifierFlags: both))

      let rightOnly = genericOpt | rightOpt
      #expect(
        !MacGlobalShortcutDriver.evaluateModifierSideDown(
          side: .leftAlt, rawModifierFlags: rightOnly
        )
      )
      #expect(
        MacGlobalShortcutDriver.evaluateModifierSideDown(
          side: .rightAlt, rawModifierFlags: rightOnly
        )
      )
      #expect(
        !MacGlobalShortcutDriver.evaluateModifierSideDown(side: .rightAlt, rawModifierFlags: 0)
      )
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
      #expect(MacCarbonKeyMap.carbonKeyCode(for: .space) == 0x31)
      #expect(MacCarbonKeyMap.carbonModifiers(for: [.meta, .alt]) == (0x0100 | 0x0800))
    }
  #endif
}
