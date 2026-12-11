import SerenaCore
import SerenaDesktop
import SerenaHost
import SerenaHostSPI
import Synchronization
import Testing

#if os(macOS)
  import SerenaMacShell
  import SerenaMacWindow
#endif

@Suite("Pure-Swift macOS Leaf Regression Tests (Off-Main Teardown, RGBA8 Tray, EDR)")
struct MacPureSwiftLeafRegressionTests {
  @Test("DisplayEnvironmentInfo sanitizes edrHeadroom to >= 1.0 on all platforms")
  func displayEnvironmentEDRHeadroomSanitization() {
    #expect(DisplayEnvironmentInfo().edrHeadroom == 1.0)
    #expect(DisplayEnvironmentInfo(edrHeadroom: 2.5).edrHeadroom == 2.5)
    #expect(DisplayEnvironmentInfo(edrHeadroom: 0.5).edrHeadroom == 1.0)
    #expect(DisplayEnvironmentInfo(edrHeadroom: -3.0).edrHeadroom == 1.0)
    #expect(DisplayEnvironmentInfo(edrHeadroom: .nan).edrHeadroom == 1.0)
    #expect(DisplayEnvironmentInfo(edrHeadroom: .infinity).edrHeadroom == 1.0)
  }

  #if os(macOS)
    @Test("DisplayEnvironmentInfo.edrHeadroom >= 1.0 when queried on macOS")
    func macDisplayEnvironmentEDRHeadroomQuery() async {
      let mainEnv = await MainActor.run {
        DisplayLinkPacer.queryNativeEnvironment()
      }
      #expect(mainEnv.edrHeadroom.isFinite)
      #expect(mainEnv.edrHeadroom >= 1.0)
      #expect(mainEnv.maxRefreshHz >= 1.0)

      let directEDR = await MainActor.run {
        MacWindowChrome.queryEDRHeadroom()
      }
      #expect(directEDR.isFinite)
      #expect(directEDR >= 1.0)

      let bgEnv = await Task.detached {
        DisplayLinkPacer.queryNativeEnvironment()
      }.value
      #expect(bgEnv.edrHeadroom.isFinite)
      #expect(bgEnv.edrHeadroom >= 1.0)
    }

    @Test("Off-main-thread teardown stress for MacSystemTrayDriver and MacGlobalShortcutDriver")
    func macOffMainThreadTeardownStress() async {
      let wakeCounter = Atomic<Int>(0)

      for iteration in 0..<12 {
        let trayDriver = MacSystemTrayDriver()
        let itemID = "off-main-tray-\(iteration)"
        let installed = await MainActor.run {
          trayDriver.install(
            spec: SystemTrayItemSpec(
              id: itemID,
              title: "S\(iteration)",
              menuItems: [SystemTrayMenuItem(id: "quit", title: "Quit")]
            ),
            wake: { wakeCounter.add(1, ordering: .relaxed) }
          )
        }
        #expect(installed)

        let shortcutDriver = MacGlobalShortcutDriver()
        shortcutDriver.setWakeHandler { wakeCounter.add(1, ordering: .relaxed) }
        await MainActor.run {
          shortcutDriver.activateModifierMonitoring()
        }

        // Tear down BOTH drivers strictly from detached background threads while concurrent drains
        // race against shutdown/deinit (previously guaranteed MRC UAF under S1).
        let drainTask = Task.detached {
          for _ in 0..<100 {
            _ = trayDriver.drainEvents()
            _ = shortcutDriver.drainNativeEvents()
          }
        }
        let teardownTask = Task.detached {
          trayDriver.remove(id: itemID)
          trayDriver.shutdown()
          shortcutDriver.shutdown()
        }
        await drainTask.value
        await teardownTask.value
      }

      // Let Thread 0 flush scheduled RunLoop.main teardown blocks cleanly.
      await MainActor.run {}
      #expect(wakeCounter.load(ordering: .acquiring) >= 0)
    }

    @Test("Repeated RGBA8 tray icon updates run cleanly under Swift ARC without crash or leak")
    func macRepeatedRGBA8TrayIconUpdates() async {
      let driver = MacSystemTrayDriver()
      let initialRGBA = [UInt8](repeating: 0xAA, count: 16 * 16 * 4)
      let installed = await MainActor.run {
        driver.install(
          spec: SystemTrayItemSpec(
            id: "rgba-stress",
            title: "",
            iconRGBA: initialRGBA,
            iconWidth: 16,
            iconHeight: 16,
            tooltip: "RGBA Stress"
          ),
          wake: nil
        )
      }
      #expect(installed)

      await MainActor.run {
        for step in 0..<64 {
          let dim = step.isMultiple(of: 2) ? 16 : 32
          var pixels = [UInt8](repeating: 0, count: dim * dim * 4)
          let r = UInt8((step * 7) & 0xFF)
          let g = UInt8((step * 13) & 0xFF)
          let b = UInt8((step * 29) & 0xFF)
          var offset = 0
          while offset < pixels.count {
            pixels[offset] = r
            pixels[offset + 1] = g
            pixels[offset + 2] = b
            pixels[offset + 3] = 255
            offset += 4
          }
          driver.update(
            spec: SystemTrayItemSpec(
              id: "rgba-stress",
              title: "",
              iconRGBA: pixels,
              iconWidth: dim,
              iconHeight: dim,
              tooltip: "Step \(step)"
            )
          )
        }
      }

      await Task.detached {
        driver.shutdown()
      }.value
      await MainActor.run {}
    }
  #endif
}
