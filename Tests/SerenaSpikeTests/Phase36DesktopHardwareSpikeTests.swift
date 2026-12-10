import Serena
import Synchronization
import Testing

@Suite("Phase 36 Desktop Overlay, Hotkey, Tray, & 120 Hz DisplayLink Hardware Spike")
struct Phase36DesktopHardwareSpikeTests {
  @Test(
    "Umbrella Serena exports OverlayPanel, MenuBarExtra, GlobalShortcutCenter, Tray, & DisplayLink"
  )
  func umbrellaExportsPhase36APIs() async {
    let spec = OverlaySpec.floatingHUD
    #expect(spec.behindWindowMaterial == .hudWindow)
    #expect(spec.windowLevel == .overlay)

    let pacer = DisplayLinkPacer(
      initialEnvironment: DisplayEnvironmentInfo(maxRefreshHz: 120.0),
      useNativeDisplayLink: false
    )
    pacer.setDemand(.interactive, now: 0.0)
    #expect(abs(pacer.effectiveRefreshHz - 120.0) < 1e-6)
    pacer.stopImmediately()
    #expect(!pacer.isRunning)

    let shortcuts = GlobalShortcutCenter(driver: MockGlobalShortcutDriver())
    #expect(shortcuts.register(id: "spike", shortcut: GlobalShortcut(key: .k, modifiers: [.meta])))
    shortcuts.shutdown()

    let tray = SystemTrayCenter(driver: MockSystemTrayDriver())
    #expect(tray.install(spec: SystemTrayItemSpec(id: "spike", title: "Spike")))
    tray.shutdown()

    let catalog = await { @AppActor in
      AppSceneCatalog.resolve(
        scene: TupleScene(
          OverlayPanel("HUD", id: "hud", width: 280, height: 72, initiallyVisible: false) {
            Text("HUD")
          },
          MenuBarExtra("HUD", id: "tray", panelID: "hud")
        )
        .daemonMode()
      )
    }()
    #expect(catalog.runsAsDaemon)
    #expect(catalog.windows.count == 1)
    #expect(catalog.menuBarExtras.count == 1)
    #expect(catalog.windows[0].transparent)
    #expect(!catalog.windows[0].initiallyVisible)
  }

  #if os(macOS) && SerenaMetal
    @Test(
      "macOS native NSPanel + transparent Metal + atomic setFrame + behind-window material proof"
    )
    func macNativePanelTransparentMetalHardwareProof() async throws {
      let result:
        (
          hasLayer: Bool,
          frameUpdated: Bool,
          materialOk: Bool,
          glassOk: Bool,
          presented: Bool
        ) = try await MainActor.run {
          guard
            let panel = MacPanelBridge.createNativePanel(
              frame: LayoutRect(x: 120, y: 120, width: 240, height: 120),
              spec: .commandPalette
            )
          else {
            return (false, false, false, false, false)
          }
          defer { MacPanelBridge.destroyNativePanel(panel) }

          let layer = MacPanelBridge.metalLayer(for: panel)
          let frameOk = MacPanelBridge.setFrame(
            LayoutRect(x: 160, y: 180, width: 320, height: 160), on: panel
          )
          let readBack = MacPanelBridge.getFrame(of: panel)
          let frameUpdated =
            frameOk && readBack != nil
            && abs((readBack?.width ?? 0) - 320) <= 1.0
            && abs((readBack?.height ?? 0) - 160) <= 1.0

          let hudMat = MacPanelBridge.setBehindWindowMaterial(
            .hudWindow, cornerRadius: 14, on: panel
          )
          let hudOrderOk = MacPanelBridge.verifyPanelLayoutState(
            on: panel, expectBackdropBelowMetal: true, expectBecomesKeyOnlyIfNeeded: false
          )
          let glassMat = MacPanelBridge.setBehindWindowMaterial(.glass, cornerRadius: 14, on: panel)
          let glassOrderOk = MacPanelBridge.verifyPanelLayoutState(
            on: panel, expectBackdropBelowMetal: true, expectBecomesKeyOnlyIfNeeded: false
          )
          let clearMat = MacPanelBridge.setBehindWindowMaterial(.none, cornerRadius: 0, on: panel)

          var presented = false
          if let layer {
            var backend = SerenaGPUBackend(width: 320, height: 160, clearColor: .zero)
            if backend.isUsingHardwareGPU {
              var surface = try backend.createSurfaceTarget(
                descriptor: .metalLayer(layer),
                width: 320,
                height: 160,
                presentMode: .fifo,
                transparent: true
              )
              let globals = GlobalsUniform(viewport: SIMD2(320, 160))
              let inst = [
                GPUInstance(rect: SIMD4(10, 10, 100, 40), fill: SIMD4(0.2, 0.5, 1.0, 0.8))
              ]
              let status = try surface.renderAndPresent(
                using: &backend, globals: globals, instances: inst.span
              )
              presented = (status == .presented || status == .suboptimalPresented)
            }
          }
          return (
            layer != nil, frameUpdated, hudMat && hudOrderOk && clearMat, glassMat && glassOrderOk,
            presented
          )
        }
      #expect(result.hasLayer)
      #expect(result.frameUpdated)
      #expect(result.materialOk)
      #expect(result.glassOk)
      #expect(result.presented)
    }

    @Test("Blocker 3 & 6: Native panel weak input monitor safety & windowless RunLoop wake")
    func macPanelDestroyBeforeMonitorAndWindowlessRunLoopWake() async {
      let ok = await MainActor.run {
        guard
          let panel = MacPanelBridge.createNativePanel(
            frame: LayoutRect(x: 80, y: 80, width: 200, height: 100),
            spec: .floatingHUD
          )
        else {
          return false
        }
        let monitor = MacPanelBridge.setInputRegions(
          [LayoutRect(x: 10, y: 10, width: 80, height: 40)],
          passThroughDefault: true,
          existingMonitorBits: 0,
          on: panel
        )
        MacPanelBridge.destroyNativePanel(panel)
        MacPanelBridge.destroyInputRegions(monitorBits: monitor)

        let tray = MacSystemTrayDriver()
        let trayOk = tray.install(
          spec: SystemTrayItemSpec(id: "spike-windowless", title: "S"), wake: nil
        )
        tray.shutdown()

        // Drain the main RunLoop to quiescence before testing pre-wake and in-flight wake.
        for _ in 0..<24 {
          if !MacPanelBridge.waitAppEvents(timeoutMilliseconds: 15) { break }
        }
        let clock = ContinuousClock()

        // 1. Pre-wake: calling wakeAppRunLoop() BEFORE waitAppEvents(1000) returns < 50 ms.
        MacPanelBridge.wakeAppRunLoop()
        let preStart = clock.now
        let preWoke = MacPanelBridge.waitAppEvents(timeoutMilliseconds: 1000)
        let preElapsed = preStart.duration(to: clock.now)

        // Drain back to quiescence before testing in-flight background wakeup.
        for _ in 0..<24 {
          if !MacPanelBridge.waitAppEvents(timeoutMilliseconds: 15) { break }
        }

        // 2. In-flight wake: background task wakes quiet waitAppEvents(1000) in < 150 ms.
        let waker = Task.detached {
          try? await Task.sleep(for: .milliseconds(25))
          MacPanelBridge.wakeAppRunLoop()
        }
        let liveStart = clock.now
        let liveWoke = MacPanelBridge.waitAppEvents(timeoutMilliseconds: 1000)
        let liveElapsed = liveStart.duration(to: clock.now)
        waker.cancel()

        return trayOk && preWoke && preElapsed < .milliseconds(50) && liveWoke
          && liveElapsed < .milliseconds(150)
      }
      #expect(ok)
    }
  #endif
}
