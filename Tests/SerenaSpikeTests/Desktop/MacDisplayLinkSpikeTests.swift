#if os(macOS)
  import Foundation
  import SerenaCore
  import SerenaHostSPI
  import SerenaLayout
  import SerenaMacWindow
  import Synchronization
  import Testing

  @Suite("macOS per-window display-link hardware spike", .serialized)
  struct MacDisplayLinkSpikeTests {
    @Test(
      "Window scanout continues in event tracking mode, including frame changes",
      .enabled("No live NSScreen display clock") { await hasLiveScreen() })
    @MainActor
    func windowTrackingTicks() async throws {
      let panel = try #require(
        MacOverlayPanel.createNativePanel(
          frame: LayoutRect(x: 40, y: 40, width: 200, height: 120), spec: .floatingHUD
        ))
      defer { MacOverlayPanel.destroyNativePanel(panel) }
      #expect(
        MacOverlayPanel.setVisible(true, nonActivating: true, canBecomeKey: false, on: panel))
      let hits = Atomic<Int>(0)
      let link = MacDisplayLink(window: panel) { hits.add(1, ordering: .relaxed) }
      defer { link.invalidate() }
      #expect(link.isAvailable)
      let env = MacDisplayLink.queryEnvironment(for: panel)
      #expect((1...480).contains(env.maxRefreshHz))
      #expect(env.edrHeadroom >= 1)
      await Task.detached {
        #expect(link.start())
        #expect(link.stop())
        #expect(link.start())
      }.value
      let tracking = RunLoop.Mode(rawValue: "NSEventTrackingRunLoopMode")
      let baseline = try #require(link.readSnapshot()).tickCount
      let tracked = try Self.pump(link, mode: tracking, after: baseline, resizing: nil)
      let resized = try Self.pump(link, mode: tracking, after: tracked, resizing: panel)
      #expect(hits.load(ordering: .relaxed) >= 6)
      #expect(resized >= baseline + 6)
      print("NSWindow display link: tracking=\(tracked - baseline), resizing=\(resized - tracked)")
      await Task.detached {
        #expect(link.stop())
        link.invalidate()
        #expect(!link.isAvailable)
        #expect(link.readSnapshot() == nil)
        #expect(!link.start())
      }.value
    }

    /// An independent screen clock distinguishes headless runners from broken window attachment.
    @MainActor
    private static func hasLiveScreen() -> Bool {
      let control = MacDisplayLink()
      defer { control.invalidate() }
      guard control.start() else { return false }
      let deadline = ContinuousClock.now + .seconds(1)
      while ContinuousClock.now < deadline {
        _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        if let sample = control.readSnapshot(), sample.tickCount > 0 { return true }
      }
      return false
    }

    @MainActor
    private static func pump(
      _ link: MacDisplayLink, mode: RunLoop.Mode, after baseline: UInt64,
      resizing panel: NativeSurfaceHandle?
    ) throws -> UInt64 {
      let deadline = ContinuousClock.now + .seconds(2)
      var step = 0
      while ContinuousClock.now < deadline {
        if let panel {
          let width = Float(200 + (step % 20))
          #expect(
            MacOverlayPanel.setFrame(
              LayoutRect(x: 40, y: 40, width: width, height: 120), on: panel))
          step += 1
        }
        _ = RunLoop.main.run(mode: mode, before: Date(timeIntervalSinceNow: 0.01))
        let sample = try #require(link.readSnapshot())
        if sample.tickCount >= baseline + 3 {
          #expect(sample.targetScanoutSeconds > 0)
          #expect(sample.firedAtSeconds > 0)
          #expect((1...480).contains(sample.nominalRefreshHz))
          return sample.tickCount
        }
      }
      Issue.record("NSWindow display link stalled in \(mode.rawValue)")
      return baseline
    }
  }
#endif
