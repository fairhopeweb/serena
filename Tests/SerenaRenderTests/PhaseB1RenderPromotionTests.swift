import SerenaCore
import SerenaRender
import Testing

@Suite("Phase B1 SerenaRender Promoted Contracts & Planners")
struct PhaseB1RenderPromotionTests {
  @Test("AtlasDirtyRect union and OutlineBounds dimensions behave deterministically")
  func atlasDirtyRectAndOutlineBounds() {
    let a = AtlasDirtyRect(x: 4, y: 8, width: 10, height: 12)
    let b = AtlasDirtyRect(x: 2, y: 16, width: 20, height: 6)
    let merged = a.union(b)
    #expect(merged == AtlasDirtyRect(x: 2, y: 8, width: 20, height: 14))
    #expect(merged.maxX == 22 && merged.maxY == 22)

    let bounds = OutlineBounds(minX: -10, minY: -5, maxX: 30, maxY: 25)
    #expect(bounds.width == 40 && bounds.height == 30 && !bounds.isEmpty)
    #expect(OutlineBounds.zero.isEmpty)
  }

  @Test("GPUInstance.packFade and unpackClipRadii round-trip uniform and mixed radii")
  func packFadeRoundTrip() {
    let clip = SIMD4<Float>(10, 20, 210, 120)
    let fade = GPUInstance.packFade(
      widths: SIMD4(8, 12, 16, 4),
      origins: SIMD4(6, 14, 218, 122),
      clip: clip,
      clipRadii: SIMD4(6, 10, 14, 8)
    )
    let unpackedXY = GPUInstance.unpackFloat16x2(fade.x)
    let unpackedZW = GPUInstance.unpackFloat16x2(fade.y)
    #expect(abs(unpackedXY.x - 8) < 0.01)
    #expect(abs(unpackedXY.y - 12) < 0.01)
    #expect(abs(unpackedZW.x - 16) < 0.01)
    #expect(abs(unpackedZW.y - 4) < 0.01)

    let unpackedRadii = GPUInstance.unpackClipRadii(fade.w)
    #expect(abs(unpackedRadii.x - 6) < 0.51)
    #expect(abs(unpackedRadii.y - 10) < 0.51)
    #expect(abs(unpackedRadii.z - 14) < 0.51)
    #expect(abs(unpackedRadii.w - 8) < 0.51)
  }

  @Test("SurfacePresentMode displaySyncEnabled and GPUSubmitTimings sanitization")
  func surfacePresentModeAndTimings() {
    #expect(SurfacePresentMode.fifo.displaySyncEnabled)
    #expect(SurfacePresentMode.fifoRelaxed.displaySyncEnabled)
    #expect(!SurfacePresentMode.immediate.displaySyncEnabled)
    #expect(!SurfacePresentMode.mailbox.displaySyncEnabled)

    let timings = GPUSubmitTimings(
      uploadMs: -1.0,
      encodeMs: .nan,
      submitMs: .infinity,
      readbackMs: 2.5,
      totalGpuMs: 5.0,
      commandBufferCount: -2,
      drawCallCount: 4,
      layerPassCount: -1,
      instanceCount: 10
    )
    #expect(timings.uploadMs == 0.0)
    #expect(timings.encodeMs == 0.0)
    #expect(timings.submitMs == 0.0)
    #expect(timings.readbackMs == 2.5)
    #expect(timings.commandBufferCount == 0)
    #expect(timings.drawCallCount == 4)
    #expect(timings.layerPassCount == 0)
    #expect(timings.instanceCount == 10)
  }

  @Test("RenderBackendRegistry registers, constructs, and resets factories cleanly")
  func renderBackendRegistryLifecycle() {
    final class DummyBackend: RenderPipelineBackend {
      var adapterInfo: WebGPUAdapterInfo { .softwareReference }
      var activeAdapterInfo: WebGPUAdapterInfo? { nil }
      var isUsingHardwareGPU: Bool { false }
      var presentsWithTransaction: Bool = false
      var lastFramePlan: GPUFramePlan { .empty }
      var lastSubmitTimings: GPUSubmitTimings { .zero }
      var framebuffer: RGBA8Framebuffer
      var clearColor: SIMD4<Float>
      var outlineStore: WindfoilOutlineStore?
      var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)?
      var effectRegistry: EffectRegistry?
      var validateSwapchainFrames: Bool = false
      var glyphPageCount: Int { 0 }
      var imageCount: Int { 0 }

      init(request: RenderBackendRequest) {
        self.framebuffer = RGBA8Framebuffer(width: request.width, height: request.height)
        self.clearColor = request.clearColor
      }

      func setPackedOutlineTexels(_: [UInt32]) {}
      func setPackedOutlineTexels(_: [SIMD4<UInt32>]) {}
      func setPresentsWithTransaction(_ enabled: Bool) { presentsWithTransaction = enabled }
      func setPresentsWithTransaction(_ enabled: Bool, on _: borrowing GPUSurfaceTarget) {
        presentsWithTransaction = enabled
      }
      func registerImage(_: RGBA8Framebuffer) -> Int { 0 }
      func replaceImage(at _: Int, _: RGBA8Framebuffer) {}
      func truncateImages(to _: Int) {}
      func registerGlyphPage(_: GlyphPage) -> Int { 0 }
      func replaceGlyphPage(at _: Int, _: GlyphPage) {}
      func truncateGlyphPages(to _: Int) {}
      func invalidateDamage() {}
      func createSurfaceTarget(
        descriptor _: NativeSurfaceDescriptor,
        width _: Int,
        height _: Int,
        presentMode _: SurfacePresentMode,
        transparent _: Bool
      ) throws(SerenaGPUError) -> GPUSurfaceTarget {
        throw .hardwareUnavailable("dummy")
      }
      func submit(
        globals _: GlobalsUniform,
        instances _: Span<GPUInstance>,
        effectPayloads _: [GPUEffectPayload]
      ) throws(SerenaGPUError) {}
      func submitWithoutReadback(
        globals _: GlobalsUniform,
        instances _: Span<GPUInstance>,
        effectPayloads _: [GPUEffectPayload]
      ) throws(SerenaGPUError) {}
      func present(
        to _: borrowing GPUSurfaceTarget,
        globals _: GlobalsUniform,
        instances _: Span<GPUInstance>,
        effectPayloads _: [GPUEffectPayload]
      ) throws(SerenaGPUError) -> SurfaceFrameStatus { .presented }
    }

    RenderBackendRegistry.reset()
    #expect(!RenderBackendRegistry.hasRegisteredFactory)
    #expect(RenderBackendRegistry.makeBackend(width: 64, height: 32) == nil)

    RenderBackendRegistry.register { request in
      DummyBackend(request: request)
    }
    defer { RenderBackendRegistry.reset() }

    #expect(RenderBackendRegistry.hasRegisteredFactory)
    let backend = RenderBackendRegistry.makeBackend(width: 64, height: 32, preferNativeGPU: false)
    #expect(backend != nil)
    #expect(backend?.framebuffer.width == 64)
    #expect(backend?.framebuffer.height == 32)
  }
}
