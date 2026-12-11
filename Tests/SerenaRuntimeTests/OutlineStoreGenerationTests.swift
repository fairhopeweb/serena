import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("SerenaRuntime Outline Store Generation Sync Regression")
struct OutlineStoreGenerationTests {
  init() { ensureTestGPUBackendRegistered() }

  @RenderActor
  private static func snapshotBackendOutlineStore(
    _ pipeline: RenderPipeline
  ) -> WindfoilOutlineStore? {
    pipeline.backend.outlineStore
  }

  @RenderActor
  private static func snapshotGlyphInstances(
    _ pipeline: RenderPipeline,
    nodeIDs: [NodeID]
  ) -> [GPUInstance] {
    var out: [GPUInstance] = []
    for id in nodeIDs {
      if let payload = pipeline.payloadsByID[id] {
        out.append(contentsOf: payload.textInstances)
      }
    }
    return out
  }

  @Test("Mid-commit outlineStore reset retries full collect and re-uploads even at equal count")
  func midCommitOutlineResetRetriesAndReUploadsAtEqualCount() async throws {
    let pipeline = await RenderPipeline(
      width: 240,
      height: 100,
      clearColor: .black,
      preferNativeWebGPU: false
    )
    let session = await AppSession(
      pipeline: pipeline,
      clearColor: .black,
      glyphRenderMode: .windfoilOutline,
      textCacheBudget: TextCacheBudget(maxCompiledOutlines: 8)
    )
    let textStyle = TextStyle(fontSize: 20, color: .white)

    func makeTwoTextTree(first: String, second: String) -> NodeDescriptor {
      NodeDescriptor(
        id: 1,
        style: CompactStyle(direction: .column, width: .points(240), height: .points(100)),
        visual: NodeVisual(background: .black),
        children: [
          NodeDescriptor(
            id: 2,
            style: CompactStyle(width: .points(200), height: .points(40)),
            text: (first, textStyle)
          ),
          NodeDescriptor(
            id: 3,
            style: CompactStyle(width: .points(200), height: .points(40)),
            text: (second, textStyle)
          ),
        ]
      )
    }

    // Commit 1: 6 unique glyphs ("ABC" + "DEF") -> generation 0, 6 outline records.
    await session.commit(
      root: makeTwoTextTree(first: "ABC", second: "DEF"),
      viewport: SIMD2(240, 100),
      at: 0.0
    )
    let f1 = try await pipeline.renderFrame(at: 0.0)
    #expect(f1.wasWholeRedraw)

    let gen1 = await session.textSystem.outlineStoreGeneration
    let count1 = await session.textSystem.outlineStore.records.count
    let installed1 = await Self.snapshotBackendOutlineStore(pipeline)
    #expect(gen1 == 0)
    #expect(count1 == 6)
    #expect(installed1?.records.count == 6)

    // Commit 2: 6 new unique glyphs ("GHI" + "JKL") crosses maxCompiledOutlines (8) mid-commit!
    // Pass 1 resets on node 2/3, then assembleSceneCommit retries so BOTH nodes share generation 1
    // with the exact same post-reset record count (6 == 6).
    await session.commit(
      root: makeTwoTextTree(first: "GHI", second: "JKL"),
      viewport: SIMD2(240, 100),
      at: 1.0 / 60.0
    )
    let f2 = try await pipeline.renderFrame(at: 1.0 / 60.0)

    let gen2 = await session.textSystem.outlineStoreGeneration
    let store2 = await session.textSystem.outlineStore
    let installed2 = await Self.snapshotBackendOutlineStore(pipeline)
    #expect(gen2 == 1)
    #expect(store2.records.count == 6)
    #expect(installed2 == store2)
    #expect(installed2 != installed1)
    #expect(f2.wasWholeRedraw)

    // Verify every emitted glyph across both nodes references an in-bounds record in store2.
    let emitted = await Self.snapshotGlyphInstances(pipeline, nodeIDs: [2, 3])
    #expect(emitted.count == 6)
    for inst in emitted {
      let recIdx = Int(inst.border.x)
      #expect(recIdx >= 0 && recIdx < store2.records.count)
    }

    // Both rows render visible non-black glyph pixels (no corrupted/blank first node).
    let fb = await pipeline.framebuffer()
    var topLit = 0
    var bottomLit = 0
    for y in 0..<40 {
      for x in 0..<200 where fb.pixel(x: x, y: y).r > 32 { topLit += 1 }
    }
    for y in 40..<80 {
      for x in 0..<200 where fb.pixel(x: x, y: y).r > 32 { bottomLit += 1 }
    }
    #expect(topLit > 0)
    #expect(bottomLit > 0)
  }
}
