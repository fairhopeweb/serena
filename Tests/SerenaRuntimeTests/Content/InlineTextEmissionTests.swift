import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("Inline text paint, caching, and image fallback")
struct InlineTextEmissionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Pill and border fade before selection, glyphs and oversized attachment on cache hits")
  @AppActor
  func orderingAndStandalone() async throws {
    let viewport = SIMD2<Float>(200, 36)
    let session = await AppSession.start(
      width: 200, height: 36, preferNativeWebGPU: false, imageAtlasPageSize: 16
    )
    let label = "\u{FFFC}chip"
    let range = 0..<label.utf8.count
    let span = TextSpan(
      range: range, layoutInsets: .init(leading: 2, trailing: 2),
      attachment: .init(id: 1, width: 14, ascent: 14),
      background: .init(
        fill: .black, hoverFill: .white, borderColor: .white, borderWidth: 1, cornerRadius: 4,
        continuousCorners: true)
    )
    var node = NodeDescriptor(
      id: 1, style: CompactStyle(width: .points(200), height: .points(36)),
      visual: NodeVisual(opacity: 0.5), text: (label, TextStyle()), textSpans: [span]
    )
    node.inlineImages[range] = NodeImage(
      key: ImageKey(lo: 1, hi: 0), framebuffer: RGBA8Framebuffer(width: 28, height: 14),
      contentMode: .fill
    )
    session.setReadOnlySelectionHighlights([1: (range, .white)])
    for time in [0.0, 0.1] {
      await session.commit(root: node, viewport: viewport, at: time)
      let instances = try await Self.instances(session.pipeline, at: time)
      guard instances.count >= 4 else {
        Issue.record("Expected pill, highlight, glyphs, and attachment")
        return
      }
      #expect(instances[0].radii.x == -4)
      #expect(instances[0].params.x == 1)
      #expect(instances[0].fill.w == 0.5)
      #expect(instances[0].border.w == 0.5)
      #expect(instances[1].params.y == PrimitiveKind.rect.shaderValue)
      #expect(instances[1].radii == .zero)
      #expect(instances[2].params.y == PrimitiveKind.glyph.shaderValue)
      let attachment = try #require(instances.last)
      #expect(attachment.params.y == PrimitiveKind.image.shaderValue)
      #expect(attachment.uv == SIMD4(7, 0, 14, 14))
      #expect(attachment.fill.w == 0.5)
    }
  }

  @Test("Fading Windfoil glyphs preserves distinct outline indices and scales only their fill")
  @AppActor
  func outlineOpacity() async throws {
    let session = await AppSession.start(
      width: 200, height: 36, preferNativeWebGPU: false, glyphRenderMode: .windfoilOutline
    )
    let viewport = SIMD2<Float>(200, 36)
    var node = NodeDescriptor(id: 1, text: ("ABC", .init()))
    await session.commit(root: node, viewport: viewport, at: 0)
    let normal = try await Self.instances(session.pipeline, at: 0).filter {
      $0.params.y == PrimitiveKind.glyph.shaderValue
    }
    node.visual.opacity = 0.5
    await session.commit(root: node, viewport: viewport, at: 0.1)
    let faded = try await Self.instances(session.pipeline, at: 0.1).filter {
      $0.params.y == PrimitiveKind.glyph.shaderValue
    }
    #expect(Set(normal.map { $0.border.x }).count == 3)
    #expect(faded.map(\.border) == normal.map(\.border))
    #expect(faded.map(\.fill) == normal.map { $0.fill * 0.5 })
  }

  @RenderActor
  private static func instances(_ pipeline: RenderPipeline, at time: Double) throws -> [GPUInstance]
  {
    let stats = try pipeline.renderFrame(at: time)
    return (0..<stats.instanceCount).map { pipeline.encoder.instanceBuffer[$0] }
  }

  @Test("Repainting a span preserves shaping, wrapping and layout measurements")
  @AppActor
  func paintChange() async {
    let session = await AppSession.start(width: 200, height: 50, preferNativeWebGPU: false)
    let viewport = SIMD2<Float>(200, 50)
    var node = NodeDescriptor(
      id: 1, text: ("code", .init()),
      textSpans: [
        .init(range: 0..<4, fontFamily: "SerenaMono", background: .init(fill: .white))
      ])
    await session.commit(root: node, viewport: viewport, at: 0)
    let stats = session.textCacheStats
    node.textSpans[0].background?.fill = .black
    node.textSpans[0].underline = true
    node.textSpans[0].color = .white
    await session.commit(root: node, viewport: viewport, at: 0.1)
    #expect(session.textCacheStats.shapeMisses == stats.shapeMisses)
    #expect(session.textCacheStats.layoutMisses == stats.layoutMisses)
    #expect(session.lastLayoutStats.leafMeasurements == 0)
    let cached = session.subtreeCache.emittedTextCacheByNodeID[1]
    #expect(cached?.sharedInstances.backgrounds.first?.instance.fill == Color.black.simd)
  }
}
