import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("Phase 35 Review Blocker Regressions (SerenaRuntime)")
struct Phase35RuntimeReviewRegressionsTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Blocker 4: Cached follower tracks matched source mount/resize and restores on unmount")
  @AppActor
  func matchedGeometryFollowerRestoresOriginalSizeAndInvalidatesCollectCache() async throws {
    let session = await AppSession.start(width: 240, height: 120, preferNativeWebGPU: false)
    let followerNode = NodeDescriptor(
      id: 20,
      style: CompactStyle(width: .points(30), height: .points(20)),
      visual: NodeVisual(background: .white),
      cacheToken: 777
    )

    func makeRoot(sourceRect: (Float, Float, Float, Float)?) -> NodeDescriptor {
      var children: [NodeDescriptor] = []
      if let s = sourceRect {
        children.append(
          NodeDescriptor(
            id: 10,
            style: CompactStyle(
              position: .absolute,
              insets: PositionInsets(top: s.1, left: s.0),
              width: .points(s.2),
              height: .points(s.3)
            ),
            visual: NodeVisual(background: .clear)
          )
        )
      }
      children.append(followerNode)
      return NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(240), height: .points(120)),
        children: children
      )
    }

    // Commit 1: no source -> follower at natural 30x20, cached in CollectSubtreeCache.
    _ = await session.commit(root: makeRoot(sourceRect: nil), viewport: SIMD2(240, 120), at: 0.0)
    _ = try await session.pipeline.renderFrame(at: 0.0)
    let p1 = try #require(await session.pipeline.presentedNode(for: 20))
    #expect(abs(p1.rect.width - 30) < 0.5 && abs(p1.rect.height - 20) < 0.5)
    #expect(abs(p1.offset.x) < 0.5 && abs(p1.offset.y) < 0.5)

    // Commit 2: source mounts at (80, 30, 90, 44) -> cached follower must match size & offset.
    let link = MatchedGeometryFollowerLink(
      sourceNodeID: 10, matchesPosition: true, matchesSize: true, anchor: SIMD2(0.5, 0.5)
    )
    _ = await session.commit(
      root: makeRoot(sourceRect: (80, 30, 90, 44)),
      viewport: SIMD2(240, 120),
      at: 0.1,
      matchedGeometryLinks: [20: link]
    )
    _ = try await session.pipeline.renderFrame(at: 0.1)
    let p2 = try #require(await session.pipeline.presentedNode(for: 20))
    #expect(abs(p2.rect.width - 90) < 0.5 && abs(p2.rect.height - 44) < 0.5)
    #expect(abs((p2.rect.x + Float(p2.offset.x)) - 80) < 1.0)

    // Commit 3: source moves & resizes to (110, 50, 70, 36).
    _ = await session.commit(
      root: makeRoot(sourceRect: (110, 50, 70, 36)),
      viewport: SIMD2(240, 120),
      at: 0.2,
      matchedGeometryLinks: [20: link]
    )
    _ = try await session.pipeline.renderFrame(at: 0.2)
    let p3 = try #require(await session.pipeline.presentedNode(for: 20))
    #expect(abs(p3.rect.width - 70) < 0.5 && abs(p3.rect.height - 36) < 0.5)
    #expect(abs((p3.rect.x + Float(p3.offset.x)) - 110) < 1.0)

    // Commit 4: source unmounts -> follower MUST restore natural 30x20 size & zero offset!
    _ = await session.commit(
      root: makeRoot(sourceRect: nil),
      viewport: SIMD2(240, 120),
      at: 0.3,
      matchedGeometryLinks: [:]
    )
    _ = try await session.pipeline.renderFrame(at: 0.3)
    let p4 = try #require(await session.pipeline.presentedNode(for: 20))
    #expect(abs(p4.rect.width - 30) < 0.5 && abs(p4.rect.height - 20) < 0.5)
    #expect(abs(p4.offset.x) < 0.5 && abs(p4.offset.y) < 0.5)
  }

  @Test(
    "Blocker 5: Incremental commit clearing loopSpecs stops oscillation and prunes active loops"
  )
  @AppActor
  func incrementalCommitRemovesLoopSpecsCleanly() async throws {
    let session = await AppSession.start(width: 160, height: 100, preferNativeWebGPU: false)
    let cachedSibling = NodeDescriptor(
      id: 10,
      style: CompactStyle(width: .points(40), height: .points(40)),
      visual: NodeVisual(background: .white),
      cacheToken: 101
    )
    let loopSpec = LoopSpec(property: .opacity, from: 0.2, to: 1.0, duration: 0.4)

    func makeRoot(withLoop: Bool) -> NodeDescriptor {
      NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(160), height: .points(100)),
        children: [
          cachedSibling,
          NodeDescriptor(
            id: 20,
            style: CompactStyle(width: .points(40), height: .points(40)),
            visual: NodeVisual(background: .white),
            loopSpecs: withLoop ? [loopSpec] : []
          ),
        ]
      )
    }

    _ = await session.commit(root: makeRoot(withLoop: true), viewport: SIMD2(160, 100), at: 0.0)
    _ = await session.commit(root: makeRoot(withLoop: true), viewport: SIMD2(160, 100), at: 0.01)
    #expect(await session.pipeline.hasActiveAnimations == true)

    // Incremental commit removes loopSpecs from node 20 while sibling 10 is reused from cache.
    let deltaCommit = session.buildCommitForPipeline(
      root: makeRoot(withLoop: false), viewport: SIMD2(160, 100), at: 0.02
    )
    #expect(deltaCommit.incrementalBaseCommitID != nil)
    let applied = await session.pipeline.applyIfMatchingBase(deltaCommit)
    #expect(applied == true)
    _ = try await session.pipeline.renderFrame(at: 0.02)
    #expect(await session.pipeline.hasActiveAnimations == false)
    let activeLoopCount = await session.pipeline.sceneTree.activeLoopNodeIDs.count
    #expect(activeLoopCount == 0)
  }

  private static func hasWarmEmojiPixel(
    in fb: RGBA8Framebuffer,
    yRange: Range<Int>,
    xMax: Int
  ) -> Bool {
    for y in yRange {
      for x in 0..<xMax {
        let px = fb.pixel(x: x, y: y)
        if Int(px.r) > Int(px.b) + 40 { return true }
      }
    }
    return false
  }

  @Test(
    "Blocker 6 & Suggestion 4: Color emoji in numericText/interpolate & atlas eviction parity"
  )
  @AppActor
  func textContentTransitionsPreserveColorEmojiAndSurviveAtlasEviction() async throws {
    let colrFace = try ColorEmojiFixture.makeCOLREmojiFace()
    let gpuSession = await AppSession.start(
      width: 240, height: 120, clearColor: .black, preferNativeWebGPU: true
    )
    let refSession = await AppSession.start(
      width: 240, height: 120, clearColor: .black, preferNativeWebGPU: false
    )
    gpuSession.textEmitter.textSystem = TextSystem(atlasPageSize: 64, atlasByteBudget: 64 * 64 * 2)
    refSession.textEmitter.textSystem = TextSystem(atlasPageSize: 64, atlasByteBudget: 64 * 64 * 2)
    gpuSession.registerFallbackFont(colrFace)
    refSession.registerFallbackFont(colrFace)

    let style = TextStyle(fontFamily: "Inter", fontSize: 20, color: .white)
    let curve = MotionAnimationSpec(curve: .linear(duration: 0.4))
    func makeRoot(numeric: String, interp: String, filler: String) -> NodeDescriptor {
      NodeDescriptor(
        id: 1,
        style: CompactStyle(
          display: .flex, direction: .column, width: .points(240), height: .points(120)
        ),
        children: [
          NodeDescriptor(
            id: 10, style: CompactStyle(width: .points(220), height: .points(36)),
            text: (numeric, style), motionSpec: curve, textContentTransition: .numericTextUp
          ),
          NodeDescriptor(
            id: 11, style: CompactStyle(width: .points(220), height: .points(36)),
            text: (interp, style), motionSpec: curve, textContentTransition: .interpolate
          ),
          NodeDescriptor(
            id: 12, style: CompactStyle(width: .points(220), height: .points(40)),
            text: (filler, style)
          ),
        ]
      )
    }

    let root0 = makeRoot(numeric: "\u{1F3A8} 41", interp: "Hi \u{1F3A8}", filler: "ABCDEFGHIJKLM")
    _ = await gpuSession.commit(root: root0, viewport: SIMD2(240, 120), at: 0.0)
    _ = await refSession.commit(root: root0, viewport: SIMD2(240, 120), at: 0.0)
    _ = try await gpuSession.pipeline.renderFrame(at: 0.0)
    _ = try await refSession.pipeline.renderFrame(at: 0.0)

    // Frame 1: trigger both transitions AND force mid-frame R8GlyphAtlas eviction!
    let root1 = makeRoot(numeric: "\u{1F3A8} 42", interp: "Go \u{1F3A8}", filler: "NOPQRSTUVWXYZ")
    _ = await gpuSession.commit(root: root1, viewport: SIMD2(240, 120), at: 0.0)
    _ = await refSession.commit(root: root1, viewport: SIMD2(240, 120), at: 0.0)
    #expect(gpuSession.textEmitter.textSystem.atlas.evictionCount > 0)

    _ = try await gpuSession.pipeline.renderFrame(at: 0.2)
    _ = try await refSession.pipeline.renderFrame(at: 0.2)
    let gpuFB = await gpuSession.pipeline.framebuffer()
    let refFB = await refSession.pipeline.framebuffer()
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 1).maxChannelDelta <= 1)
    #expect(Self.hasWarmEmojiPixel(in: gpuFB, yRange: 0..<36, xMax: 80))
    #expect(Self.hasWarmEmojiPixel(in: gpuFB, yRange: 36..<72, xMax: 120))

    // Suggestion 4: after settling (t = 1.0), subsequent commits clear active payload.
    let settledCommit = gpuSession.buildCommit(root: root1, viewport: SIMD2(240, 120), at: 1.0)
    #expect(settledCommit.nodes.first { $0.nodeID == 10 }?.textTransition == nil)
    #expect(settledCommit.nodes.first { $0.nodeID == 11 }?.textTransition == nil)
  }

  @Test("Blocker 7: TravelMode.screen preserves ancestor transform and allowsHitTesting(false)")
  @AppActor
  func screenTravelPreservesAncestorTransformAndHitTestExclusion() async throws {
    let session = await AppSession.start(width: 240, height: 240, clearColor: .black)

    func makeRoot(travelOffset: SIMD2<Float>, allowHits: Bool) -> NodeDescriptor {
      // Scaled 2x ancestor centered at (100, 100) wrapping a screen-traveling child.
      let child = NodeDescriptor(
        id: 20,
        key: "traveler",
        style: CompactStyle(width: .points(40), height: .points(40)),
        visual: NodeVisual(
          background: Color.srgb(red: 1.0, green: 0.2, blue: 0.2),
          transform: .init(offset: travelOffset)
        ),
        motionSpec: MotionAnimationSpec(curve: .linear(duration: 0.4)),
        travelMode: .screen
      )
      let ancestor = NodeDescriptor(
        id: 10,
        style: CompactStyle(
          position: .absolute,
          insets: PositionInsets(top: 60, left: 60),
          width: .points(80),
          height: .points(80)
        ),
        visual: NodeVisual(
          clipToBounds: true,
          allowsHitTesting: allowHits,
          transform: .init(scale: SIMD2(2.0, 2.0), scaleAnchor: SIMD2(0.5, 0.5))
        ),
        children: [child]
      )
      return NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(240), height: .points(240)),
        children: [ancestor]
      )
    }

    // 1. Verify ancestor 2x scale AND allowsHitTesting(false) are both preserved mid-flight!
    _ = await session.commit(
      root: makeRoot(travelOffset: .zero, allowHits: false),
      viewport: SIMD2(240, 240),
      at: 0.0
    )
    _ = await session.commit(
      root: makeRoot(travelOffset: SIMD2(20, 0), allowHits: false),
      viewport: SIMD2(240, 240),
      at: 0.0
    )
    _ = try await session.pipeline.renderFrame(at: 0.2)
    let mid = try #require(await session.pipeline.presentedNode(for: 20))
    #expect(mid.isScreenSpaceTraveling == true)

    // Ancestor scales around pivot (100, 100) by 2x. Child at (70..110, 60..100) maps to
    // screen (40..120, 20..100). Pixel (50, 30) is ONLY red if ancestor 2x scale applied!
    let fb = await session.pipeline.framebuffer()
    #expect(fb.pixel(x: 50, y: 30).r > 200)
    // Ancestor had allowsHitTesting(false): pick must NOT return the traveling child!
    let pickBlocked = await session.pipeline.pick(at: SIMD2(80, 60))
    #expect(!pickBlocked.hits.contains { $0.nodeID == 20 })

    // 2. When ancestor allows hit testing, scaled coordinate (70, 30) hits child 20
    // (at t=0.3 offset is 17.5 -> rect [77.5..117.5, 60..100] -> scaled [55..135, 20..100]).
    _ = await session.commit(
      root: makeRoot(travelOffset: SIMD2(40, 0), allowHits: true),
      viewport: SIMD2(240, 240),
      at: 0.2
    )
    _ = try await session.pipeline.renderFrame(at: 0.3)
    let pickAllowed = await session.pipeline.pick(at: SIMD2(70, 30))
    #expect(pickAllowed.hits.contains { $0.nodeID == 20 })
  }
}
