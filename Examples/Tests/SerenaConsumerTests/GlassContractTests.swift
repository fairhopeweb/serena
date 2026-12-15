import Serena
import Testing

@Suite("Public glass and compositing controls")
struct GlassContractTests {
  @AppActor
  @Test("A tinted avatar can knock out its surroundings inside a shared background")
  func avatar() async throws {
    let punched = try await render(.destinationOut)
    let filled = try await render(.normal)
    #expect(punched == filled + 2)
  }

  @AppActor
  private func render(_ mode: LayerBlendMode) async throws -> Int {
    let scene = GlassEffectContainer(spacing: 12) {
      ZStack {
        MetaballBackdrop(
          bubbles: [
            .init(center: SIMD2(16, 16), radius: 14),
            .init(rect: SIMD4(32, 2, 28, 28), radii: SIMD4(repeating: -12)),
          ], color: .blue
        )
        Circle().fill(.white).frame(width: 20, height: 20).blendMode(mode)
      }
      .frame(width: 64, height: 32)
      .layerIsolation()
      .brightness(0.1)
      .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
      .glassEffect(.regular, in: Capsule(style: .continuous), border: false, shadow: false)
    }
    let host = await SerenaAppHost.start(
      root: scene, width: 64, height: 32, preferNativeWebGPU: false)
    var stats = try await host.commitAndRender(at: 0)
    if host.needsCommit { stats = try await host.commitAndRender(at: 1.0 / 60.0) }
    return stats.instanceCount
  }
}
