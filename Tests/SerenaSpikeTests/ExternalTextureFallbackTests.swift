import SerenaCore
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Synchronization
import Testing

@Suite("Portable producer in a headless session")
struct ExternalTextureFallbackTests {
  @Test("Rendering a published fallback requires no layout or app commits")
  @AppActor
  func headless() async throws {
    let registry = ExternalTextureRegistry.shared
    let snapshot = Mutex(RGBA8Framebuffer(width: 2, height: 2, clear: .black))
    let descriptor = ExternalTextureDescriptor(width: 2, height: 2, pixelFormat: .rgba8Unorm)
    let id = try registry.register(descriptor: descriptor, fallback: { snapshot.withLock { $0 } })
    defer { registry.unregister(id: id) }
    let session = try await HeadlessSession(width: 32, height: 32) {
      ExternalTextureView(id: id, contentMode: .fit, nearest: true)
        .frame(width: 32, height: 32)
    }
    let pipeline = session.host.pipeline
    let initial = try await session.framebuffer()
    #expect(initial.pixel(x: 16, y: 16) == .black)
    let commit = await pipeline.lastCommitID
    let wakes = Atomic<Int>(0)
    await pipeline.setLiveWakeHandler {
      _ = wakes.wrappingAdd(1, ordering: .relaxed)
    }
    snapshot.withLock { $0.clear(to: .white) }
    registry.publish(id: id)
    #expect(wakes.load(ordering: .relaxed) == 1)
    _ = try await pipeline.renderFrame(at: 1.0 / 120.0)
    let next = try await pipeline.captureFramebuffer()
    #expect(next.pixel(x: 16, y: 16) == .white)
    #expect(await pipeline.lastCommitID == commit)
    await pipeline.closeWindowResources()
    registry.publish(id: id)
    #expect(wakes.load(ordering: .relaxed) == 1)
  }
}
