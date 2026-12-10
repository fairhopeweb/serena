import SerenaCore
import SerenaPerf
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension SerenaPerfTests {
  @Test("RollingFrameHistogram computes accurate percentiles and sanitizes inputs")
  func rollingFrameHistogramPercentilesAndSanitization() {
    var hist = RollingFrameHistogram()
    #expect(hist.count == 0)
    #expect(hist.p50Ms == 0.0)
    #expect(hist.p95Ms == 0.0)
    #expect(hist.p99Ms == 0.0)

    for i in 1...100 {
      hist.record(Double(i) * 0.25)
    }
    #expect(hist.count == 100)
    #expect(hist.minMs == 0.25)
    #expect(hist.maxMs == 25.0)
    #expect(abs(hist.p50Ms - 12.5) <= 1.2)
    #expect(abs(hist.p95Ms - 23.75) <= 1.2)
    #expect(abs(hist.p99Ms - 24.75) <= 1.2)
    #expect(hist.p99Ms >= hist.p95Ms && hist.p95Ms >= hist.p50Ms)

    hist.record(.nan)
    hist.record(-.infinity)
    hist.record(420.0)
    #expect(hist.maxMs == 420.0)
    #expect(hist.p99Ms.isFinite)

    hist.reset()
    #expect(hist.count == 0)
    #expect(hist.maxMs == 0.0)
  }

  @Test("ProductionDiagnosticsRecorder captures slow frames, large allocs, and memory spikes")
  func recorderIncidentsAndMemoryBreakdown() {
    let registry = MemoryRegistry()
    registry.set(.gpuBuffers, bytes: 4 * 1_048_576)
    registry.set(.retainedTrees, bytes: 2 * 1_048_576)

    let config = ProductionDiagnosticsConfig(
      slowFrameThresholdMs: 16.0,
      largeAllocThresholdBytes: 10 * 1_048_576,
      idleThresholdMs: 4.0,
      idleConsecutiveFrames: 3,
      maxIncidents: 32
    )
    let recorder = ProductionDiagnosticsRecorder(config: config, memoryRegistry: registry)

    recorder.recordFrame(
      frameMs: 8.0,
      cpuMs: 3.5,
      gpuMs: 4.5,
      timestampSeconds: 1.0,
      physFootprintBytes: 20 * 1_048_576
    )
    #expect(recorder.incidents().isEmpty)

    recorder.recordFrame(
      frameMs: 28.5,
      cpuMs: 12.0,
      gpuMs: 16.5,
      timestampSeconds: 2.0,
      physFootprintBytes: 20 * 1_048_576
    )
    recorder.recordFrame(
      frameMs: 7.0,
      cpuMs: 3.0,
      gpuMs: 4.0,
      timestampSeconds: 3.0,
      physFootprintBytes: 21 * 1_048_576,
      allocationBytes: 18 * 1_048_576
    )
    recorder.recordFrame(
      frameMs: 6.5,
      cpuMs: 2.5,
      gpuMs: 4.0,
      timestampSeconds: 4.0,
      physFootprintBytes: 50 * 1_048_576
    )

    let captured = recorder.incidents()
    #expect(captured.count == 3)
    #expect(captured[0].kind == .slowFrame)
    #expect(captured[1].kind == .largeAllocation)
    #expect(captured[2].kind == .memorySpike)
    #expect(captured[2].physFootprintBytes == 50 * 1_048_576)
    #expect(captured[2].unaccountedBytes == (50 - 6) * 1_048_576)
  }

  @Test("ProductionDiagnosticsRecorder enforces ring cap, fires onIdle hooks, and exports JSON")
  func recorderRingCapIdleHooksAndJSONExport() throws {
    let config = ProductionDiagnosticsConfig(
      slowFrameThresholdMs: 16.0,
      largeAllocThresholdBytes: 10 * 1_048_576,
      idleThresholdMs: 4.0,
      idleConsecutiveFrames: 3,
      maxIncidents: 32
    )
    let recorder = ProductionDiagnosticsRecorder(config: config)
    let idleFireCount = Mutex<Int>(0)
    recorder.registerIdleHook { idleFireCount.withLock { $0 += 1 } }

    for step in 0..<5 {
      recorder.recordFrame(
        frameMs: 2.0,
        timestampSeconds: Double(step),
        physFootprintBytes: 32 * 1_048_576
      )
    }
    #expect(idleFireCount.withLock { $0 } == 1)

    recorder.recordFrame(frameMs: 9.0, timestampSeconds: 6.0, physFootprintBytes: 32 * 1_048_576)
    for step in 0..<3 {
      recorder.recordFrame(
        frameMs: 1.5,
        timestampSeconds: 7.0 + Double(step),
        physFootprintBytes: 32 * 1_048_576
      )
    }
    #expect(idleFireCount.withLock { $0 } == 2)

    for i in 0..<40 {
      recorder.recordFrame(
        frameMs: 25.0 + Double(i),
        timestampSeconds: 20.0 + Double(i),
        physFootprintBytes: 32 * 1_048_576
      )
    }
    let capped = recorder.incidents()
    #expect(capped.count == 32)
    #expect(recorder.totalIncidentCount() == 40)
    #expect(capped.last?.frameMs == 64.0)

    let jsonText = recorder.exportJSONReport()
    #expect(!jsonText.contains("\n"))
    let decoded = try JSONDecoder().decode(DecodedReport.self, from: Data(jsonText.utf8))
    #expect(decoded.frameCount == 49)
    #expect(decoded.totalIncidents == 40)
    #expect(decoded.incidents.count == 32)
    #expect(decoded.p95FrameMs >= decoded.p50FrameMs)
  }

  @Test(
    "ProductionDiagnosticsRecorder steady-state frame recording incurs zero heap allocations",
    .enabled(if: AllocationGate.hasCumulativeAllocationCounter)
  )
  func steadyStateFrameRecordingZeroAllocations() {
    let recorder = ProductionDiagnosticsRecorder(
      config: ProductionDiagnosticsConfig(
        slowFrameThresholdMs: 16.67,
        largeAllocThresholdBytes: 16 * 1_048_576,
        idleThresholdMs: 4.0,
        idleConsecutiveFrames: 3
      )
    )
    let footprint: UInt64 = 32 * 1_048_576
    let delta = AllocationGate.measure(warmup: 8, iterations: 120) {
      recorder.recordFrame(
        frameMs: 6.2,
        cpuMs: 2.1,
        gpuMs: 4.1,
        timestampSeconds: 1.0,
        physFootprintBytes: footprint
      )
    }
    #expect(delta.cumulativeAllocations == 0)
    #expect(delta.cumulativeAllocatedBytes == 0)
    #expect(delta.isZeroAllocation)
  }

  @Test("PerfHUDOverlay renders telemetry card when enabled and emits zero nodes when disabled")
  @AppActor
  func perfHUDOverlayRenderAndZeroNodeCompileOut() async throws {
    let registry = MemoryRegistry()
    registry.set(.gpuBuffers, bytes: 8 * 1_048_576)
    registry.set(.glyphAtlas, bytes: 4 * 1_048_576)
    registry.set(.retainedTrees, bytes: 3 * 1_048_576)

    let recorder = ProductionDiagnosticsRecorder(memoryRegistry: registry)
    for i in 0..<24 {
      recorder.recordFrame(
        frameMs: 7.5 + Double(i % 5),
        cpuMs: 3.1,
        gpuMs: 4.2,
        timestampSeconds: Double(i) * 0.016,
        physFootprintBytes: 48 * 1_048_576
      )
    }
    let snapshot = recorder.hudSnapshot(
      targetHz: 120.0,
      layoutCacheHitRate: 0.94,
      glyphCacheHitRate: 0.99,
      imageCacheHitRate: 0.88
    )

    let enabledHost = await SerenaAppHost.start(
      root: PerfHUDOverlay(snapshot: snapshot, enabled: true),
      width: 360,
      height: 260,
      theme: .dark
    )
    _ = try await enabledHost.commitAndRender(at: 0.0)
    let enabledDesc = enabledHost.lowerDescriptor()
    #expect(findDescriptor(enabledDesc, key: "perf-hud.root") != nil)
    #expect(findDescriptor(enabledDesc, key: "perf-hud.fps-badge") != nil)
    let sparkline = try #require(findDescriptor(enabledDesc, key: "perf-hud.sparkline"))
    #expect(!sparkline.visual.canvasPrimitives.isEmpty)
    #expect(findDescriptor(enabledDesc, key: "perf-hud.unaccounted") != nil)

    // Compile-out check: enabled == false emits EmptyView() with zero child nodes!
    let disabledHost = await SerenaAppHost.start(
      root: PerfHUDOverlay(snapshot: snapshot, enabled: false),
      width: 360,
      height: 260,
      theme: .dark
    )
    _ = try await disabledHost.commitAndRender(at: 0.0)
    let disabledDesc = disabledHost.lowerDescriptor()
    #expect(disabledDesc.children.isEmpty)
    #expect(findDescriptor(disabledDesc, key: "perf-hud.root") == nil)
  }

  private func findDescriptor(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children {
      if let found = findDescriptor(child, key: key) { return found }
    }
    return nil
  }
}

private struct DecodedReport: Decodable {
  let frameCount: UInt64
  let p50FrameMs: Double
  let p95FrameMs: Double
  let p99FrameMs: Double
  let totalIncidents: UInt64
  let incidents: [DiagnosticIncident]
}
