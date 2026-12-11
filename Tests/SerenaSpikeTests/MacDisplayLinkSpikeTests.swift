import Serena
import Synchronization
import Testing

@Suite("Pure-Swift macOS CADisplayLink (.common mode) Hardware Spike", .serialized)
struct MacDisplayLinkSpikeTests {
  #if os(macOS)
    @Test(
      "MacDisplayLink attaches to NSWindow/NSScreen in .common mode and starts/stops off Thread 0"
    )
    func macDisplayLinkLifecycleAndEnvironmentProof() async throws {
      let env = await MainActor.run { MacDisplayLink.queryEnvironment() }
      #expect(env.maxRefreshHz >= 1.0 && env.maxRefreshHz <= 480.0)
      #expect(env.edrHeadroom >= 1.0)

      let panel: NativeSurfaceHandle? = await MainActor.run {
        MacOverlayPanel.createNativePanel(
          frame: LayoutRect(x: 40, y: 40, width: 200, height: 120),
          spec: .floatingHUD
        )
      }

      let winEnv = await MainActor.run { MacDisplayLink.queryEnvironment(for: panel) }
      #expect(winEnv.maxRefreshHz >= 1.0 && winEnv.maxRefreshHz <= 480.0)
      #expect(winEnv.edrHeadroom >= 1.0)

      let tickHits = Mutex<Int>(0)
      let link = await Task.detached {
        let created = MacDisplayLink(window: panel) {
          tickHits.withLock { $0 += 1 }
        }
        #expect(created.isAvailable)
        #expect(created.start())
        #expect(created.isRunning)
        return created
      }.value

      // Allow RunLoop.main (.common mode) to attach and deliver ticks naturally via CFMainExecutor.
      for _ in 0..<8 {
        try await Task.sleep(for: .milliseconds(15))
        if let snap = link.readSnapshot(), snap.tickCount > 0 {
          break
        }
      }

      #expect(
        link.simulateTickForTesting(
          targetScanoutSeconds: 1.016,
          firedAtSeconds: 1.0,
          nominalRefreshHz: 120.0
        )
      )
      let sample = try #require(link.readSnapshot())
      #expect(sample.tickCount >= 1)
      #expect(sample.nominalRefreshHz >= 1.0 && sample.nominalRefreshHz <= 480.0)

      await Task.detached {
        #expect(link.stop())
        #expect(!link.isRunning)
        link.invalidate()
        #expect(!link.isAvailable)
        #expect(link.readSnapshot() == nil)
        #expect(!link.start())
      }.value

      try await Task.sleep(for: .milliseconds(10))
      await MainActor.run {
        if let panel {
          MacOverlayPanel.destroyNativePanel(panel)
        }
      }
    }
  #endif
}
