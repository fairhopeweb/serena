import Serena
import Testing

@Suite("Public effect bindings")
struct EffectArenaContractTests {
  @AppActor
  @Test("Applications can publish complete effect blocks without a new scene commit")
  func shaderInputs() async throws {
    let inputs = EffectUniforms()
    var values = InlineArray<21, SIMD4<Float>>(repeating: .zero)
    values[20] = SIMD4(1, 0, 0, 1)
    inputs.set(values.span)
    let descriptor = ExternalTextureDescriptor(width: 1, height: 1, pixelFormat: .rgba8Unorm)
    let texture = try ExternalTextureRegistry.shared.register(descriptor: descriptor) {
      .init(width: 1, height: 1, clear: .white)
    }
    defer { ExternalTextureRegistry.shared.unregister(id: texture) }
    let evaluator: CustomEffectCPUEvaluator = { _, site, _, _, uniforms, sample in
      guard site.arenaCount == 21, uniforms.count == 21 else { return .zero }
      return uniforms[20] * sample(0, SIMD2(repeating: 0.5))
    }
    let registry = EffectRegistry.shared
    let id = registry.register(name: "tint", phase: .draw, safeMath: true, cpuEvaluator: evaluator)
    defer { registry.unregister(id) }
    let spec = ShaderEffectSpec(shaderID: id, uniforms: inputs, auxiliary0: texture)
    let root = Box().frame(width: 32, height: 32).shaderEffect(spec)
    let host = await SerenaAppHost.start(
      root: root, width: 32, height: 32, preferNativeWebGPU: false)
    _ = try await host.commitAndRender(at: 0)
    values[20] = SIMD4(0, 0, 1, 1)
    inputs.set(values.span)
    _ = try await host.renderFrame(at: 1.0 / 120.0)
    #expect(inputs.count == 21 && !host.needsCommit)
  }
}
