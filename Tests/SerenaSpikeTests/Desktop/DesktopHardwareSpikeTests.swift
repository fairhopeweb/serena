import SerenaHost
import SerenaHostSPI
import SerenaUI
import Testing

#if os(macOS) && SerenaMetal
  #if canImport(FoundationEssentials)
    import FoundationEssentials
  #else
    import Foundation
  #endif
  import SerenaCore
  import SerenaGPU
  import SerenaLayout
  import SerenaMacShell
  import SerenaMacWindow
  import SerenaRender
  import Synchronization
#endif

@Suite("Desktop Overlay, Hotkey, Tray, & 120 Hz DisplayLink Hardware Spike")
struct DesktopHardwareSpikeTests {
  @Test("Desktop panels, menu bar extras, shortcuts, trays, and display pacing work together")
  func desktopServicesAndDaemonScenes() async {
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
            let panel = MacOverlayPanel.createNativePanel(
              frame: LayoutRect(x: 120, y: 120, width: 240, height: 120),
              spec: .commandPalette
            )
          else {
            return (false, false, false, false, false)
          }
          defer { MacOverlayPanel.destroyNativePanel(panel) }

          let layer = MacOverlayPanel.metalLayer(for: panel)
          let frameOk = MacOverlayPanel.setFrame(
            LayoutRect(x: 160, y: 180, width: 320, height: 160), on: panel
          )
          let readBack = MacOverlayPanel.getFrame(of: panel)
          let frameUpdated =
            frameOk && readBack != nil
            && abs((readBack?.width ?? 0) - 320) <= 1.0
            && abs((readBack?.height ?? 0) - 160) <= 1.0

          let hudMat = MacOverlayPanel.setBehindWindowMaterial(
            .hudWindow, cornerRadius: 14, on: panel
          )
          let hudOrderOk = MacOverlayPanel.verifyPanelLayoutState(
            on: panel, expectBackdropBelowMetal: true, expectBecomesKeyOnlyIfNeeded: false
          )
          let glassMat = MacOverlayPanel.setBehindWindowMaterial(
            .glass(), cornerRadius: 14, on: panel
          )
          let glassOrderOk = MacOverlayPanel.verifyPanelLayoutState(
            on: panel, expectBackdropBelowMetal: true, expectBecomesKeyOnlyIfNeeded: false
          )
          let clearMat = MacOverlayPanel.setBehindWindowMaterial(.none, cornerRadius: 0, on: panel)

          var presented = false
          if let layer {
            let backend = SerenaGPUBackend(width: 320, height: 160, clearColor: .zero)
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
                using: backend, globals: globals, instances: inst.span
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

    @Test("Native panel weak input monitor safety and windowless RunLoop wake")
    func macPanelDestroyBeforeMonitorAndWindowlessRunLoopWake() async {
      let result = await MainActor.run {
        guard
          let panel = MacOverlayPanel.createNativePanel(
            frame: LayoutRect(x: 80, y: 80, width: 200, height: 100),
            spec: .floatingHUD
          )
        else {
          return (
            created: false, trayOk: false, preWoke: false, preElapsed: Duration.seconds(9),
            liveWoke: false, liveElapsed: Duration.seconds(9)
          )
        }
        let monitor = MacOverlayPanel.setInputRegions(
          InputRegionRects([LayoutRect(x: 10, y: 10, width: 80, height: 40)]),
          passThroughDefault: true,
          existing: nil,
          on: panel
        )
        MacOverlayPanel.destroyNativePanel(panel)
        monitor?.invalidate()

        let tray = MacSystemTrayDriver()
        let trayOk = tray.install(
          spec: SystemTrayItemSpec(id: "spike-windowless", title: "S"), wake: nil
        )
        tray.shutdown()

        // Drain the main RunLoop briefly before testing pre-wake and in-flight wake.
        for _ in 0..<4 {
          _ = MacOverlayPanel.waitAppEvents(timeoutMilliseconds: 5)
        }
        let clock = ContinuousClock()

        // 1. Pre-wake: calling wakeAppRunLoop() BEFORE waitAppEvents(1000) returns < 50 ms.
        MacOverlayPanel.wakeAppRunLoop()
        let preStart = clock.now
        let preWoke = MacOverlayPanel.waitAppEvents(timeoutMilliseconds: 1000)
        let preElapsed = preStart.duration(to: clock.now)

        // Drain briefly before testing in-flight background wakeup.
        for _ in 0..<4 {
          _ = MacOverlayPanel.waitAppEvents(timeoutMilliseconds: 5)
        }

        // Drive the wake from a native thread so saturation of the cooperative task pool
        // cannot postpone the timer while the main thread is measuring AppKit delivery.
        let fired = Mutex(false)
        let waker = Thread {
          Thread.sleep(forTimeInterval: 0.025)
          guard !Thread.current.isCancelled else { return }
          fired.withLock { $0 = true }
          MacOverlayPanel.wakeAppRunLoop()
        }
        waker.start()
        let liveStart = clock.now
        var liveWoke = false
        repeat {
          let received = MacOverlayPanel.waitAppEvents(timeoutMilliseconds: 1000)
          liveWoke = received && fired.withLock { $0 }
        } while !liveWoke && liveStart.duration(to: clock.now) < .seconds(1)
        let liveElapsed = liveStart.duration(to: clock.now)
        waker.cancel()

        return (
          created: true, trayOk: trayOk, preWoke: preWoke, preElapsed: preElapsed,
          liveWoke: liveWoke, liveElapsed: liveElapsed
        )
      }
      #expect(result.created)
      #expect(result.trayOk)
      #expect(result.preWoke)
      #expect(result.preElapsed < .milliseconds(150))
      #expect(result.liveWoke)
      #expect(result.liveElapsed < .milliseconds(450))
    }
  #endif
}
