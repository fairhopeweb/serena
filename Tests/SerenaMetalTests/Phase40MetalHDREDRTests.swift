import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaMetal

#if SerenaMetal && canImport(QuartzCore)
  import QuartzCore
#endif

@Suite("Phase 40 Metal HDR/EDR Swapchains & Extended Linear Rendering")
struct Phase40MetalHDREDRTests {
  @Test("SurfaceColorSpace, EDRMetadataMode, and MetalSurfaceConfiguration defaults & EDR format")
  func surfaceConfigurationAndColorSpaceDefaults() {
    let defaultCfg = MetalSurfaceConfiguration(width: 128, height: 128)
    #expect(defaultCfg.pixelFormat == .bgra8Unorm)
    #expect(defaultCfg.colorSpace == .srgb)
    #expect(defaultCfg.enableEDR == false)
    #expect(defaultCfg.edrMetadata == .none)
    #expect(defaultCfg.effectivePixelFormat == .bgra8Unorm)

    let p3Cfg = MetalSurfaceConfiguration(
      width: 128, height: 128, colorSpace: .displayP3, enableEDR: false
    )
    #expect(p3Cfg.effectivePixelFormat == .bgra8Unorm)

    let edrCfg = MetalSurfaceConfiguration(
      width: 128, height: 128, colorSpace: .displayP3, enableEDR: true, edrMetadata: .hdr10
    )
    #expect(edrCfg.effectivePixelFormat == .rgba16Float)

    let extCfg = MetalSurfaceConfiguration(
      width: 128, height: 128, colorSpace: .extendedLinearSRGB, enableEDR: false
    )
    #expect(extCfg.effectivePixelFormat == .rgba16Float)

    let headroom = MetalSurface.queryEDRHeadroom()
    #expect(headroom.current.isFinite && headroom.potential.isFinite)
    #expect(headroom.current >= 1.0 && headroom.potential >= headroom.current)
  }

  #if SerenaMetal && canImport(QuartzCore)
    @Test(
      "MetalRenderer offscreen RGBA16Float presentBlit preserves HDR/EDR values > 1.0 on GPU",
      .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
    )
    func metalOffscreenRGBA16FloatEDRPreservation() throws {
      let renderer = try MetalRenderer()
      let globals = GlobalsUniform(viewport: SIMD2(32, 32))
      // HDR/EDR emissive fill with linear red = 1.75 (> 1.0 SDR white!).
      let instances = [
        GPUInstance(rect: SIMD4(4, 4, 24, 24), fill: SIMD4(1.75, 0.5, 0.25, 1.0))
      ]
      let hdrFB = try renderer.renderOffscreenRGBA16Float(
        width: 32,
        height: 32,
        clearColor: SIMD4(0.0, 0.0, 0.0, 1.0),
        globals: globals,
        instances: instances.span
      )
      let center = hdrFB[16 * 32 + 16]
      #expect(center.x > 1.65 && center.x < 1.85)
      #expect(abs(center.y - 0.5) < 0.02)
      #expect(abs(center.z - 0.25) < 0.02)
      #expect(abs(center.w - 1.0) < 0.02)

      let border = hdrFB[0]
      #expect(abs(border.x) < 0.01 && abs(border.y) < 0.01 && abs(border.w - 1.0) < 0.01)
    }

    @Test(
      "MetalSurface configures CAMetalLayer P3, Extended Linear sRGB, EDR, and HDR10/HLG",
      .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
    )
    func metalSurfaceHDREDRCAMetalLayerHardwareProof() throws {
      let renderer = try MetalRenderer()
      let caLayer = CAMetalLayer()
      let rawPtr = unsafe Unmanaged.passUnretained(caLayer).toOpaque()
      let layerHandle = NativeSurfaceHandle(bitPattern: UInt(bitPattern: rawPtr))
      let surface = try MetalSurface(
        context: renderer.context, layerHandle: layerHandle, width: 64, height: 64,
        presentMode: .fifo, colorSpace: .extendedLinearSRGB, enableEDR: true, edrMetadata: .hdr10
      )
      try withExtendedLifetime(caLayer) {
        #expect(surface.colorSpace == .extendedLinearSRGB && surface.enableEDR)
        #expect(surface.edrMetadata == .hdr10 && surface.pixelFormat == .rgba16Float)
        #expect(caLayer.pixelFormat == .rgba16Float && caLayer.wantsExtendedDynamicRangeContent)
        #expect(caLayer.colorspace != nil)

        let globals = GlobalsUniform(viewport: SIMD2(64, 64))
        let instances = [GPUInstance(rect: SIMD4(8, 8, 48, 48), fill: SIMD4(1.6, 0.8, 0.3, 1.0))]
        let statusHDR10 = try surface.presentFrame(
          renderer: renderer, clearColor: SIMD4(0, 0, 0, 1),
          globals: globals, instances: instances.span
        )
        #expect(statusHDR10 == .presented || statusHDR10 == .suboptimalPresented)

        try surface.configure(
          MetalSurfaceConfiguration(
            width: 64, height: 64, pixelFormat: .rgba16Float, presentMode: .fifo,
            colorSpace: .extendedLinearSRGB, enableEDR: true, edrMetadata: .hlg
          )
        )
        #expect(surface.edrMetadata == .hlg && caLayer.wantsExtendedDynamicRangeContent)

        try surface.configure(
          MetalSurfaceConfiguration(
            width: 64, height: 64, pixelFormat: .bgra8Unorm, presentMode: .fifo,
            colorSpace: .displayP3, enableEDR: false, edrMetadata: .none
          )
        )
        #expect(surface.colorSpace == .displayP3 && !surface.enableEDR)
        #expect(surface.pixelFormat == .bgra8Unorm && caLayer.pixelFormat == .bgra8Unorm)
        #expect(!caLayer.wantsExtendedDynamicRangeContent && caLayer.colorspace != nil)
        #expect(surface.effectiveColorSpace == .displayP3)
        #expect(surface.layerColorSpace == .displayP3)
        let statusP3 = try surface.presentFrame(
          renderer: renderer, clearColor: SIMD4(0.1, 0.2, 0.3, 1.0),
          globals: globals, instances: instances.span
        )
        #expect(statusP3 == .presented || statusP3 == .suboptimalPresented)
      }
    }

    @Test(
      "Blocker 4: enableEDR promotes sRGB/Display P3 to extendedLinearSRGB on CAMetalLayer",
      .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
    )
    func edrPromotesColorSpaceToExtendedLinearSRGB() throws {
      let renderer = try MetalRenderer()
      let caLayer = CAMetalLayer()
      let rawPtr = unsafe Unmanaged.passUnretained(caLayer).toOpaque()
      let layerHandle = NativeSurfaceHandle(bitPattern: UInt(bitPattern: rawPtr))

      let surface = try MetalSurface(
        context: renderer.context, layerHandle: layerHandle, width: 32, height: 32,
        presentMode: .fifo, colorSpace: .displayP3, enableEDR: true, edrMetadata: .hdr10
      )
      try withExtendedLifetime(caLayer) {
        #expect(surface.effectiveColorSpace == .extendedLinearSRGB)
        #expect(surface.pixelFormat == .rgba16Float)
        #expect(surface.layerColorSpace == .extendedLinearSRGB)
        #expect(caLayer.wantsExtendedDynamicRangeContent)

        try surface.configure(
          MetalSurfaceConfiguration(
            width: 32, height: 32, colorSpace: .srgb, enableEDR: true, edrMetadata: .none
          )
        )
        #expect(surface.effectiveColorSpace == .extendedLinearSRGB)
        #expect(surface.layerColorSpace == .extendedLinearSRGB)
        #expect(caLayer.pixelFormat == .rgba16Float)

        try surface.configure(
          MetalSurfaceConfiguration(
            width: 32, height: 32, colorSpace: .srgb, enableEDR: false, edrMetadata: .none
          )
        )
        #expect(surface.effectiveColorSpace == .srgb)
        #expect(surface.layerColorSpace == .srgb)
        #expect(!caLayer.wantsExtendedDynamicRangeContent)
      }
    }
  #endif
}
