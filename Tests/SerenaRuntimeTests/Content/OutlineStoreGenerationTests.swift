import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("SerenaRuntime Outline Store Generation Sync Regression")
struct OutlineStoreGenerationTests {
  init() { ensureTestGPUBackendRegistered() }

  private static let textStyle = TextStyle(fontSize: 20, color: .white)

  private static func tree(_ first: String, _ second: String) -> NodeDescriptor {
    NodeDescriptor(
      id: 1,
      style: CompactStyle(direction: .column, width: .points(240), height: .points(100)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(200), height: .points(40)),
          text: (first, textStyle), cacheToken: first == "ABC" ? 1 : 2
        ),
        NodeDescriptor(
          id: 3,
          style: CompactStyle(width: .points(200), height: .points(40)),
          text: (second, textStyle)
        ),
      ]
    )
  }

  /// Compare each instance's actual quadratic pieces to the same glyph compiled in isolation.
  /// A stale index can be in bounds and render a nonblank but completely different glyph.
  @RenderActor
  private static func verifyOutlines(
    _ pipeline: RenderPipeline, first: String, second: String
  ) throws -> WindfoilOutlineStore {
    let installed = try #require(pipeline.backend.outlineStore)
    let rows: [(NodeID, String)] = [(2, first), (3, second)]
    for (nodeID, text) in rows {
      let instances = try #require(pipeline.sceneTree.payloadsByID[nodeID]?.textInstances)
      var reference = TextSystem()
      let expected = reference.emitInstances(text: text, style: textStyle, mode: .windfoilOutline)
      #expect(instances.count == text.count)
      #expect(instances.count == expected.count)
      for (instance, glyph) in zip(instances, expected) {
        let index = try #require(Int(exactly: instance.border.x))
        try #require(installed.records.indices.contains(index))
        #expect(installed.records[index] == reference.outlineStore.records[Int(glyph.border.x)])
      }
    }
    return installed
  }

  @RenderActor
  private static func backendOutlineCount(_ pipeline: RenderPipeline) -> Int {
    pipeline.backend.outlineStore?.records.count ?? 0
  }

  @Test("An exiting subtree retains its exact outlines through eviction and same-epoch growth")
  func exitingGlyphsStayPinned() async throws {
    let pipeline = await RenderPipeline(
      width: 240, height: 100, clearColor: .black, preferNativeWebGPU: false
    )
    let session = await AppSession(
      pipeline: pipeline, clearColor: .black, glyphRenderMode: .windfoilOutline,
      textCacheBudget: TextCacheBudget(maxCompiledOutlines: 4)
    )
    let viewport = SIMD2<Float>(240, 100)
    let style = CompactStyle(width: .points(200), height: .points(40))
    let exiting = NodeDescriptor(
      id: 10, style: style,
      transition: Transition(
        opacity: 0, enterCurve: .easeOut(duration: 0.2), exitCurve: .linear(duration: 0.4)
      ),
      children: [NodeDescriptor(id: 2, style: style, text: ("ABC", Self.textStyle))]
    )
    let before = NodeDescriptor(id: 1, style: style, children: [exiting])
    await session.commit(root: before, viewport: viewport, at: 0)
    _ = try await pipeline.renderFrame(at: 0)

    func replacement(_ text: String) -> NodeDescriptor {
      NodeDescriptor(
        id: 1, style: style,
        children: [NodeDescriptor(id: 3, style: style, text: (text, Self.textStyle))]
      )
    }
    for (step, text) in ["DEF", "DEFG", "HIJ"].enumerated() {
      let time = 0.05 * Double(step + 1)
      await session.commit(root: replacement(text), viewport: viewport, at: time)
      _ = try await pipeline.renderFrame(at: time + 0.025)
      #expect(await pipeline.presencePhase(for: 10) == .exiting)
      #expect(await session.textEmitter.outlineStoreGeneration == (step == 2 ? 2 : 1))
      #expect(await session.lastCommitKind == .full)
      let installed = try await Self.verifyOutlines(pipeline, first: "ABC", second: text)
      #expect(installed.records.count == text.count + 3)
    }
    _ = try await pipeline.renderFrame(at: 1)
    #expect(await pipeline.exitingMotionNodeCount == 0)
    await session.commit(root: replacement("HIJ"), viewport: viewport, at: 1.1)
    let count = await Self.backendOutlineCount(pipeline)
    #expect(count == 3)
  }

  @Test("All nodes retain exact outlines across equal-count store rebuilds", arguments: [4, 8])
  func outlineRebuildPreservesBothRows(budget: Int) async throws {
    let pipeline = await RenderPipeline(
      width: 240, height: 100, clearColor: .black, preferNativeWebGPU: false
    )
    let session = await AppSession(
      pipeline: pipeline, clearColor: .black, glyphRenderMode: .windfoilOutline,
      textCacheBudget: TextCacheBudget(maxCompiledOutlines: budget)
    )
    let viewport = SIMD2<Float>(240, 100)
    await session.commit(root: Self.tree("ABC", "DEF"), viewport: viewport, at: 0)
    let frame1 = try await pipeline.renderFrame(at: 0)
    #expect(frame1.wasWholeRedraw)
    let generation = await session.textEmitter.outlineStoreGeneration
    #expect(generation == (budget < 6 ? 1 : 0))
    let installed1 = try await Self.verifyOutlines(pipeline, first: "ABC", second: "DEF")
    #expect(installed1.records.count == 6)

    // Equal record counts must still cause a fresh upload and whole redraw.
    await session.commit(root: Self.tree("GHI", "JKL"), viewport: viewport, at: 1.0 / 60)
    let frame2 = try await pipeline.renderFrame(at: 1.0 / 60)
    let installed2 = try await Self.verifyOutlines(pipeline, first: "GHI", second: "JKL")
    let generation2 = await session.textEmitter.outlineStoreGeneration
    let store2 = await session.textEmitter.textSystem.outlineStore
    #expect(generation2 == generation + 1)
    #expect(installed2.records.count == 6)
    #expect(installed2 == store2)
    #expect(installed2 != installed1)
    #expect(frame2.wasWholeRedraw)

    let fb = await pipeline.framebuffer()
    for yStart in [0, 40] {
      var lit = 0
      for y in yStart..<(yStart + 40) {
        for x in 0..<200 where fb.pixel(x: x, y: y).r > 32 { lit += 1 }
      }
      #expect(lit > 0)
    }

    // The first row is reusable; even without any misses, an oversized store must compact.
    await session.commit(root: Self.tree("GHI", "J"), viewport: viewport, at: 2.0 / 60)
    _ = try await pipeline.renderFrame(at: 2.0 / 60)
    let compact = try await Self.verifyOutlines(pipeline, first: "GHI", second: "J")
    #expect(compact.records.count <= budget)
    let compactGeneration = await session.textEmitter.outlineStoreGeneration
    #expect(compactGeneration == generation2 + (budget < 6 ? 1 : 0))
    if budget < 6 {
      #expect(await session.lastCommitKind == .full)
    }
  }
}
