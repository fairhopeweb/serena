import SerenaCore
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@Suite("NodeVisual offset, hidden, allowsHitTesting, and contentShapeRect")
struct NodeVisualBehaviorTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("NodeVisual defaults, Equatable, and non-finite offset sanitization")
  func nodeVisualDefaultsAndSanitization() {
    let base = NodeVisual()
    #expect(base.offset == .zero)
    #expect(base.allowsHitTesting == true)
    #expect(base.isVisuallyHidden == false)
    #expect(base.contentShapeRect == false)

    let nonFinite = NodeVisual(transform: .init(offset: SIMD2(.nan, .infinity)))
    #expect(nonFinite.offset == .zero)

    var mutated = NodeVisual(transform: .init(offset: SIMD2(12, -8)))
    #expect(mutated.offset == SIMD2(12, -8))
    #expect(mutated != base)
    mutated.offset = SIMD2(-.infinity, 5)
    #expect(mutated.offset == SIMD2(0, 5))

    #expect(NodeVisual(allowsHitTesting: false) != base)
    #expect(NodeVisual(isVisuallyHidden: true) != base)
    #expect(NodeVisual(contentShapeRect: true) != base)
  }

  @Test("NodeVisual.offset shifts rendered pixels, pick(at:), and children without moving siblings")
  func staticOffsetShiftsVisualsAndHitsWithoutLayoutShift() async throws {
    let session = await AppSession.start(width: 240, height: 140, clearColor: .black)
    let pipeline = await session.pipeline
    let live = Live<SIMD2<Float>>(SIMD2(10, 5))

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(direction: .row, width: .points(240), height: .points(140)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 10,
          key: "offset-parent",
          style: CompactStyle(width: .points(60), height: .points(50)),
          visual: NodeVisual(
            background: Color(red: 1, green: 0, blue: 0, alpha: 1),
            live: .init(offset: live),
            transform: .init(offset: SIMD2(40, 30))
          ),
          children: [
            NodeDescriptor(
              id: 11,
              key: "offset-child",
              style: CompactStyle(
                position: .absolute,
                insets: PositionInsets(top: 10, left: 10),
                width: .points(20),
                height: .points(20)
              ),
              visual: NodeVisual(background: Color(red: 0, green: 1, blue: 0, alpha: 1))
            )
          ]
        ),
        NodeDescriptor(
          id: 20,
          key: "flex-sibling",
          style: CompactStyle(width: .points(60), height: .points(50)),
          visual: NodeVisual(background: Color(red: 0, green: 0, blue: 1, alpha: 1))
        ),
      ]
    )

    await session.commit(root: root, viewport: SIMD2(240, 140), at: 0.0)

    // Layout rects stay at flex positions: node 10 at (0, 0) and sibling 20 at (60, 0).
    #expect(await session.lastLayoutRect(for: 10) == LayoutRect(x: 0, y: 0, width: 60, height: 50))
    #expect(await session.lastLayoutRect(for: 20) == LayoutRect(x: 60, y: 0, width: 60, height: 50))

    // Pre-render commit hit entries already honor offset + liveOffset = (50, 35).
    #expect(await pipeline.pick(at: SIMD2(70, 55)).nodeID == 11)

    _ = try await pipeline.renderFrame(at: 0.0)
    let fb = await pipeline.framebuffer()

    // Original layout origin (15, 15) is black (only root), NOT red.
    #expect(fb.pixel(x: 15, y: 15).r < 10)
    #expect(await pipeline.pick(at: SIMD2(15, 15)).nodeID == 1)

    // Sibling 20 remains stationary at (60..120, 0..50); check (85, 15) outside offset node 10.
    #expect(fb.pixel(x: 85, y: 15).b > 240)
    #expect(await pipeline.pick(at: SIMD2(85, 15)).nodeID == 20)

    // Offset parent 10 moved to (50..110, 35..85); check (100, 75) for red and hit rect.
    #expect(fb.pixel(x: 100, y: 75).r > 240)
    let parentPick = await pipeline.pick(at: SIMD2(100, 75))
    #expect(parentPick.nodeID == 10)
    #expect(parentPick.rect == LayoutRect(x: 50, y: 35, width: 60, height: 50))

    // Child 11 inherited (50, 35) -> lands at (60..80, 45..65).
    #expect(fb.pixel(x: 70, y: 55).g > 240)
    let childPick = await pipeline.pick(at: SIMD2(70, 55))
    #expect(childPick.nodeID == 11)
    #expect(childPick.rect == LayoutRect(x: 60, y: 45, width: 20, height: 20))
  }

  @Test("NodeVisual.isVisuallyHidden preserves layout while emitting 0 instances and 0 hits")
  func visuallyHiddenReservesLayoutSkipsPaintAndHits() async throws {
    let session = await AppSession.start(width: 200, height: 100, clearColor: .black)
    let pipeline = await session.pipeline

    await session.commit(
      root: Self.makeHiddenScene(hidden: true), viewport: SIMD2(200, 100), at: 0.0
    )
    // Sibling 20 MUST NOT collapse to x = 0; hidden box 10 still reserves its 80x60 rect.
    #expect(await session.lastLayoutRect(for: 10) == LayoutRect(x: 0, y: 0, width: 80, height: 60))
    #expect(await session.lastLayoutRect(for: 20) == LayoutRect(x: 80, y: 0, width: 60, height: 60))
    #expect(await pipeline.pick(at: SIMD2(15, 15)).hits.map(\.nodeID) == [1])

    let hiddenStats = try await pipeline.renderFrame(at: 0.0)
    // Only sibling 20 emitted 1 GPU instance; hidden node 10 + child 11 emitted 0 instances.
    #expect(hiddenStats.instanceCount == 1)
    let hiddenFB = await pipeline.framebuffer()
    #expect(hiddenFB.pixel(x: 15, y: 15).r == 0)
    #expect(hiddenFB.pixel(x: 15, y: 15).g == 0)
    #expect(hiddenFB.pixel(x: 100, y: 20).b > 240)
    #expect(await pipeline.pick(at: SIMD2(15, 15)).hits.map(\.nodeID) == [1])
    #expect(await pipeline.pick(at: SIMD2(50, 40)).hits.map(\.nodeID) == [1])
    #expect(await pipeline.pick(at: SIMD2(100, 20)).nodeID == 20)

    // Unhiding restores both instances and hit-testing cleanly.
    await session.commit(
      root: Self.makeHiddenScene(hidden: false), viewport: SIMD2(200, 100), at: 0.1
    )
    let visibleStats = try await pipeline.renderFrame(at: 0.1)
    #expect(visibleStats.instanceCount == 3)
    #expect(await pipeline.framebuffer().pixel(x: 15, y: 15).g > 240)
    #expect(await pipeline.pick(at: SIMD2(15, 15)).nodeID == 11)
    #expect(await pipeline.pick(at: SIMD2(50, 40)).nodeID == 10)

    // A visually hidden root produces 0 GPU instances and nil pick(at:).
    let hiddenRoot = NodeDescriptor(
      id: 99,
      style: CompactStyle(width: .points(100), height: .points(80)),
      visual: NodeVisual(
        background: Color(red: 1, green: 1, blue: 0, alpha: 1),
        isVisuallyHidden: true,
        contentShapeRect: true
      )
    )
    await session.commit(root: hiddenRoot, viewport: SIMD2(200, 100), at: 0.2)
    #expect(await session.lastLayoutRect(for: 99) == LayoutRect(x: 0, y: 0, width: 100, height: 80))
    let hiddenRootStats = try await pipeline.renderFrame(at: 0.2)
    #expect(hiddenRootStats.instanceCount == 0)
    #expect(await pipeline.pick(at: SIMD2(40, 40)).nodeID == nil)
  }

  @Test("NodeVisual.allowsHitTesting = false paints normally while pick(at:) falls through subtree")
  func allowsHitTestingFalsePaintsButFallsThrough() async throws {
    let session = await AppSession.start(width: 160, height: 120, clearColor: .black)
    let pipeline = await session.pipeline

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(160), height: .points(120)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 10,
          key: "background-target",
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 10, left: 10),
            width: .points(100),
            height: .points(100)
          ),
          visual: NodeVisual(background: Color(red: 0, green: 0, blue: 1, alpha: 1))
        ),
        NodeDescriptor(
          id: 20,
          key: "passthrough-overlay",
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 20, left: 20),
            width: .points(80),
            height: .points(80)
          ),
          visual: NodeVisual(
            background: Color(red: 1, green: 0, blue: 0, alpha: 1),
            allowsHitTesting: false,
            contentShapeRect: true
          ),
          children: [
            NodeDescriptor(
              id: 21,
              key: "overlay-child",
              style: CompactStyle(width: .points(40), height: .points(40)),
              visual: NodeVisual(
                background: Color(red: 0, green: 1, blue: 0, alpha: 1),
                allowsHitTesting: true,
                contentShapeRect: true
              )
            )
          ]
        ),
      ]
    )

    await session.commit(root: root, viewport: SIMD2(160, 120), at: 0.0)
    // Pre-render hit test falls straight through overlay 20 and child 21 to background 10.
    #expect(await pipeline.pick(at: SIMD2(35, 35)).hits.map(\.nodeID) == [10, 1])

    let stats = try await pipeline.renderFrame(at: 0.0)
    // Root + background 10 + overlay 20 + child 21 all painted visually (4 instances).
    #expect(stats.instanceCount == 4)
    let fb = await pipeline.framebuffer()
    #expect(fb.pixel(x: 35, y: 35).g > 240)
    #expect(fb.pixel(x: 75, y: 75).r > 240)

    // Pick at both child 21 and overlay 20 falls through to background 10 -> root 1.
    let pickChildArea = await pipeline.pick(at: SIMD2(35, 35))
    #expect(pickChildArea.hits.map(\.nodeID) == [10, 1])
    let pickOverlayArea = await pipeline.pick(at: SIMD2(75, 75))
    #expect(pickOverlayArea.hits.map(\.nodeID) == [10, 1])
  }

  @Test("NodeVisual.contentShapeRect makes transparent and zero-opacity containers pickable")
  func contentShapeRectMakesTransparentContainersPickable() async throws {
    let session = await AppSession.start(width: 200, height: 120, clearColor: .black)
    let pipeline = await session.pipeline

    await session.commit(root: Self.makeContentShapeScene(), viewport: SIMD2(200, 120), at: 0.0)
    #expect(await pipeline.pick(at: SIMD2(30, 30)).nodeID == 10)
    #expect(await pipeline.pick(at: SIMD2(95, 30)).nodeID == 1)
    #expect(await pipeline.pick(at: SIMD2(150, 30)).hits.map(\.nodeID) == [31, 30, 1])

    let stats = try await pipeline.renderFrame(at: 0.0)
    // Only root emitted 1 GPU instance; clear and zero-opacity containers emitted 0 instances.
    #expect(stats.instanceCount == 1)

    let clearPick = await pipeline.pick(at: SIMD2(30, 30))
    #expect(clearPick.nodeID == 10)
    #expect(clearPick.rect == LayoutRect(x: 10, y: 10, width: 50, height: 50))
    #expect(clearPick.instanceIndices == 1..<1)

    // Zero-opacity node without contentShapeRect is skipped, falling through to root.
    #expect(await pipeline.pick(at: SIMD2(95, 30)).nodeID == 1)

    // Zero-opacity node + child with contentShapeRect are pickable at their exact rects.
    let zeroOpacityChildPick = await pipeline.pick(at: SIMD2(150, 30))
    #expect(zeroOpacityChildPick.hits.map(\.nodeID) == [31, 30, 1])
    #expect(zeroOpacityChildPick.rect == LayoutRect(x: 140, y: 20, width: 20, height: 20))
    let zeroOpacityParentPick = await pipeline.pick(at: SIMD2(170, 50))
    #expect(zeroOpacityParentPick.hits.map(\.nodeID) == [30, 1])
  }

  @Test("Pre-render @AppActor and post-render @RenderActor agree on opacity * liveOpacity hits")
  func liveOpacityPreAndPostRenderHitParity() async throws {
    let session = await AppSession.start(width: 240, height: 80, clearColor: .black)
    let pipeline = await session.pipeline

    let root = Self.makeLiveOpacityParityScene()
    await session.commit(root: root, viewport: SIMD2(240, 80), at: 0.0)

    // Pre-render (@AppActor commit.hitEntries) must match post-render (@RenderActor) exactly:
    // - node 10: opacity 0.0 * Live(1.0) == 0.0 -> falls through to root 1
    // - node 20: opacity 0.5 * Live(0.0) == 0.0 -> falls through to root 1
    // - node 30: opacity 1.0 * Live(.nan) (sanitized to 0.0) == 0.0 -> falls through to root 1
    // - node 40: mutated opacity .nan (sanitized to 1.0) * Live(0.5) == 0.5 -> pickable
    let pre10 = await pipeline.pick(at: SIMD2(25, 25)).hits.map(\.nodeID)
    let pre20 = await pipeline.pick(at: SIMD2(85, 25)).hits.map(\.nodeID)
    let pre30 = await pipeline.pick(at: SIMD2(145, 25)).hits.map(\.nodeID)
    let pre40 = await pipeline.pick(at: SIMD2(205, 25)).hits.map(\.nodeID)
    #expect(pre10 == [1])
    #expect(pre20 == [1])
    #expect(pre30 == [1])
    #expect(pre40 == [40, 1])

    let stats = try await pipeline.renderFrame(at: 0.0)
    // Only root 1 and node 40 emit GPU instances; nodes 10, 20, and 30 all resolve to 0 opacity.
    #expect(stats.instanceCount == 2)
    #expect(await pipeline.pick(at: SIMD2(25, 25)).hits.map(\.nodeID) == pre10)
    #expect(await pipeline.pick(at: SIMD2(85, 25)).hits.map(\.nodeID) == pre20)
    #expect(await pipeline.pick(at: SIMD2(145, 25)).hits.map(\.nodeID) == pre30)
    #expect(await pipeline.pick(at: SIMD2(205, 25)).hits.map(\.nodeID) == pre40)
  }

  private static func makeLiveOpacityParityScene() -> NodeDescriptor {
    var nanVisual = NodeVisual(
      background: Color(red: 0, green: 1, blue: 0, alpha: 1),
      live: .init(opacity: Live<Float>(0.5))
    )
    nanVisual.opacity = .nan
    return NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(240), height: .points(80)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 10,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 10, left: 10),
            width: .points(40), height: .points(40)
          ),
          visual: NodeVisual(
            background: Color(red: 1, green: 0, blue: 0, alpha: 1),
            opacity: 0.0,
            live: .init(opacity: Live<Float>(1.0))
          )
        ),
        NodeDescriptor(
          id: 20,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 10, left: 70),
            width: .points(40), height: .points(40)
          ),
          visual: NodeVisual(
            background: Color(red: 1, green: 0, blue: 0, alpha: 1),
            opacity: 0.5,
            live: .init(opacity: Live<Float>(0.0))
          )
        ),
        NodeDescriptor(
          id: 30,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 10, left: 130),
            width: .points(40), height: .points(40)
          ),
          visual: NodeVisual(
            background: Color(red: 1, green: 0, blue: 0, alpha: 1),
            opacity: 1.0,
            live: .init(opacity: Live<Float>(.nan))
          )
        ),
        NodeDescriptor(
          id: 40,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 10, left: 190),
            width: .points(40), height: .points(40)
          ),
          visual: nanVisual
        ),
      ]
    )
  }

  private static func makeHiddenScene(hidden: Bool) -> NodeDescriptor {
    NodeDescriptor(
      id: 1,
      style: CompactStyle(direction: .row, width: .points(200), height: .points(100)),
      visual: NodeVisual(background: .clear),
      children: [
        NodeDescriptor(
          id: 10,
          key: "hidden-box",
          style: CompactStyle(width: .points(80), height: .points(60)),
          visual: NodeVisual(
            background: Color(red: 1, green: 0, blue: 0, alpha: 1),
            isVisuallyHidden: hidden,
            contentShapeRect: true
          ),
          children: [
            NodeDescriptor(
              id: 11,
              key: "hidden-child",
              style: CompactStyle(width: .points(30), height: .points(30)),
              visual: NodeVisual(
                background: Color(red: 0, green: 1, blue: 0, alpha: 1),
                contentShapeRect: true
              )
            )
          ]
        ),
        NodeDescriptor(
          id: 20,
          key: "following-sibling",
          style: CompactStyle(width: .points(60), height: .points(60)),
          visual: NodeVisual(background: Color(red: 0, green: 0, blue: 1, alpha: 1))
        ),
      ]
    )
  }

  private static func makeContentShapeScene() -> NodeDescriptor {
    NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(200), height: .points(120)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 10,
          key: "clear-hit-target",
          role: "view",
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 10, left: 10),
            width: .points(50),
            height: .points(50)
          ),
          visual: NodeVisual(background: .clear, contentShapeRect: true)
        ),
        NodeDescriptor(
          id: 20,
          key: "zero-opacity-no-shape",
          role: "view",
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 10, left: 70),
            width: .points(50),
            height: .points(50)
          ),
          visual: NodeVisual(
            background: Color(red: 1, green: 0, blue: 0, alpha: 1),
            opacity: 0.0,
            contentShapeRect: false
          )
        ),
        NodeDescriptor(
          id: 30,
          key: "zero-opacity-with-shape",
          role: "view",
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 10, left: 130),
            width: .points(50),
            height: .points(50)
          ),
          visual: NodeVisual(background: .clear, opacity: 0.0, contentShapeRect: true),
          children: [
            NodeDescriptor(
              id: 31,
              key: "zero-opacity-child-with-shape",
              role: "view",
              style: CompactStyle(
                position: .absolute,
                insets: PositionInsets(top: 10, left: 10),
                width: .points(20),
                height: .points(20)
              ),
              visual: NodeVisual(background: .clear, contentShapeRect: true)
            )
          ]
        ),
      ]
    )
  }
}
