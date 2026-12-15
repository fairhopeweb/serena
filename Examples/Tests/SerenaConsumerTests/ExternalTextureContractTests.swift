import Serena
import Testing

@Suite("Public external texture contracts")
struct ExternalTextureContractTests {
  @Test("A portable view can register a software source and retire its identifier")
  @AppActor
  func portableSource() async throws {
    let registry = ExternalTextureRegistry.shared
    let descriptor = ExternalTextureDescriptor(
      width: 4, height: 4, pixelFormat: .rgba8Unorm, alphaMode: .straight, colorSpace: .srgb)
    let source: ExternalTextureFallback = { RGBA8Framebuffer(width: 4, height: 4, clear: .black) }
    let id: ExternalTextureID = try registry.register(descriptor: descriptor, fallback: source)
    defer { registry.unregister(id: id) }
    let root = ExternalTextureView(id: id, nearest: true).frame(width: 40, height: 40)
    let host = await SerenaAppHost.start(root: root, width: 40, height: 40)
    _ = try await host.commitAndRender(at: 0)
    #expect(registry.descriptor(for: id) == descriptor)
    registry.publish(id: id)
    _ = try await host.renderFrame(at: 0.01)
    #expect(!host.needsCommit)
    registry.unregister(id: id)
    #expect(registry.descriptor(for: id) == nil)
    _ = try await host.renderFrame(at: 0.02)
  }
}
