import SerenaCore
import SerenaGPU
import SerenaImage
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("SerenaRuntime Emitted Text Cache, Subtree Cache, & Incremental Commits")
struct SubtreeCacheAndTextCacheTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("NodeDescriptor.cacheToken automatically resets to 0 on any property mutation")
  func nodeDescriptorCacheTokenAutoInvalidation() {
    var node = NodeDescriptor(
      id: 1, key: "k", style: CompactStyle(width: .points(40)), cacheToken: 7
    )
    #expect(node.cacheToken == 7)
    node.style.width = .points(80)
    #expect(node.cacheToken == 0)

    node.cacheToken = 9
    node.visual.opacity = 0.5
    #expect(node.cacheToken == 0)

    node.cacheToken = 11
    node.motion = .spring(.snappy)
    #expect(node.cacheToken == 0)

    node.cacheToken = 13
    node.children.append(NodeDescriptor(id: 2))
    #expect(node.cacheToken == 0)
  }

  @Test("Per-node emitted text cache hits across commits and invalidates on style/scale/font/atlas")
  @AppActor
  func emittedTextCacheHitAndInvalidation() async {
    let session = await AppSession.start(
      width: 320,
      height: 120,
      clearColor: .black,
      preferNativeWebGPU: false
    )
    func makeTree(text: String, fontSize: Float = 14) -> NodeDescriptor {
      NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(320), height: .points(120)),
        children: [
          NodeDescriptor(
            id: 2,
            key: "label",
            style: CompactStyle(width: .points(200), height: .points(32)),
            text: (text, TextStyle(fontSize: fontSize))
          )
        ]
      )
    }

    _ = await session.commit(
      root: makeTree(text: "Hello Serena"), viewport: SIMD2(320, 120), scale: 1.0, at: 0.0
    )
    let layoutHitsAfter1 = session.textCacheStats.layoutHits
    let layoutMissesAfter1 = session.textCacheStats.layoutMisses
    #expect(session.subtreeCache.emittedTextCacheByNodeID[2] != nil)

    // Identical commit hits emittedTextCacheByNodeID without calling TextSystem.emitInstances!
    _ = await session.commit(
      root: makeTree(text: "Hello Serena"), viewport: SIMD2(320, 120), scale: 1.0, at: 0.016
    )
    #expect(session.textCacheStats.layoutHits == layoutHitsAfter1)
    #expect(session.textCacheStats.layoutMisses == layoutMissesAfter1)

    // Scale change invalidates cache cleanly and re-emits.
    _ = await session.commit(
      root: makeTree(text: "Hello Serena"), viewport: SIMD2(320, 120), scale: 2.0, at: 0.032
    )
    #expect(
      session.subtreeCache.emittedTextCacheByNodeID[2]?.key.scaleBits == Float(2.0).bitPattern
    )

    // registerFont invalidates emittedTextCacheByNodeID cleanly.
    session.registerFont(BundledFonts.jetBrainsMonoBold)
    #expect(session.subtreeCache.emittedTextCacheByNodeID.isEmpty)

    // Unmounting node 2 prunes its emitted text cache entry.
    _ = await session.commit(
      root: makeTree(text: "Hello Serena"), viewport: SIMD2(320, 120), scale: 2.0, at: 0.048
    )
    #expect(session.subtreeCache.emittedTextCacheByNodeID[2] != nil)
    _ = await session.commit(
      root: NodeDescriptor(id: 1, style: CompactStyle(width: .points(320), height: .points(120))),
      viewport: SIMD2(320, 120),
      scale: 2.0,
      at: 0.064
    )
    #expect(session.subtreeCache.emittedTextCacheByNodeID[2] == nil)
  }

  @Test(
    "Cached subtrees preserve lazy snapshot, pick, display:none removal, and GPU-only renderFrame"
  )
  @AppActor
  func cachedSubtreeIncrementalCommitSoundness() async throws {
    let session = await AppSession.start(
      width: 240,
      height: 160,
      clearColor: Color.srgb(red: 0.05, green: 0.06, blue: 0.10),
      preferNativeWebGPU: true
    )

    func makeGroup(id: UInt64, y: Float, label: String, token: UInt64, hidden: Bool = false)
      -> NodeDescriptor
    {
      NodeDescriptor(
        id: NodeID(id),
        key: "group-\(id)",
        style: CompactStyle(
          display: hidden ? .none : .flex,
          position: .absolute,
          insets: PositionInsets(top: y, left: 10),
          width: .points(200),
          height: .points(40)
        ),
        visual: NodeVisual(background: Color.srgb(red: 0.2, green: 0.5, blue: 0.8)),
        children: [
          NodeDescriptor(
            id: NodeID(id + 100),
            key: "text-\(id)",
            style: CompactStyle(width: .points(180), height: .points(24)),
            text: (label, TextStyle(fontSize: 13))
          )
        ],
        cacheToken: token
      )
    }

    let g1Clean = makeGroup(id: 10, y: 10, label: "Stable Group", token: 101)
    let g2V1 = makeGroup(id: 20, y: 60, label: "Dynamic v1", token: 201)
    let rootV1 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(240), height: .points(160)),
      children: [g1Clean, g2V1]
    )
    _ = await session.commit(root: rootV1, viewport: SIMD2(240, 160), scale: 1.0, at: 0.0)
    #expect(session.lastLifecycleDiff.mounted.count == 5)
    #expect(session.lastLifecycleDiff.unmounted.isEmpty)

    // Mutate only group 2; group 1 reuses both reconcile and collect caches via incremental delta.
    let g2V2 = makeGroup(id: 20, y: 60, label: "Dynamic v2", token: 202)
    let rootV2 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(240), height: .points(160)),
      children: [g1Clean, g2V2]
    )
    _ = await session.commit(root: rootV2, viewport: SIMD2(240, 160), scale: 1.0, at: 0.016)
    #expect(session.lastLifecycleDiff.mounted.isEmpty)
    #expect(session.lastLifecycleDiff.unmounted.isEmpty)

    // Lazy snapshot() still matches exact layout rects and text.
    let snap = session.snapshot()
    #expect(snap?.children.count == 2)
    #expect(snap?.children[0].rect == LayoutRect(x: 10, y: 10, width: 200, height: 40))
    #expect(snap?.children[1].children[0].text == "Dynamic v2")

    // pick(at:) works immediately after incremental commit even before renderFrame()!
    let hitBeforeRender = await session.pipeline.pick(at: SIMD2(30, 25))
    #expect(hitBeforeRender.hits.contains(where: { $0.nodeID == 10 }))

    // renderFrame(readback: false) executes GPU work and lazy capturePNG() produces valid PNG!
    let stats = try await session.pipeline.renderFrame(at: 0.016, readback: false)
    #expect(stats.instanceCount > 0)
    let png = try await session.pipeline.capturePNG()
    #expect(png.count > 64)
    #expect(Array(png.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])

    // Hiding group 2 via display: .none removes it from RenderPipeline hit-testing cleanly.
    let g2Hidden = makeGroup(id: 20, y: 60, label: "Dynamic v2", token: 203, hidden: true)
    let rootV3 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(240), height: .points(160)),
      children: [g1Clean, g2Hidden]
    )
    _ = await session.commit(root: rootV3, viewport: SIMD2(240, 160), scale: 1.0, at: 0.032)
    let hitHidden = await session.pipeline.pick(at: SIMD2(30, 75))
    #expect(!hitHidden.hits.contains(where: { $0.nodeID == 20 }))

    // Unmounting group 1 cleanly fires unmounted diff and prunes layout & caches.
    let rootV4 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(240), height: .points(160)),
      children: [g2V2]
    )
    _ = await session.commit(root: rootV4, viewport: SIMD2(240, 160), scale: 1.0, at: 0.048)
    #expect(session.lastLifecycleDiff.unmounted == [10, 110])
    #expect(session.lastLayoutRect(for: 10) == nil)
    #expect(session.subtreeCache.collectSubtreeCache[10] == nil)
  }

  @Test("Rejected incremental commit preserves lifecycle diff, new glyphs, and new images")
  @AppActor
  func rejectedIncrementalCommitResyncsAtlasesAndLifecycleDiff() async throws {
    let session = await AppSession.start(width: 240, height: 140, preferNativeWebGPU: false)
    let textStyle = TextStyle(fontSize: 18, color: Color(red: 1, green: 1, blue: 1, alpha: 1))
    var redFB = RGBA8Framebuffer(width: 16, height: 16)
    redFB.clear(to: RGBA8Pixel(r: 240, g: 30, b: 30, a: 255))
    var greenFB = RGBA8Framebuffer(width: 16, height: 16)
    greenFB.clear(to: RGBA8Pixel(r: 20, g: 230, b: 40, a: 255))

    let cleanGroup = NodeDescriptor(
      id: 10,
      style: CompactStyle(width: .points(100), height: .points(40)),
      text: ("Keep", textStyle),
      cacheToken: 101
    )
    let oldSibling = NodeDescriptor(
      id: 20,
      style: CompactStyle(width: .points(40), height: .points(40)),
      visual: NodeVisual(
        content: .init(
          image: NodeImage(
            key: ImageKey(lo: 11, hi: 0), framebuffer: redFB, contentMode: .stretch, nearest: true
          )
        )
      )
    )
    let root1 = NodeDescriptor(
      id: 1,
      style: CompactStyle(
        display: .flex, direction: .column, width: .points(240), height: .points(140)
      ),
      children: [cleanGroup, oldSibling]
    )
    _ = await session.commit(root: root1, viewport: SIMD2(240, 140), scale: 1.0, at: 0.0)

    // Advance RenderPipeline independently so AppSession's next delta base mismatches.
    let external = SceneCommit(
      commitID: 999, timestamp: 0.008, viewport: SIMD2(240, 140), scale: 1.0,
      clearColor: .black, animateInsertions: false, targets: [], nodes: [],
      atlasGlyphPages: [], atlasRevision: 0, atlasImagePages: nil,
      outlineStore: nil, hitEntries: []
    )
    _ = await session.pipeline.apply(external)

    // Commit 2 keeps cleanGroup (triggering delta attempt), unmounts 20, mounts 30 (new glyphs)
    // and 31 (new green image). applyIfMatchingBase returns false -> buildFullResyncCommit runs.
    let newText = NodeDescriptor(
      id: 30,
      style: CompactStyle(width: .points(160), height: .points(40)),
      text: ("ZQWXY987", textStyle)
    )
    let newImage = NodeDescriptor(
      id: 31,
      style: CompactStyle(width: .points(40), height: .points(40)),
      visual: NodeVisual(
        content: .init(
          image: NodeImage(
            key: ImageKey(lo: 22, hi: 0), framebuffer: greenFB, contentMode: .stretch, nearest: true
          )
        )
      )
    )
    let root2 = NodeDescriptor(
      id: 1,
      style: CompactStyle(
        display: .flex, direction: .column, width: .points(240), height: .points(140)
      ),
      children: [cleanGroup, newText, newImage]
    )
    _ = await session.commit(root: root2, viewport: SIMD2(240, 140), scale: 1.0, at: 0.016)
    #expect(session.commitCount == 3)
    #expect(session.lastLifecycleDiff.mounted == [30, 31])
    #expect(session.lastLifecycleDiff.unmounted == [20])

    _ = try await session.pipeline.renderFrame(at: 0.016, readback: true)
    let fb = await session.pipeline.framebuffer()
    #expect(Self.hasBrightPixel(in: fb, rect: LayoutRect(x: 0, y: 0, width: 100, height: 40)))
    #expect(Self.hasBrightPixel(in: fb, rect: LayoutRect(x: 0, y: 40, width: 160, height: 40)))
    let imgPx = fb.pixel(x: 20, y: 100)
    #expect(imgPx.g > 180 && imgPx.r < 60)
  }

  @Test("Mid-frame R8GlyphAtlas eviction invalidates cached text nodes and re-collects cleanly")
  @AppActor
  func midFrameGlyphAtlasEvictionRefreshesCachedTextNodes() async throws {
    let session = await AppSession.start(width: 240, height: 140, preferNativeWebGPU: false)
    // 2-page 64x64 atlas: Frame 1 fills both pages, Frame 2 replaces filler with new glyphs that
    // evict page 0 mid-frame while Frame 2's live working set ("AAA" + "QRSTUV") fits in 2 pages.
    session.textEmitter.textSystem = TextSystem(atlasPageSize: 64, atlasByteBudget: 64 * 64 * 2)
    let style = TextStyle(fontSize: 22, color: Color(red: 1, green: 1, blue: 1, alpha: 1))

    let cleanTextGroup = NodeDescriptor(
      id: 10,
      style: CompactStyle(width: .points(120), height: .points(40)),
      text: ("AAA", style),
      cacheToken: 501
    )
    let siblingV1 = NodeDescriptor(
      id: 20,
      style: CompactStyle(width: .points(220), height: .points(80)),
      text: ("BCDEFGHIJKLMNOP", style)
    )
    let root1 = NodeDescriptor(
      id: 1,
      style: CompactStyle(
        display: .flex, direction: .column, width: .points(240), height: .points(140)
      ),
      children: [cleanTextGroup, siblingV1]
    )
    _ = await session.commit(root: root1, viewport: SIMD2(240, 140), scale: 1.0, at: 0.0)
    // Second steady commit locks cleanTextGroup into collectSubtreeCache at the settled atlas gen.
    _ = await session.commit(root: root1, viewport: SIMD2(240, 140), scale: 1.0, at: 0.008)
    #expect(
      session.subtreeCache.collectSubtreeCache[10]?.key.glyphAtlasGeneration
        == session.textEmitter.textSystem.atlas.generation
    )

    // Frame 2: cleanTextGroup is cached while siblingV2 forces LRU eviction of page 0 mid-frame.
    let siblingV2 = NodeDescriptor(
      id: 20,
      style: CompactStyle(width: .points(220), height: .points(80)),
      text: ("QRSTUVWXYZ", style)
    )
    let root2 = NodeDescriptor(
      id: 1,
      style: CompactStyle(
        display: .flex, direction: .column, width: .points(240), height: .points(140)
      ),
      children: [cleanTextGroup, siblingV2]
    )
    _ = await session.commit(root: root2, viewport: SIMD2(240, 140), scale: 1.0, at: 0.016)
    #expect(session.textEmitter.textSystem.atlas.evictionCount > 0)

    _ = try await session.pipeline.renderFrame(at: 0.016, readback: true)
    let fb = await session.pipeline.framebuffer()
    #expect(Self.hasBrightPixel(in: fb, rect: LayoutRect(x: 0, y: 0, width: 120, height: 40)))
    #expect(Self.hasBrightPixel(in: fb, rect: LayoutRect(x: 0, y: 40, width: 220, height: 80)))
  }

  @Test("reconcileCommitTree conflict fallback prunes speculative LayoutStore nodes without leaks")
  @AppActor
  func conflictFallbackPrunesOrphanedSpeculativeLayoutNodes() async {
    let session = await AppSession.start(width: 240, height: 120, preferNativeWebGPU: false)
    let sharedChild = NodeDescriptor(
      id: 20,
      style: CompactStyle(width: .points(40), height: .points(20))
    )
    let cachedSubtree = NodeDescriptor(
      id: 10,
      style: CompactStyle(width: .points(100), height: .points(40)),
      children: [sharedChild],
      cacheToken: 777
    )
    let root1 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(240), height: .points(120)),
      children: [cachedSubtree]
    )
    _ = await session.commit(root: root1, viewport: SIMD2(240, 120), scale: 1.0, at: 0.0)
    #expect(session.liveLayoutNodeCount == 3)

    // Commit 2 introduces a sibling containing duplicate ID 20 carrying brand-new child 99 and
    // brand-new mask 100. Pass 1 skips cachedSubtree, allocates 99/100/wrapper, detects conflict
    // on ID 20, and falls back to allowSkip: false where cachedSubtree's ID 20 wins.
    let duplicateBranch = NodeDescriptor(
      id: 30,
      style: CompactStyle(width: .points(100), height: .points(40)),
      children: [
        NodeDescriptor(
          id: 20,
          style: CompactStyle(width: .points(40), height: .points(20)),
          children: [
            NodeDescriptor(id: 99, style: CompactStyle(width: .points(10), height: .points(10)))
          ],
          maskDescriptor: [
            NodeDescriptor(id: 100, style: CompactStyle(width: .points(10), height: .points(10)))
          ]
        )
      ]
    )
    let root2 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(240), height: .points(120)),
      children: [cachedSubtree, duplicateBranch]
    )
    _ = await session.commit(root: root2, viewport: SIMD2(240, 120), scale: 1.0, at: 0.016)
    #expect(session.liveLayoutNodeCount == 4)
    #expect(session.layoutNodeID(for: 99) == nil)
    #expect(session.layoutNodeID(for: 100) == nil)
    #expect(session.lastLifecycleDiff.mounted == [30])
    #expect(session.lastLifecycleDiff.unmounted.isEmpty)
  }

  @Test("applyIncrementalCommit updates MotionTrace header before frame 0")
  @AppActor
  func incrementalCommitUpdatesMotionTraceHeaderBeforeFrameZero() async {
    let session = await AppSession.start(width: 320, height: 200, preferNativeWebGPU: false)
    let cached = NodeDescriptor(
      id: 10,
      style: CompactStyle(width: .points(80), height: .points(40)),
      cacheToken: 888
    )
    let sibling1 = NodeDescriptor(
      id: 20,
      style: CompactStyle(width: .points(80), height: .points(40))
    )
    let root1 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(320), height: .points(200)),
      children: [cached, sibling1]
    )
    _ = await session.commit(root: root1, viewport: SIMD2(320, 200), scale: 1.0, at: 0.0)

    let sibling2 = NodeDescriptor(
      id: 20,
      style: CompactStyle(width: .points(120), height: .points(60))
    )
    let root2 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(640), height: .points(480)),
      children: [cached, sibling2]
    )
    _ = await session.commit(root: root2, viewport: SIMD2(640, 480), scale: 2.0, at: 0.016)

    let trace = await session.pipeline.trace
    #expect(trace.frameCount == 0)
    #expect(trace.width == 640)
    #expect(trace.height == 480)
    #expect(trace.scale == 2.0)
  }

  private static func hasBrightPixel(in fb: RGBA8Framebuffer, rect: LayoutRect) -> Bool {
    let minX = max(0, Int(rect.x))
    let minY = max(0, Int(rect.y))
    let maxX = min(fb.width, Int(rect.x + rect.width))
    let maxY = min(fb.height, Int(rect.y + rect.height))
    guard minX < maxX && minY < maxY else { return false }
    for y in minY..<maxY {
      for x in minX..<maxX {
        let p = fb.pixel(x: x, y: y)
        if p.r > 40 || p.g > 40 || p.b > 40 {
          return true
        }
      }
    }
    return false
  }
}
