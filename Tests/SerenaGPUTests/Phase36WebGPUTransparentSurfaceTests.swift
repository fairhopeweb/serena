import SerenaRef
import SerenaRender
import Testing

@testable import SerenaGPU

@Suite("Phase 36 WebGPU Transparent Surface Alpha Mode Negotiation")
struct Phase36WebGPUTransparentSurfaceTests {
  @Test(
    "WebGPU choosePortableAlphaMode selects PreMultiplied -> PostMultiplied -> Auto when clear"
  )
  func transparentAlphaPreferenceOrder() {
    let allModes: [SurfaceCompositeAlphaMode] = [
      .opaque, .postMultiplied, .preMultiplied, .inherit,
    ]
    #expect(
      OwnedWebGPUSurface.choosePortableAlphaMode(from: allModes, transparent: true)
        == .preMultiplied
    )

    let postOnly: [SurfaceCompositeAlphaMode] = [.opaque, .postMultiplied]
    #expect(
      OwnedWebGPUSurface.choosePortableAlphaMode(from: postOnly, transparent: true)
        == .postMultiplied
    )

    let opaqueOnly: [SurfaceCompositeAlphaMode] = [.opaque]
    #expect(
      OwnedWebGPUSurface.choosePortableAlphaMode(from: opaqueOnly, transparent: true) == .auto
    )

    let empty: [SurfaceCompositeAlphaMode] = []
    #expect(OwnedWebGPUSurface.choosePortableAlphaMode(from: empty, transparent: true) == .auto)
  }

  @Test("WebGPU choosePortableAlphaMode selects Opaque -> alphaModes[0] when opaque")
  func opaqueAlphaPreferenceOrder() {
    let mixed: [SurfaceCompositeAlphaMode] = [.preMultiplied, .opaque, .postMultiplied]
    #expect(
      OwnedWebGPUSurface.choosePortableAlphaMode(from: mixed, transparent: false) == .opaque
    )

    let noOpaque: [SurfaceCompositeAlphaMode] = [.preMultiplied, .postMultiplied]
    #expect(
      OwnedWebGPUSurface.choosePortableAlphaMode(from: noOpaque, transparent: false)
        == .preMultiplied
    )

    let empty: [SurfaceCompositeAlphaMode] = []
    #expect(OwnedWebGPUSurface.choosePortableAlphaMode(from: empty, transparent: false) == .auto)
  }

  @Test("OwnedWebGPUSurface.effectiveClearColor enforces premultiplied alpha 0 transparency")
  func webGPUTransparentClearSanitization() {
    #expect(
      OwnedWebGPUSurface.effectiveClearColor(SIMD4(0.9, 0.5, 0.2, 0.0), transparent: true) == .zero
    )
    #expect(
      OwnedWebGPUSurface.effectiveClearColor(SIMD4(1.0, 0.25, 0.5, 0.5), transparent: true)
        == SIMD4(0.5, 0.25, 0.5, 0.5)
    )
    #expect(
      OwnedWebGPUSurface.effectiveClearColor(SIMD4(0.2, 0.3, 0.4, 1.0), transparent: false)
        == SIMD4(0.2, 0.3, 0.4, 1.0)
    )
  }

  @Test(
    "SurfaceConfiguration carries transparent flag and SerenaGPUBackend preserves alpha 0 clear"
  )
  func surfaceConfigurationAndTransparentOffscreenClear() throws {
    let config = SurfaceConfiguration(
      width: 640, height: 400, presentMode: .fifo, transparent: true
    )
    #expect(config.transparent)
    #expect(config.width == 640 && config.height == 400 && config.presentMode == .fifo)

    let backend = SerenaGPUBackend(width: 16, height: 16, clearColor: .zero)
    let globals = GlobalsUniform(viewport: SIMD2(16, 16))
    let instances: [GPUInstance] = [
      GPUInstance(rect: SIMD4(4, 4, 8, 8), fill: SIMD4(0.0, 1.0, 0.0, 1.0))
    ]
    try backend.submit(globals: globals, instances: instances.span)
    let fb = backend.framebuffer
    #expect(fb.pixel(x: 1, y: 1) == .clear)
    #expect(fb.pixel(x: 8, y: 8).a == 255)
  }
}
