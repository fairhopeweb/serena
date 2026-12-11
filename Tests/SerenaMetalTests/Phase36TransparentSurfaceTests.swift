import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaMetal

#if SerenaMetal && canImport(QuartzCore)
  import QuartzCore
#endif

@Suite("Phase 36 Metal Transparent Swapchains & Clear Alpha")
struct Phase36TransparentSurfaceTests {
  @Test("MetalSurface.effectiveClearColor enforces premultiplied alpha 0.0 transparency cleanly")
  func effectiveClearColorSanitization() {
    let transparentZero = MetalSurface.effectiveClearColor(
      SIMD4(0.8, 0.4, 0.2, 0.0), transparent: true
    )
    #expect(transparentZero == .zero)

    let clampedPremul = MetalSurface.effectiveClearColor(
      SIMD4(1.0, 0.25, 0.5, 0.5), transparent: true
    )
    #expect(clampedPremul == SIMD4(0.5, 0.25, 0.5, 0.5))

    let opaquePreserved = MetalSurface.effectiveClearColor(
      SIMD4(0.2, 0.3, 0.4, 1.0), transparent: false
    )
    #expect(opaquePreserved == SIMD4(0.2, 0.3, 0.4, 1.0))
  }

  #if SerenaMetal && canImport(QuartzCore)
    @Test(
      "MetalSurface wires CAMetalLayer.isOpaque for transparent & opaque configurations",
      .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
    )
    func metalSurfaceConfiguresLayerOpacity() throws {
      let renderer = try MetalRenderer()
      let caLayer = CAMetalLayer()
      let rawPtr = unsafe Unmanaged.passUnretained(caLayer).toOpaque()
      let layerHandle = NativeSurfaceHandle(bitPattern: UInt(bitPattern: rawPtr))

      let surface = try MetalSurface(
        context: renderer.context,
        layerHandle: layerHandle,
        width: 64,
        height: 64,
        presentMode: .fifo,
        transparent: true
      )
      try withExtendedLifetime(caLayer) {
        #expect(surface.transparent)
        #expect(surface.isLayerOpaque == false)
        #expect(caLayer.isOpaque == false)

        let globals = GlobalsUniform(viewport: SIMD2(64, 64))
        let instances = [
          GPUInstance(rect: SIMD4(16, 16, 32, 32), fill: SIMD4(0.2, 0.6, 1.0, 1.0))
        ]
        let status1 = try surface.presentFrame(
          renderer: renderer,
          clearColor: .zero,
          globals: globals,
          instances: instances.span
        )
        #expect(status1 == .presented || status1 == .suboptimalPresented)
        #expect(surface.needsFreshPresent == (status1 == .suboptimalPresented))

        surface.setTransparent(false)
        #expect(surface.needsFreshPresent)
        #expect(!surface.transparent)
        #expect(surface.isLayerOpaque == true)
        #expect(caLayer.isOpaque == true)

        try surface.configure(
          MetalSurfaceConfiguration(
            width: 80, height: 80, pixelFormat: .bgra8Unorm, presentMode: .fifo, transparent: true
          )
        )
        #expect(surface.transparent)
        #expect(caLayer.isOpaque == false)
      }
    }

    @Test(
      "MetalRenderer clears transparent frames to alpha 0 while preserving drawn opaque rects",
      .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
    )
    func metalTransparentFrameClearAlphaZeroOnGPU() throws {
      let renderer = try MetalRenderer()
      let globals = GlobalsUniform(viewport: SIMD2(32, 32))
      let instances = [
        GPUInstance(rect: SIMD4(8, 8, 16, 16), fill: SIMD4(1.0, 0.0, 0.0, 1.0))
      ]
      let fb = try renderer.renderOffscreen(
        width: 32,
        height: 32,
        clearColor: .zero,
        globals: globals,
        instances: instances.span
      )
      let bgPixel = fb.pixel(x: 2, y: 2)
      #expect(bgPixel == .clear)
      let fgPixel = fb.pixel(x: 16, y: 16)
      #expect(fgPixel.a == 255)
      #expect(fgPixel.r > 200)
    }
  #endif
}
