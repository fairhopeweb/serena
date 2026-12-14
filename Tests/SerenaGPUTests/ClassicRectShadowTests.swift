import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaGPU

@Suite("Classic Rect/Shadow D3D12 Compact Shader & Cache")
struct ClassicRectShadowTests {
  @Test("Compact WGSL drops clip_alpha_stops/other branches and selector guards rect/shadow")
  func shaderCompositionAndSelectorGuards() {
    let compact = ShaderComposer.classicRectShadowWGSL()
    #expect(compact.contains("fn sd_rounded(") && compact.contains("fn shadow("))
    #expect(!compact.contains("clip_alpha_stops") && !compact.contains("ramp_stops"))
    #expect(!compact.contains("unpack_f16") && !compact.contains("else if (kind > 6.5)"))
    #expect(!ShadersWGSL.classicRectShadowFragmentWGSL.contains("textureLoad("))
    #expect(ShaderComposer.classicWGSL().contains("} else if (kind > 6.5) {"))

    let rect = GPUInstance.roundedRect(rect: SIMD4(4, 4, 20, 20), radius: 4, fill: .white)
    let shadow = GPUInstance.shadow(rect: SIMD4(6, 6, 20, 20), color: .black, sigma: 4)
    let emptyOK = WebGPUPipelineCache.isClassicRectShadowRun(Span())
    let mixedOK = WebGPUPipelineCache.isClassicRectShadowRun([rect, shadow, rect].span)
    #expect(!emptyOK && mixedOK)
    let badKinds: [Float] = [
      PrimitiveKind.glyph.shaderValue, PrimitiveKind.image.shaderValue, 0.25, .nan,
    ]
    for raw in badKinds {
      var bad = rect
      bad.params.y = raw
      let ok = WebGPUPipelineCache.isClassicRectShadowRun([rect, bad].span)
      #expect(!ok)
    }
    for lane in 0..<4 {
      var faded = rect
      faded.fade[lane] = 1
      let ok = WebGPUPipelineCache.isClassicRectShadowRun([shadow, faded].span)
      #expect(!ok)
    }
  }

  @Test(
    "Compact pipeline compiles, caches separately, matches classic pixels, and transitions",
    .enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired)
  )
  func compactPipelineParityCacheAndTransitions() throws {
    let clear = SIMD4<Float>(0.05, 0.07, 0.10, 1.0)
    let globals = GlobalsUniform(viewport: SIMD2(160, 120), flags: SIMD4(0, 1, 0, 0))
    func makeWGPU() throws -> (SerenaGPUBackend, WebGPURenderer) {
      let gpu = try SerenaGPUBackend(
        width: 160, height: 120, clearColor: clear, executionMode: .hardwareOnly,
        backendPreference: .wgpu)
      guard case .webGPU(let r) = gpu.hardwareRenderer else {
        throw SerenaGPUError.hardwareUnavailable("Expected live WebGPURenderer")
      }
      return (gpu, r)
    }
    let (fastGPU, fastR) = try makeWGPU()
    let (generalGPU, genR) = try makeWGPU()
    #expect(fastR.useClassicRectShadowFastPath == fastR.context.isD3D12Backend)
    fastR.useClassicRectShadowFastPath = true
    genR.useClassicRectShadowFastPath = false

    let eligible: [GPUInstance] = [
      .shadow(rect: SIMD4(10, 12, 48, 36), radius: 8, color: .black, sigma: 5),
      .roundedRect(
        rect: SIMD4(10, 10, 48, 36), radius: 8, fill: .white, border: .black, borderWidth: 2),
      GPUInstance(
        rect: SIMD4(66, 10, 44, 34), radii: SIMD4(repeating: -10), fill: SIMD4(0.15, 0.6, 0.45, 1),
        border: SIMD4(1, 0.8, 0.2, 1), params: SIMD4(1, 0, 0, 1), uv: SIMD4(2, 4, 3, 1),
        clip: SIMD4(68.25, 11.5, 108.75, 42.5)),
      GPUInstance(
        rect: SIMD4(116, 10, 34, 34), radii: SIMD4(8, 0, 0, 4), fill: SIMD4(0, 0, 0, 0.6),
        params: SIMD4(0, 1, 3, 1), uv: SIMD4(8, 8, 18, 18)),
      GPUInstance(
        rect: SIMD4(10, 56, 40, 22), radii: SIMD4(repeating: 4), fill: SIMD4(0.42, 0.17, 0.32, 0.5),
        params: SIMD4(0, 0, 2, 1), uv: SIMD4(2, 2, -36, 18)),
      .shadow(rect: SIMD4(60, 56, 36, 22), radius: 6, color: .white, sigma: 0),
      .roundedRect(rect: SIMD4(104, 56, 0, 0), fill: .white, clip: SIMD4(110, 60, 100, 50)),
    ]
    try fastGPU.submit(globals: globals, instances: eligible.span)
    try generalGPU.submit(globals: globals, instances: eligible.span)
    #expect(fastR.pipelines.uberPipelines.keys.contains { $0.classicRectShadow })
    #expect(!fastR.pipelines.uberPipelines.keys.contains { !$0.classicRectShadow })
    #expect(fastR.pipelines.shaderModules["classicRectShadow"] != nil)
    #expect(fastR.pipelines.shaderModules["classic"] == nil)
    #expect(!genR.pipelines.uberPipelines.keys.contains { $0.classicRectShadow })
    #expect(fastGPU.lastSubmitTimings.drawCallCount == 2)
    #expect(PixelDiff.compare(fastGPU.framebuffer, generalGPU.framebuffer).maxChannelDelta == 0)

    let fadeClip = SIMD4<Float>(10, 86, 50, 110)
    var faded = GPUInstance.roundedRect(
      rect: SIMD4(10, 86, 40, 24), radius: 6, fill: .white, clip: fadeClip)
    faded.fade = UberSDF.packFade(
      widths: SIMD4(repeating: 4), origins: fadeClip, clip: fadeClip,
      clipRadii: SIMD4(repeating: 6))
    let grad = GPUInstance(
      rect: SIMD4(60, 86, 40, 24), radii: SIMD4(repeating: 4), fill: SIMD4(0.9, 0.3, 0.2, 1),
      params: SIMD4(0, PrimitiveKind.verticalGradient.shaderValue, 0, 1), uv: SIMD4(0.2, 0.6, 1, 1))
    let ineligible = eligible + [faded, grad]
    try fastGPU.submit(globals: globals, instances: ineligible.span)
    try generalGPU.submit(globals: globals, instances: ineligible.span)
    #expect(fastR.pipelines.uberPipelines.keys.contains { !$0.classicRectShadow })
    #expect(PixelDiff.compare(fastGPU.framebuffer, generalGPU.framebuffer).maxChannelDelta == 0)

    genR.useClassicRectShadowFastPath = true
    try generalGPU.submit(globals: globals, instances: eligible.span)
    #expect(!genR.pipelines.uberPipelines.keys.contains { $0.classicRectShadow })
    #expect(genR.pipelines.shaderModules["classicRectShadow"] == nil)
  }
}
