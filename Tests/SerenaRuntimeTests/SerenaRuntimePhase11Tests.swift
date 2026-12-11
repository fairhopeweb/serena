import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import Testing

@Suite("Phase 11 Wave A Canvas Primitives & zIndex")
struct SerenaRuntimePhase11CanvasAndZIndexTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("CanvasPrimitive .rect/.circle/.capsule/.line/.triangle match SerenaRef on GPU")
  func canvasPrimitivesRenderAndMatchRef() async throws {
    let primitives: [CanvasPrimitive] = [
      .rect(
        origin: SIMD2(10, 10),
        size: SIMD2(40, 30),
        fill: Color(red: 1, green: 0, blue: 0, alpha: 1),
        borderColor: .white,
        borderWidth: 2,
        cornerRadii: SIMD4(6, 2, 10, 4)
      ),
      .circle(
        center: SIMD2(85, 25),
        radius: 15,
        fill: Color(red: 0, green: 1, blue: 0, alpha: 1),
        borderColor: Color(red: 1, green: 1, blue: 0, alpha: 1),
        borderWidth: 2
      ),
      .capsule(
        origin: SIMD2(115, 12),
        size: SIMD2(54, 26),
        fill: Color(red: 0, green: 0, blue: 1, alpha: 1),
        borderColor: .white,
        borderWidth: 1.5
      ),
      .line(
        from: SIMD2(16, 66),
        to: SIMD2(96, 84),
        width: 5,
        color: Color(red: 1, green: 0.5, blue: 0, alpha: 1)
      ),
      .triangle(
        p0: SIMD2(120, 90),
        p1: SIMD2(150, 52),
        p2: SIMD2(180, 90),
        fill: Color(red: 0.8, green: 0.2, blue: 0.9, alpha: 1)
      ),
    ]

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(200), height: .points(110)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 5, left: 5),
            width: .points(190),
            height: .points(100)
          ),
          visual: NodeVisual(clipToBounds: true, content: .init(canvasPrimitives: primitives))
        )
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root,
      width: 200,
      height: 110,
      clearColor: .black
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)

    // Node origin is (5, 5), so inspect centers offset by (+5, +5).
    #expect(gpuFB.pixel(x: 35, y: 30).r > 230)
    #expect(gpuFB.pixel(x: 90, y: 30).g > 230)
    #expect(gpuFB.pixel(x: 147, y: 30).b > 230)
    let linePx = gpuFB.pixel(x: 61, y: 80)
    #expect(linePx.r > 200 && linePx.g > 120)
    let triPx = gpuFB.pixel(x: 155, y: 80)
    #expect(triPx.r > 180 && triPx.b > 180)
  }

  @Test("CanvasPrimitive sanitizes non-finite & negative inputs and obeys opacity & clip")
  func canvasPrimitivesSanitizeInvalidInputsAndClip() async throws {
    let primitives: [CanvasPrimitive] = [
      .rect(origin: SIMD2(.nan, 10), size: SIMD2(20, 20), fill: .white),
      .rect(origin: SIMD2(10, 10), size: SIMD2(-15, 20), fill: .white),
      .rect(origin: SIMD2(10, 10), size: SIMD2(.infinity, 20), fill: .white),
      .circle(center: SIMD2(30, 30), radius: -10, fill: .white),
      .circle(center: SIMD2(.nan, 30), radius: 10, fill: .white),
      .capsule(origin: SIMD2(10, 10), size: SIMD2(20, 0), fill: .white),
      .line(from: SIMD2(0, 0), to: SIMD2(40, 40), width: -3, color: .white),
      .line(from: SIMD2(.infinity, 0), to: SIMD2(40, 40), width: 4, color: .white),
      .triangle(p0: SIMD2(0, 0), p1: SIMD2(10, 10), p2: SIMD2(20, 20), fill: .white),
      .triangle(p0: SIMD2(.nan, 0), p1: SIMD2(10, 0), p2: SIMD2(10, 10), fill: .white),
      .rect(
        origin: SIMD2(5, 5),
        size: SIMD2(80, 40),
        fill: Color(red: 1, green: 0, blue: 0, alpha: 1),
        borderColor: .white,
        borderWidth: -5,
        cornerRadii: SIMD4(.nan, .infinity, 0, 0)
      ),
    ]

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(80)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 10, left: 10),
            width: .points(50),
            height: .points(50)
          ),
          visual: NodeVisual(
            opacity: 0.5,
            clipToBounds: true,
            content: .init(canvasPrimitives: primitives)
          )
        )
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root,
      width: 120,
      height: 80,
      scale: 2.0,
      clearColor: .black
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)

    // Inside clipped node at 2x: node covers px [20..120, 20..120], rect covers [30..190, 30..110].
    let inside = gpuFB.pixel(x: 60, y: 60)
    #expect(inside.r > 120 && inside.r < 235 && inside.g < 10 && inside.b < 10)
    // Outside node clip (x = 130px = 65pt > 60pt): must remain black!
    let clipped = gpuFB.pixel(x: 130, y: 60)
    #expect(clipped.r == 0 && clipped.g == 0 && clipped.b == 0)
  }

  @Test("Stable zIndex ordering paints higher zIndex on top, wins pick(at:), and preserves ties")
  func stableZIndexOrderingAndHitTesting() async throws {
    let session = await AppSession.start(width: 140, height: 100, clearColor: .black)
    let pipeline = await session.pipeline

    var nanVisual = NodeVisual(
      background: Color(red: 0, green: 0, blue: 1, alpha: 1),
      layer: .init(zIndex: .nan)
    )
    #expect(nanVisual.zIndex == 0.0)
    nanVisual.zIndex = .infinity
    #expect(nanVisual.zIndex == 0.0)

    await session.commit(root: Self.makeZIndexTestTree(), viewport: SIMD2(140, 100), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)

    let fb = await pipeline.framebuffer()
    // Overlap of 10 (z=10 red), 11 (z=0 green), 14 (z=-1 cyan) at (35, 35)
    MediaTestHelpers.expectDominantRed(fb.pixel(x: 35, y: 35))
    let pickOverlap = await pipeline.pick(at: SIMD2(35, 35))
    #expect(pickOverlap.hits.map(\.nodeID) == [10, 11, 14, 1])

    // Overlap of tie siblings 12 & 13 (both z=5) at (105, 35): 13 wins by tree order
    MediaTestHelpers.expectDominantBlue(fb.pixel(x: 105, y: 35))
    let pickTie = await pipeline.pick(at: SIMD2(105, 35))
    #expect(pickTie.hits.map(\.nodeID) == [13, 12, 1])
  }

  private static func makeZIndexTestTree() -> NodeDescriptor {
    func box(
      _ id: NodeID,
      _ key: String,
      origin: SIMD2<Float>,
      size: Float,
      color: Color,
      zIndex: Float
    ) -> NodeDescriptor {
      NodeDescriptor(
        id: id,
        key: key,
        style: CompactStyle(
          position: .absolute,
          insets: PositionInsets(top: origin.y, left: origin.x),
          width: .points(size),
          height: .points(size)
        ),
        visual: NodeVisual(background: color, layer: .init(zIndex: zIndex))
      )
    }

    let red = Color(red: 1, green: 0, blue: 0, alpha: 1)
    let green = Color(red: 0, green: 1, blue: 0, alpha: 1)
    let yellow = Color(red: 1, green: 1, blue: 0, alpha: 1)
    let blue = Color(red: 0, green: 0, blue: 1, alpha: 1)
    let cyan = Color(red: 0, green: 1, blue: 1, alpha: 1)

    return NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(140), height: .points(100)),
      visual: NodeVisual(background: .black),
      children: [
        box(10, "front-red", origin: SIMD2(10, 10), size: 50, color: red, zIndex: 10),
        box(11, "mid-green", origin: SIMD2(20, 20), size: 50, color: green, zIndex: 0),
        box(12, "tie-first", origin: SIMD2(80, 10), size: 40, color: yellow, zIndex: 5),
        box(13, "tie-second", origin: SIMD2(90, 20), size: 40, color: blue, zIndex: 5),
        box(14, "back-cyan", origin: SIMD2(20, 20), size: 50, color: cyan, zIndex: -1),
      ]
    )
  }
}

@Suite("Phase 11 Wave A Sticky Headers, ScrollGeometry, & Lifecycle Diff")
struct SerenaRuntimePhase11ScrollAndLifecycleTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("120 Hz GPU sticky header pins, pushes out, and updates pick(at:) with 0 @AppActor commits")
  func gpuStickyHeaderPinsAndPushesOutZeroAppCommits() async throws {
    let session = await AppSession.start(width: 160, height: 140, clearColor: .black)
    let pipeline = await session.pipeline

    let scroller = Self.makeStickySectionTree()
    await session.commit(root: scroller, viewport: SIMD2(160, 140), at: 0.0)
    #expect(await session.commitCount == 1)

    _ = try await pipeline.renderFrame(at: 0.0)
    // Container sits at y=20..120 (h=100); Section A is contentY [0..160], header h=30, pinTop=0.
    // At scroll=0: header sits at viewport y=20..50.
    MediaTestHelpers.expectDominantRed(await pipeline.framebuffer().pixel(x: 80, y: 35))
    #expect(await pipeline.pick(at: SIMD2(80, 35)).nodeID == 201)

    // Scroll 5 frames strictly on @RenderActor with ZERO @AppActor commits!
    let deltas: [Double] = [30, 30, 40, 30, 15]
    let expectedHeaderTops: [Float] = [20, 20, 20, 20, 5]
    for (step, delta) in deltas.enumerated() {
      await pipeline.scroll(nodeID: 10, delta: SIMD2(0, delta))
      _ = try await pipeline.renderFrame(at: Double(step + 1) / 120.0)
      #expect(await session.commitCount == 1)

      let pickTop = await pipeline.pick(at: SIMD2(80, 25))
      #expect(pickTop.nodeID == 201)
      let headerHit = pickTop.hits.first { $0.nodeID == 200 }
      #expect(headerHit != nil)
      if let rect = headerHit?.rect {
        #expect(abs(rect.y - expectedHeaderTops[step]) < 0.1)
      }
      MediaTestHelpers.expectDominantRed(await pipeline.framebuffer().pixel(x: 80, y: 25))
    }

    // At cumulative scroll=145: header occupies viewport y=5..35 (clipped to 20..35).
    // Pixel at y=25 is red (header), pixel at y=40 is blue (Section B header/content arriving!).
    MediaTestHelpers.expectDominantBlue(await pipeline.framebuffer().pixel(x: 80, y: 40))

    // Scroll past Section A (scroll=170): Section A header pushed completely out (y=-20..10 < 20),
    // Section B sticky header (id 300, contentY [160..320]) is now pinned at y=20..50!
    await pipeline.scroll(nodeID: 10, delta: SIMD2(0, 25))
    _ = try await pipeline.renderFrame(at: 6.0 / 120.0)
    #expect(await session.commitCount == 1)
    let sectionBPick = await pipeline.pick(at: SIMD2(80, 35))
    #expect(sectionBPick.nodeID == 300)
    #expect(abs((sectionBPick.rect?.y ?? -999) - 20.0) < 0.1)
    MediaTestHelpers.expectDominantBlue(await pipeline.framebuffer().pixel(x: 80, y: 35))
  }

  @Test(
    "scrollGeometry, allScrollGeometries, setScrollOffset clamping/animation, & applyScrollSnap")
  func scrollGeometryAndProgrammaticScrollControl() async throws {
    let session = await AppSession.start(width: 120, height: 100, clearColor: .black)
    let pipeline = await session.pipeline

    let rows = (0..<6).map { idx in
      NodeDescriptor(
        id: NodeID(UInt64(100 + idx)),
        style: CompactStyle(width: .points(120), height: .points(50), flexShrink: 0),
        visual: NodeVisual(
          background: Color(
            red: idx.isMultiple(of: 2) ? 1 : 0,
            green: idx.isMultiple(of: 2) ? 0 : 1,
            blue: 0,
            alpha: 1
          )
        )
      )
    }
    let scroller = NodeDescriptor(
      id: 1,
      style: CompactStyle(direction: .column, width: .points(120), height: .points(100)),
      visual: NodeVisual(background: .black, clipToBounds: true),
      scrollEnabled: true,
      scrollAxisLock: .vertical,
      children: rows
    )

    await session.commit(root: scroller, viewport: SIMD2(120, 100), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)

    let initialGeom = await session.scrollGeometry(for: 1)
    #expect(initialGeom?.contentOffset == .zero)
    #expect(initialGeom?.contentSize == SIMD2(120, 300))
    #expect(initialGeom?.containerSize == SIMD2(120, 100))
    #expect(initialGeom?.visibleRect == LayoutRect(x: 0, y: 0, width: 120, height: 100))
    #expect(await session.scrollGeometry(for: 999) == nil)
    #expect(await session.allScrollGeometries()[1] == initialGeom)

    // Launch a fling, then cancel it with immediate setScrollOffset clamping > maxScroll (200).
    await pipeline.fling(nodeID: 1, velocity: SIMD2(0, 800))
    await session.setScrollOffset(for: 1, offset: SIMD2(50, 999), animated: false)
    let clampedMax = await pipeline.scrollGeometry(for: 1)
    #expect(clampedMax?.contentOffset == SIMD2(0, 200))
    #expect(clampedMax?.visibleRect == LayoutRect(x: 0, y: 200, width: 120, height: 100))

    // Stepping frames must NOT drift from cancelled fling velocity!
    _ = try await pipeline.renderFrame(at: 0.05)
    _ = try await pipeline.renderFrame(at: 0.10)
    #expect(await pipeline.scrollGeometry(for: 1)?.contentOffset == SIMD2(0, 200))

    // Negative and NaN offsets clamp cleanly to 0.
    await session.setScrollOffset(for: 1, offset: SIMD2(.nan, -40), animated: false)
    #expect(await pipeline.scrollGeometry(for: 1)?.contentOffset == .zero)

    // Animated programmatic scroll advances smoothly across frames and settles at exact target.
    await session.setScrollOffset(for: 1, offset: SIMD2(0, 150), animated: true)
    #expect(await pipeline.hasActiveAnimations)
    var sawIntermediate = false
    for step in 1...120 {
      _ = try await pipeline.renderFrame(at: 0.10 + Double(step) / 60.0)
      let y = await pipeline.scrollGeometry(for: 1)?.contentOffset.y ?? 0
      if y > 10 && y < 140 {
        sawIntermediate = true
      }
    }
    #expect(sawIntermediate)
    #expect(abs((await pipeline.scrollGeometry(for: 1)?.contentOffset.y ?? 0) - 150) < 0.1)
    #expect(await pipeline.hasActiveAnimations == false)

    // applyScrollSnap glides cleanly to clamped target offset.
    await pipeline.applyScrollSnap(for: 1, targetOffset: SIMD2(0, 50))
    #expect(await pipeline.hasActiveAnimations)
    for step in 1...120 {
      _ = try await pipeline.renderFrame(at: 2.10 + Double(step) / 60.0)
    }
    #expect(abs((await pipeline.scrollGeometry(for: 1)?.contentOffset.y ?? 0) - 50) < 0.1)
    #expect(await pipeline.hasActiveAnimations == false)
  }

  @Test("CommitLifecycleDiff tracks deterministic mounted/unmounted transitions across commits")
  func commitLifecycleDiffTracksExactTransitions() async {
    let session = await AppSession.start(width: 200, height: 200, clearColor: .black)
    #expect(await session.lastLifecycleDiff == CommitLifecycleDiff(mounted: [], unmounted: []))

    func leaf(_ id: NodeID) -> NodeDescriptor {
      NodeDescriptor(id: id, style: CompactStyle(width: .points(20), height: .points(20)))
    }

    // 1. Initial mount: pre-order [1, 50, 12, 30, 7]
    let tree1 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(200), height: .points(200)),
      children: [
        NodeDescriptor(id: 50, children: [leaf(12)]),
        NodeDescriptor(id: 30, children: [leaf(7)]),
      ]
    )
    await session.commit(root: tree1, viewport: SIMD2(200, 200), at: 0.0)
    #expect(
      await session.lastLifecycleDiff
        == CommitLifecycleDiff(mounted: [1, 50, 12, 30, 7], unmounted: [])
    )

    // 2. Partial update with identical node IDs -> empty diff
    await session.commit(root: tree1, viewport: SIMD2(200, 200), at: 0.016)
    #expect(await session.lastLifecycleDiff == CommitLifecycleDiff(mounted: [], unmounted: []))

    // 3. Node swap: drop 50->[12] & 7, mount 90->[40, 2]
    let tree2 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(200), height: .points(200)),
      children: [
        NodeDescriptor(id: 30),
        NodeDescriptor(id: 90, children: [leaf(40), leaf(2)]),
      ]
    )
    await session.commit(root: tree2, viewport: SIMD2(200, 200), at: 0.032)
    #expect(
      await session.lastLifecycleDiff
        == CommitLifecycleDiff(mounted: [90, 40, 2], unmounted: [7, 12, 50])
    )

    // 4. Unmount all children -> sorted ascending by rawValue
    let tree3 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(200), height: .points(200))
    )
    await session.commit(root: tree3, viewport: SIMD2(200, 200), at: 0.048)
    #expect(
      await session.lastLifecycleDiff
        == CommitLifecycleDiff(mounted: [], unmounted: [2, 30, 40, 90])
    )

    // 5. Re-mount previously unmounted IDs in deterministic pre-order
    let tree4 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(200), height: .points(200)),
      children: [leaf(50), leaf(12)]
    )
    await session.commit(root: tree4, viewport: SIMD2(200, 200), at: 0.064)
    #expect(
      await session.lastLifecycleDiff == CommitLifecycleDiff(mounted: [50, 12], unmounted: [])
    )
  }

  private static func makeStickySectionTree() -> NodeDescriptor {
    let headerA = NodeDescriptor(
      id: 200,
      key: "header-a",
      style: CompactStyle(width: .points(160), height: .points(30), flexShrink: 0),
      visual: NodeVisual(
        background: Color(red: 1, green: 0, blue: 0, alpha: 1),
        layer: .init(
          zIndex: 10,
          stickyPin: StickyPinSpec(
            scrollContainerID: 10,
            pinTop: 0,
            minContentY: 0,
            maxContentY: 160
          )
        )
      ),
      children: [
        NodeDescriptor(
          id: 201,
          key: "header-a-badge",
          style: CompactStyle(width: .points(160), height: .points(30)),
          visual: NodeVisual(background: Color(red: 1, green: 0, blue: 0, alpha: 1))
        )
      ]
    )
    let sectionABody = NodeDescriptor(
      id: 202,
      key: "body-a",
      style: CompactStyle(width: .points(160), height: .points(130), flexShrink: 0),
      visual: NodeVisual(background: Color(red: 0, green: 1, blue: 0, alpha: 1))
    )
    let headerB = NodeDescriptor(
      id: 300,
      key: "header-b",
      style: CompactStyle(width: .points(160), height: .points(30), flexShrink: 0),
      visual: NodeVisual(
        background: Color(red: 0, green: 0, blue: 1, alpha: 1),
        layer: .init(
          zIndex: 10,
          stickyPin: StickyPinSpec(
            scrollContainerID: 10,
            pinTop: 0,
            minContentY: 160,
            maxContentY: 320
          )
        )
      )
    )
    let sectionBBody = NodeDescriptor(
      id: 301,
      key: "body-b",
      style: CompactStyle(width: .points(160), height: .points(130), flexShrink: 0),
      visual: NodeVisual(background: Color(red: 1, green: 1, blue: 0, alpha: 1))
    )
    let scroller = NodeDescriptor(
      id: 10,
      key: "scroller",
      style: CompactStyle(
        direction: .column,
        position: .absolute,
        insets: PositionInsets(top: 20, left: 0),
        width: .points(160),
        height: .points(100)
      ),
      visual: NodeVisual(background: .black, clipToBounds: true),
      scrollEnabled: true,
      scrollAxisLock: .vertical,
      children: [headerA, sectionABody, headerB, sectionBBody]
    )
    return NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(160), height: .points(140)),
      visual: NodeVisual(background: .black),
      children: [scroller]
    )
  }
}
