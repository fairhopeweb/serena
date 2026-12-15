import SerenaCore
import SerenaGPU
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Synchronization
import Testing

@Suite("Effect arena upload, binding and readback")
struct EffectArenaSpikeTests {
  private static let msl = """
    inline float4 eval_custom_effect(
      float2 p, float2 uv, constant GPUEffectPayload &payload,
      float4 backdrop, float4 blurred, thread const EffectInputs &inputs
    ) {
      if (inputs.count == 21u) {
        float sum = 0;
        for (uint i = 0; i < 21u; ++i) { sum += effect_uniform(inputs, i).x; }
        return float4(sum / 231.0f, effect_uniform(inputs, 21u).x,
          effect_sample(inputs, 0u, uv).b, 1.0f);
      }
      return float4(effect_sample(inputs, 0u, uv).r, effect_sample(inputs, 1u, uv).g,
        effect_uniform(inputs, 63u).w, 1.0f);
    }
    """

  private static let wgsl = """
    fn eval_custom_effect(
      p: vec2<f32>, uv: vec2<f32>, payload: EffectPayload,
      backdrop: vec4<f32>, blurred: vec4<f32>
    ) -> vec4<f32> {
      if (bitcast<u32>(payload.bars3.y) == 21u) {
        var sum = 0.0;
        for (var i = 0u; i < 21u; i++) { sum += effect_uniform(i).x; }
        return vec4<f32>(sum / 231.0, effect_uniform(21u).x, effect_sample(0u, uv).b, 1.0);
      }
      return vec4<f32>(effect_sample(0u, uv).r, effect_sample(1u, uv).g,
        effect_uniform(63u).w, 1.0);
    }
    """

  private let textures = ExternalTextureRegistry.shared

  private func register(_ phase: EffectPhase, registry: EffectRegistry) -> UInt32 {
    registry.register(
      name: "arena", phase: phase, wgslFunction: Self.wgsl, mslFunction: Self.msl,
      safeMath: phase == .draw
    ) { _, site, _, _, uniforms, sample in
      let uv = SIMD2<Float>(repeating: 0.5)
      if site.arenaCount == 21 {
        var sum: Float = 0
        for i in 0..<uniforms.count { sum += uniforms[i].x }
        return SIMD4(sum / 231, 0, sample(0, uv).z, 1)
      }
      guard uniforms.count == 64, site.arenaOffset == 21 else { return .zero }
      return SIMD4(sample(0, uv).x, sample(1, uv).y, uniforms[63].w, 1)
    }
  }

  private func render(_ preference: GPUBackendPreference) throws {
    let gpu: SerenaGPUBackend
    do {
      gpu = try SerenaGPUBackend(
        width: 32, height: 16,
        executionMode: preference == .reference ? .referenceOnly : .hardwareOnly,
        backendPreference: preference)
    } catch {
      if preference == .reference || GPUTestEnvironment.requiresGPU { throw error }
      return
    }
    #expect(gpu.isUsingHardwareGPU == (preference != .reference))
    let registry = EffectRegistry()
    gpu.effectRegistry = registry
    let first = GPUEffectPayload(
      rect: SIMD4(0, 0, 16, 16), kind: .custom, customShaderID: register(.draw, registry: registry))
    let second = GPUEffectPayload(
      rect: SIMD4(16, 0, 16, 16), kind: .custom, phase: .backdrop,
      customShaderID: register(.backdrop, registry: registry))
    let instances: [GPUInstance] = [
      .effect(payloadIndex: 0, payload: first), .effect(payloadIndex: 1, payload: second),
    ]
    let a = try textures.register(
      descriptor: .init(width: 1, height: 1, pixelFormat: .rgba8UnormSRGB)
    ) { .init(width: 1, height: 1, bytes: [128, 0, 0, 255]) }
    defer { textures.unregister(id: a) }
    let b = try textures.register(
      descriptor: .init(width: 1, height: 1, pixelFormat: .rgba8Unorm)
    ) { .init(width: 1, height: 1, bytes: [0, 255, 0, 255]) }
    defer { textures.unregister(id: b) }

    var orb = InlineArray<21, SIMD4<Float>>(repeating: .zero)
    #expect(MemoryLayout.size(ofValue: orb) == 336)
    for i in 0..<orb.count { orb[i].x = Float(i + 1) }
    let uniforms = EffectUniforms()
    var block = InlineArray<64, SIMD4<Float>>(repeating: SIMD4(1, 0, 0, 0))
    let effects = EffectFrame()
    let globals = GlobalsUniform(viewport: SIMD2(32, 16))
    for tick in 0..<4 {
      effects.reset()
      uniforms.set(orb.span)
      effects.append(first, uniforms: uniforms)
      block[63].w = Float(tick % 2)
      uniforms.set(block.span)
      effects.append(second, uniforms: uniforms, auxiliary0: a, auxiliary1: b)
      if tick == 3 { textures.unregister(id: a) }
      try gpu.submit(globals: globals, instances: instances.span, effects: effects)
      #expect(gpu.failedCustomEffectCount == 0)
      #expect(gpu.framebuffer.pixel(x: 8, y: 8) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
      let right = gpu.framebuffer.pixel(x: 24, y: 8)
      #expect(abs(Int(right.r) - (tick == 3 ? 0 : 128)) <= 1)
      #expect(right.g == 255 && right.b == (tick % 2 == 0 ? 0 : 255))
      #expect(right.a == 255)
    }
    if let owner = gpu.gpuResourceOwnerID {
      let inventory = try #require(gpu.gpuInventory())
      #expect(MemoryRegistry.shared.snapshot().gpuOwners[owner] == inventory.bytes)
      gpu.closeGPUResources()
      #expect(MemoryRegistry.shared.snapshot().gpuOwners[owner] == nil)
    }
  }

  @Test("336-byte draw and 1,024-byte backdrop on SerenaRef")
  func reference() throws { try render(.reference) }

  @Test("336-byte draw and 1,024-byte backdrop on WebGPU")
  func webGPU() throws { try render(.wgpu) }

  #if os(macOS) && SerenaMetal
    @Test("336-byte draw and 1,024-byte backdrop on Metal")
    func metal() throws { try render(.metal) }
  #endif

  @Test("Mounted shader and layer inputs wake only render work")
  @AppActor
  func liveUpdates() async throws {
    let descriptor = ExternalTextureDescriptor(width: 1, height: 1, pixelFormat: .rgba8Unorm)
    let texture = try textures.register(descriptor: descriptor) {
      .init(width: 1, height: 1, clear: .white)
    }
    defer { textures.unregister(id: texture) }
    let uniforms = EffectUniforms()
    var input = InlineArray<21, SIMD4<Float>>(repeating: .zero)
    input[20] = SIMD4(0, 0, 0, 1)
    uniforms.set(input.span)
    let shader = EffectRegistry.shared.register(name: "live") { _, _, _, _, values, sample in
      guard values.count == 21 else { return .zero }
      return values[20] * sample(1, SIMD2(repeating: 0.5))
    }
    defer { EffectRegistry.shared.unregister(shader) }
    let session = try await HeadlessSession(width: 32, height: 16) {
      HStack(spacing: 0) {
        Box().frame(width: 16, height: 16)
          .shaderEffect(.init(shaderID: shader, uniforms: uniforms, auxiliary1: texture))
        Box().frame(width: 16, height: 16)
          .layerEffect(.init(shaderID: shader, uniforms: uniforms, auxiliary1: texture))
      }
    }
    let pipeline = session.host.pipeline
    let initial = try await session.framebuffer()
    #expect(initial.pixel(x: 8, y: 8) == .black && initial.pixel(x: 24, y: 8) == .black)
    let commit = await pipeline.lastCommitID
    let wakes = Atomic<Int>(0)
    await pipeline.setLiveWakeHandler { _ = wakes.wrappingAdd(1, ordering: .relaxed) }
    input[20] = SIMD4(repeating: 1)
    uniforms.set(input.span)
    uniforms.set(input.span)
    textures.publish(id: texture)
    #expect(wakes.load(ordering: .relaxed) == 2)
    _ = try await pipeline.renderFrame(at: 1.0 / 120.0)
    let updated = try await pipeline.captureFramebuffer(matchingCommit: commit)
    #expect(updated.pixel(x: 8, y: 8) == .white && updated.pixel(x: 24, y: 8) == .white)
    #expect(await pipeline.lastCommitID == commit)
    await pipeline.closeWindowResources()
    uniforms.set(.init())
    textures.publish(id: texture)
    #expect(wakes.load(ordering: .relaxed) == 2)
  }
}
