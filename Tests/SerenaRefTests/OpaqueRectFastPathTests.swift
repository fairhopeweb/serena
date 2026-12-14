import SerenaCore
import SerenaRender
import Testing

@testable import SerenaRef

@Suite("Opaque Rounded-Rect Row Fast Path")
struct OpaqueRectFastPathTests {
  private func assertParity(
    w: Int = 16, h: Int = 32, stripY: Int = 0, srgb: Bool = true, origin: SIMD2<Float> = .zero,
    inst: GPUInstance, kind: PrimitiveKind = .rect, inLayer: Bool = false
  ) {
    let clear = Color.srgb(red: 0.14, green: 0.22, blue: 0.36, alpha: 0.85).simd
    var base = RGBA8Framebuffer(width: w, height: h)
    base.clear(linear: clear, srgbEncode: srgb)
    var fast = RGBA8StripTarget(framebuffer: base, stripOriginY: stripY, srgbTarget: srgb)
    var slow = RGBA8StripTarget(framebuffer: base, stripOriginY: stripY, srgbTarget: srgb)
    let region = PixelRect(x0: 0, y0: stripY, x1: w, y1: stripY + h)
    let clip = ClipEvaluator(clip: inst.clip, fade: inst.fade)
    let globals = GlobalsUniform(
      viewport: SIMD2(Float(w), Float(stripY + h)), flags: SIMD4(srgb ? 0 : 1, 0, 0, 0)
    )
    let scratch = LocalScratch(
      buffer: LinearFramebuffer(width: w, height: h), begin: inst,
      clip: clip, additive: false, isDstIn: false, dirty: false
    )
    var fastStack: [LocalScratch] = inLayer ? [scratch] : []
    var slowStack: [LocalScratch] = inLayer ? [scratch] : []
    TiledRasterizer.rasterizePrimitiveOp(
      inst: inst, kind: kind, clip: clip, region: region, tileRect: region, origin: origin,
      globals: globals, resources: AtlasResources(), target: &fast, stack: &fastStack,
      opaqueRectFastPath: true
    )
    TiledRasterizer.rasterizePrimitiveOp(
      inst: inst, kind: kind, clip: clip, region: region, tileRect: region, origin: origin,
      globals: globals, resources: AtlasResources(), target: &slow, stack: &slowStack,
      opaqueRectFastPath: false
    )
    #expect(fast.framebuffer.bytes == slow.framebuffer.bytes)
    if inLayer { #expect(fastStack[0].buffer.pixels == slowStack[0].buffer.pixels) }
  }

  @Test("Windows-only default and byte-exact parity across sRGB/raw, strips, and fallbacks")
  func parityAcrossTargetsStripsAndFallbacks() {
    #if os(Windows)
      #expect(TiledRasterizer.opaqueRectRowFastPathEnabled == true)
    #else
      #expect(TiledRasterizer.opaqueRectRowFastPathEnabled == false)
    #endif
    let fill = Color.srgb(red: 0.94, green: 0.96, blue: 0.99).simd
    let box = SIMD4<Float>(0, 0, 16, 32)
    let pRect = SIMD4<Float>(0, PrimitiveKind.rect.shaderValue, 0.5, 1)
    let row = GPUInstance(
      rect: SIMD4(0, 30.25, 16, 40), radii: SIMD4(repeating: 4), fill: fill, params: pRect,
      clip: SIMD4(0, 0, 16, 600)
    )
    let frac = GPUInstance(
      rect: SIMD4(-0.25, 32.5, 16.5, 31), radii: SIMD4(repeating: 4), fill: fill, params: pRect,
      clip: SIMD4(0.25, 33.25, 15.75, 62.75)
    )
    for srgb in [true, false] {
      assertParity(stripY: 32, srgb: srgb, inst: row)
      assertParity(stripY: 32, srgb: srgb, inst: frac)
    }
    let soft = UberSDF.packFade(widths: SIMD4(6, 0, 0, 0), origins: box, clip: box)
    let rnd = UberSDF.packFade(
      widths: .zero, origins: box, clip: box, clipRadii: SIMD4(repeating: 5)
    )
    let cases: [(GPUInstance, SIMD2<Float>, Bool)] = [
      (GPUInstance(rect: box, fill: SIMD4(0.5, 0.4, 0.3, 0.8), params: pRect), .zero, false),
      (
        GPUInstance(rect: box, fill: fill, border: Color.white.simd, params: SIMD4(1, 0, 0.5, 1)),
        .zero, false
      ),
      (GPUInstance(rect: box, fill: fill, params: SIMD4(0, 0, 1.5, 1)), .zero, false),
      (
        GPUInstance(rect: box, radii: SIMD4(repeating: -4), fill: fill, params: pRect),
        .zero, false
      ),
      (GPUInstance(rect: box, radii: SIMD4(0, 4, 4, 4), fill: fill, params: pRect), .zero, false),
      (GPUInstance(rect: box, fill: fill, params: pRect, clip: box, fade: soft), .zero, false),
      (GPUInstance(rect: box, fill: fill, params: pRect, clip: box, fade: rnd), .zero, false),
      (GPUInstance(rect: box, fill: SIMD4(.nan, 0, 0, 1), params: pRect), .zero, false),
      (GPUInstance(rect: box, fill: fill, params: pRect), SIMD2(0.5, 0), false),
      (GPUInstance(rect: box, fill: fill, params: pRect), .zero, true),
    ]
    for (inst, origin, inLayer) in cases {
      assertParity(origin: origin, inst: inst, inLayer: inLayer)
    }
  }
}
