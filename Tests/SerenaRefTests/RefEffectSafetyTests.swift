import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@Suite("SerenaRef Effect Safety & Adversarial Input Guards")
struct RefEffectSafetyTests {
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

  @Test("The evaluator's count matches the supplied span even with raw or malformed payloads")
  func rawOverridesAndInvalidRanges() async {
    let registry = EffectRegistry()
    let shader = registry.register(name: "bounds") { _, site, _, _, uniforms, _ in
      guard Int(site.arenaCount) == uniforms.count else { return .zero }
      if uniforms.isEmpty {
        return site.arenaOffset == 0 ? SIMD4(1, 0, 0, 1) : .zero
      }
      guard site.arenaOffset == 1 else { return .zero }
      return uniforms[Int(site.arenaCount) - 1]
    }
    let effect = GPUEffectPayload(
      rect: SIMD4(0, 0, 8, 48), kind: .custom, customShaderID: shader)
    let frame = EffectFrame()
    let values: [SIMD4<Float>] = [SIMD4(0, 1, 0, 1)]
    let uniforms = EffectUniforms(values.span)
    frame.append(effect, uniforms: uniforms)
    frame.append(effect, uniforms: uniforms)
    let valid = frame[1]
    var invalid = valid
    invalid.bars3.x = Float(bitPattern: UInt32.max)
    var oversized = valid
    oversized.bars3.y = Float(bitPattern: 65)
    let globals = GlobalsUniform(viewport: SIMD2(8, 48))
    let instances = [GPUInstance.effect(payloadIndex: 0, payload: valid)]
    let green = RGBA8Pixel(r: 0, g: 255, b: 0, a: 255)
    let red = RGBA8Pixel(r: 255, g: 0, b: 0, a: 255)
    for (payload, raw, expected) in [
      (valid, false, green), (valid, true, red), (invalid, false, red), (oversized, false, red),
    ] {
      let resources = AtlasResources(
        effectPayloads: [payload], effectRegistry: registry,
        effectArena: EffectArenaSnapshot(frame.arena))
      let overrides = raw ? [payload] : []
      var fb = RGBA8Framebuffer(width: 8, height: 48)
      TiledRasterizer.render(
        into: &fb, globals: globals, instances: instances,
        resources: resources, effectPayloads: overrides)
      #expect(fb.pixel(x: 4, y: 40) == expected)
      let parallel = await TiledRasterizer.renderParallel(
        width: 8, height: 48, globals: globals, instances: instances,
        resources: resources, effectPayloads: overrides)
      #expect(parallel == fb)
    }
  }
}
