import SerenaCore
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@Suite("Render frame clock")
struct RenderFrameClockTests {
  @Test("Effect payloads and frame stats use the same finite, monotonic time")
  @AppActor
  func effectTime() async throws {
    let session = await AppSession.start(width: 24, height: 24, preferNativeWebGPU: false)
    let pipeline = session.pipeline
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(24), height: .points(24)),
      visual: NodeVisual(effectSpec: NodeEffectSpec(kind: .pulse, animated: true))
    )
    await session.commit(root: root, viewport: SIMD2(24, 24), at: 0)
    let samples: [(Double, Double)] = [
      (1, 1), (2, 2), (0.5, 2), (.nan, 2), (.infinity, 2), (2.25, 2.25),
      (.greatestFiniteMagnitude, .greatestFiniteMagnitude),
    ]
    for (sample, expected) in samples {
      let stats = try await pipeline.renderFrame(at: sample, readback: false)
      let payload = try #require(await pipeline.lastEffectPayloads.first)
      #expect(stats.timestamp == expected)
      #expect(payload.timing.x == min(Float(expected), .greatestFiniteMagnitude))
      #expect(payload.timing.x.isFinite)
    }
  }
}
