import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@Suite("Phase 37 SerenaRef Effect Safety & Adversarial Input Guards")
struct Phase37RefEffectSafetyTests {
  @Test("Blocker 3: Non-finite params.x, rect, grain time, smin k, and UInt32.max audioBars")
  func adversarialEffectPayloadsNeverTrapOrPropagateNaN() {
    let validGlass = GPUEffectPayload(
      rect: SIMD4(8, 8, 48, 36), radii: SIMD4(repeating: -14),
      kind: .liquidGlass, phase: .backdrop, intensity: 1.0, radius: 6.0,
      opacity: 1.0, params: SIMD4(10.0, .infinity, 0.5, 0.5),
      color0: Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.2).simd,
      color1: Color.white.simd,
      siblingRect: SIMD4(60, 8, 48, 36), siblingRadii: SIMD4(repeating: -14)
    )
    let nonFiniteRect = GPUEffectPayload(
      rect: SIMD4(Float.nan, 0, Float.infinity, 10), kind: .meshGradient, opacity: 1.0,
      color0: Color.red.simd, color1: Color.blue.simd
    )
    let hugeGrainTime = GPUEffectPayload(
      rect: SIMD4(8, 52, 40, 24), radii: SIMD4(repeating: 4),
      kind: .grain, time: 1e38, intensity: 0.8, opacity: 1.0, color0: Color.white.simd
    )
    let barsMax = GPUEffectPayload(
      rect: SIMD4(56, 52, 64, 24), kind: .audioBars, style: UInt32.max,
      opacity: 1.0, color0: Color.cyan.simd, color1: Color.purple.simd,
      bars0: SIMD4(0.3, 0.6, 0.9, 0.5), bars1: SIMD4(0.8, 0.4, 0.7, 0.2),
      bars2: SIMD4(0.5, 0.9, 0.6, 0.4), bars3: SIMD4(0.7, 0.3, 0.8, 0.5)
    )
    var bars16 = barsMax
    bars16.header.z = 16

    // Out-of-range / NaN slot indices in GPUInstance.params.x must safely no-op.
    var badSlotHuge = GPUInstance.effect(payloadIndex: 0, payload: validGlass)
    badSlotHuge.params.x = 1e30
    var badSlotNeg = GPUInstance.effect(payloadIndex: 0, payload: validGlass)
    badSlotNeg.params.x = -1.0
    var badSlotNaN = GPUInstance.effect(payloadIndex: 0, payload: validGlass)
    badSlotNaN.params.x = Float.nan

    let bg = GPUInstance.roundedRect(
      rect: SIMD4(0, 0, 128, 84), fill: Color(red: 0.2, green: 0.4, blue: 0.7, alpha: 1.0)
    )
    let payloads = [validGlass, nonFiniteRect, hugeGrainTime, barsMax]
    let instances = [
      bg, badSlotHuge, badSlotNeg, badSlotNaN,
      GPUInstance.effect(payloadIndex: 0, payload: validGlass),
      GPUInstance.effect(payloadIndex: 1, payload: nonFiniteRect),
      GPUInstance.effect(payloadIndex: 2, payload: hugeGrainTime),
      GPUInstance.effect(payloadIndex: 3, payload: barsMax),
    ]
    let globals = GlobalsUniform(viewport: SIMD2(128, 84), splitTime: SIMD2(0, 1e38))
    var fb = RGBA8Framebuffer(width: 128, height: 84)
    TiledRasterizer.render(
      into: &fb, clearColor: SIMD4(0.05, 0.05, 0.08, 1.0),
      globals: globals, instances: instances, effectPayloads: payloads
    )
    // Grain and liquidGlass with infinite k both render finite non-zero pixels.
    #expect(fb.pixel(x: 24, y: 24).a == 255)
    #expect(fb.pixel(x: 20, y: 64).a == 255)

    // UInt32.max audioBars style clamps to 16 bars identically to explicit style == 16.
    var fbMax = RGBA8Framebuffer(width: 128, height: 84)
    var fb16 = RGBA8Framebuffer(width: 128, height: 84)
    TiledRasterizer.render(
      into: &fbMax, clearColor: SIMD4(0, 0, 0, 1), globals: globals,
      instances: [GPUInstance.effect(payloadIndex: 0, payload: barsMax)],
      effectPayloads: [barsMax]
    )
    TiledRasterizer.render(
      into: &fb16, clearColor: SIMD4(0, 0, 0, 1), globals: globals,
      instances: [GPUInstance.effect(payloadIndex: 0, payload: bars16)],
      effectPayloads: [bars16]
    )
    #expect(fbMax.bytes == fb16.bytes)
  }
}
