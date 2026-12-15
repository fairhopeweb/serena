import SerenaCore
import SerenaGPU
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@Suite("Chart hardware parity")
struct HardwareTests {
  @Test("Complete labeled plots and synchronized overlays match the reference on each GPU")
  @AppActor
  func charts() async throws {
    let probe = ActivityProbe()
    let session = try await HeadlessSession(width: 300, height: 384) {
      ActivityCharts(probe: probe)
    }
    try await session.settle()
    let reference = try await exerciseSelection(probe, session)
    var preferences: [GPUBackendPreference] = [.wgpu]
    #if os(macOS) && SerenaMetal
      preferences.append(.metal)
    #endif
    var rendered = 0
    for preference in preferences {
      guard let pipeline = try await Self.hardwarePipeline(preference) else { continue }
      let frames: [RGBA8Framebuffer]
      do {
        let state = ActivityProbe()
        let host = SerenaAppHost(
          root: ActivityCharts(probe: state),
          session: AppSession(pipeline: pipeline, clearColor: Theme.light.palette.canvas),
          viewport: SIMD2(300, 384))
        let gpu = HeadlessSession(host: host)
        try await host.commitAndRender(at: 0)
        try await gpu.settle()
        frames = try await exerciseSelection(state, gpu)
      } catch {
        await pipeline.closeWindowResources()
        throw error
      }
      await pipeline.closeWindowResources()
      rendered += 1
      for (index, frame) in frames.enumerated() {
        let diff = PixelDiff.compare(frame, reference[index], channelTolerance: 2)
        #expect(
          diff.maxChannelDelta <= 2,
          "\(preference) frame \(index), \(diff.mismatchedPixels) pixels above tolerance")
      }
    }
    if GPUTestEnvironment.requiresGPU {
      #expect(rendered > 0)
      #if os(macOS) && SerenaMetal && BundledWGPU
        #expect(rendered == 2)
      #endif
    }
  }

  @RenderActor
  private static func hardwarePipeline(
    _ preference: GPUBackendPreference
  ) throws -> RenderPipeline? {
    let backend = try SerenaGPUBackend(
      width: 300, height: 384, executionMode: .automatic, backendPreference: preference)
    guard backend.isUsingHardwareGPU else {
      backend.closeGPUResources()
      return nil
    }
    if preference == .metal {
      #expect(backend.adapterInfo.backendKind == .metalNative)
    } else {
      #expect(
        backend.adapterInfo.backendKind == .wgpuNative || backend.adapterInfo.backendKind == .dawn)
    }
    return RenderPipeline(
      width: 300, height: 384, clearColor: Theme.light.palette.canvas, backend: backend)
  }
}
