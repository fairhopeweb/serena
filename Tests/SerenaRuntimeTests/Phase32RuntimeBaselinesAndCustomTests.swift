import SerenaCore
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@Suite("Phase 32 — AppSession Real Baselines, CustomLayoutSolver, & Selection Highlights")
struct Phase32RuntimeBaselinesAndCustomTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("AppSession measures real text baselines for Flex AlignItems.firstBaseline & .lastBaseline")
  @AppActor
  func appSessionRealTextBaselines() async throws {
    let session = await AppSession.start(width: 300, height: 120, preferNativeWebGPU: false)
    let small = NodeDescriptor(
      id: 2,
      text: ("Small", TextStyle(fontFamily: "Inter", fontSize: 12, color: .white))
    )
    let large = NodeDescriptor(
      id: 3,
      text: ("Large", TextStyle(fontFamily: "Inter", fontSize: 28, color: .white))
    )
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(
        display: .flex,
        direction: .row,
        alignItems: .firstBaseline,
        columnGap: 8
      ),
      children: [small, large]
    )

    _ = await session.commit(root: root, viewport: SIMD2(300, 120), at: 0.0)
    let rSmall = try #require(session.lastLayoutRect(for: 2))
    let rLarge = try #require(session.lastLayoutRect(for: 3))
    let fbSmall = try #require(session.firstBaseline(for: 2))
    let fbLarge = try #require(session.firstBaseline(for: 3))

    #expect(rSmall.y > rLarge.y + 5.0)
    #expect(abs((rSmall.y + fbSmall) - (rLarge.y + fbLarge)) < 0.5)
  }

  @Test("CustomLayoutBox invokes DisplayMode.custom solver and hides unmarked candidates cleanly")
  @AppActor
  func customLayoutBoxAndHiddenChildrenZeroPixels() async throws {
    let session = await AppSession.start(
      width: 200, height: 80, clearColor: .black, preferNativeWebGPU: false
    )
    let hiddenChild = NodeDescriptor(
      id: 2,
      style: CompactStyle(width: .points(80), height: .points(40)),
      visual: NodeVisual(background: .red)
    )
    let visibleChild = NodeDescriptor(
      id: 3,
      style: CompactStyle(width: .points(60), height: .points(30)),
      visual: NodeVisual(background: .green)
    )
    let customBox = CustomLayoutBox(cacheKey: 42) { containerID, availW, availH, driver in
      guard let c0 = driver.childID(at: 0), let c1 = driver.childID(at: 1) else { return .zero }
      let m = driver.measureChild(c1, availableWidth: availW, availableHeight: availH)
      if driver.isPerformingLayout {
        AppSession.markCustomChildHidden(c0, in: containerID)
        driver.placeChild(c1, x: 10, y: 10, width: m.size.x, height: m.size.y)
      }
      return LeafMeasurement(size: SIMD2(m.size.x + 10, m.size.y + 10))
    }
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(display: .custom),
      customLayout: customBox,
      children: [hiddenChild, visibleChild]
    )

    _ = await session.commit(root: root, viewport: SIMD2(200, 80), at: 0.0)
    _ = try await session.pipeline.renderFrame(at: 0.0, readback: true)
    #expect(session.isCustomChildHidden(2))
    #expect(!session.isCustomChildHidden(3))
    #expect(session.lastLayoutRect(for: 2) == nil)
    let visRect = try #require(session.lastLayoutRect(for: 3))
    #expect(abs(visRect.x - 10) < 0.5 && abs(visRect.y - 10) < 0.5)

    let fb = await session.pipeline.framebuffer()
    let pxGreen = fb.pixel(x: 30, y: 20)
    #expect(pxGreen.g > 150 && pxGreen.r < 60)
    let pxOutside = fb.pixel(x: 2, y: 2)
    #expect(pxOutside.r < 30 && pxOutside.g < 30)
  }

  @Test(
    "Read-only selection highlights render behind text in SerenaRef with zero GPUInstance change")
  @AppActor
  func selectionHighlightRenderingInSerenaRef() async throws {
    let session = await AppSession.start(
      width: 240, height: 80, clearColor: .black, preferNativeWebGPU: false
    )
    let textNode = NodeDescriptor(
      id: 2,
      text: ("Highlight Me", TextStyle(fontFamily: "Inter", fontSize: 18, color: .white))
    )
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(display: .flex, direction: .column, padding: .all(10)),
      children: [textNode]
    )

    _ = session.setReadOnlySelectionHighlights([
      2: (range: 0..<9, color: Color.srgb(red: 0.1, green: 0.3, blue: 0.9, alpha: 0.5))
    ])
    _ = await session.commit(root: root, viewport: SIMD2(240, 80), at: 0.0)
    _ = try await session.pipeline.renderFrame(at: 0.0, readback: true)

    let rect = try #require(session.lastLayoutRect(for: 2))
    let fb = await session.pipeline.framebuffer()
    var bluePixels = 0
    for y in Int(rect.y)..<Int(rect.y + rect.height) {
      for x in Int(rect.x)..<Int(rect.x + rect.width) {
        let px = fb.pixel(x: x, y: y)
        if Int(px.b) > 60 && Int(px.b) > Int(px.r) + 30 {
          bluePixels += 1
        }
      }
    }
    #expect(bluePixels > 60)
  }

  @Test("Unmounting a hidden custom child frees its LayoutNodeID cleanly without ABA hiding")
  @AppActor
  func unmountedHiddenCustomChildDoesNotCauseLayoutIDABAHiding() async throws {
    let session = await AppSession.start(
      width: 240, height: 120, clearColor: .black, preferNativeWebGPU: false
    )
    let pipeline = session.pipeline

    let dormantID = NodeID(rawValue: 900)
    let hiddenID = NodeID(rawValue: 901)
    let keptID = NodeID(rawValue: 902)
    let reusedID = NodeID(rawValue: 903)

    let solver = CustomLayoutBox(cacheKey: 0xD04A_0001) { cid, availW, availH, driver in
      guard let c0 = driver.childID(at: 0) else { return .zero }
      let m0 = driver.measureChild(c0, availableWidth: availW, availableHeight: availH)
      if driver.isPerformingLayout {
        driver.placeChild(c0, x: 0, y: 0, width: m0.size.x, height: m0.size.y)
        if driver.childCount > 1, let c1 = driver.childID(at: 1) {
          AppSession.markCustomChildHidden(c1, in: cid)
        }
      }
      return m0
    }

    var keptStyle = CompactStyle()
    keptStyle.width = .points(40)
    keptStyle.height = .points(20)
    var hiddenStyle = CompactStyle()
    hiddenStyle.width = .points(60)
    hiddenStyle.height = .points(20)
    var containerStyle = CompactStyle()
    containerStyle.display = .custom
    containerStyle.width = .points(100)
    containerStyle.height = .points(40)
    var rootStyle = CompactStyle()
    rootStyle.display = .flex
    rootStyle.direction = .column
    rootStyle.width = .points(240)
    rootStyle.height = .points(120)

    let keptNode = NodeDescriptor(id: keptID, style: keptStyle, visual: .empty)
    let hiddenNode = NodeDescriptor(id: hiddenID, style: hiddenStyle, visual: .empty)
    let custom1 = NodeDescriptor(
      id: dormantID, style: containerStyle, visual: .empty,
      customLayout: solver, children: [keptNode, hiddenNode]
    )
    let root1 = NodeDescriptor(
      id: NodeID(rawValue: 999), style: rootStyle, visual: .empty, children: [custom1]
    )
    let c1 = session.buildCommit(root: root1, viewport: SIMD2(240, 120), scale: 1.0, at: 0.0)
    await pipeline.apply(c1)
    #expect(session.isCustomChildHidden(hiddenID) == true)

    let custom2 = NodeDescriptor(
      id: dormantID, style: containerStyle, visual: .empty,
      customLayout: solver, children: [keptNode]
    )
    let visibleSibling = NodeDescriptor(
      id: reusedID,
      style: hiddenStyle,
      visual: NodeVisual(background: .srgb(red: 0.1, green: 0.9, blue: 0.2))
    )
    let root2 = NodeDescriptor(
      id: NodeID(rawValue: 999), style: rootStyle, visual: .empty,
      children: [custom2, visibleSibling]
    )
    let c2 = session.buildCommit(root: root2, viewport: SIMD2(240, 120), scale: 1.0, at: 0.016)
    await pipeline.apply(c2)
    _ = try await pipeline.renderFrame(at: 0.016)

    #expect(session.isCustomChildHidden(reusedID) == false)
    let rect = try #require(session.lastLayoutRect(for: reusedID))
    #expect(rect.width > 50 && rect.height > 15)
    let fb = await pipeline.framebuffer()
    let px = fb.pixel(x: Int(rect.x + rect.width * 0.5), y: Int(rect.y + rect.height * 0.5))
    #expect(Int(px.g) > 180)
  }

  @Test("Blocker 1b: hiddenCustomEpoch invalidates CollectSubtreeCache even when root rect matches")
  @AppActor
  func hiddenCustomEpochInvalidatesCollectCacheWithIdenticalRootRect() async throws {
    let session = await AppSession.start(
      width: 200, height: 80, clearColor: .black, preferNativeWebGPU: false
    )
    let pipeline = session.pipeline
    let cachedRootID = NodeID(rawValue: 950)
    let redID = NodeID(rawValue: 951)
    let blueID = NodeID(rawValue: 952)

    final class SelectorFlag {
      var pickBlue = false
    }
    let flag = SelectorFlag()
    let solver = CustomLayoutBox(cacheKey: 0) { cid, availW, availH, driver in
      guard let c0 = driver.childID(at: 0), let c1 = driver.childID(at: 1) else { return .zero }
      let chosen = flag.pickBlue ? c1 : c0
      let hidden = flag.pickBlue ? c0 : c1
      let m = driver.measureChild(chosen, availableWidth: availW, availableHeight: availH)
      if driver.isPerformingLayout {
        driver.placeChild(chosen, x: 0, y: 0, width: m.size.x, height: m.size.y)
        AppSession.markCustomChildHidden(hidden, in: cid)
      }
      return m
    }

    var childStyle = CompactStyle()
    childStyle.width = .points(120)
    childStyle.height = .points(30)
    var customStyle = CompactStyle()
    customStyle.display = .custom
    customStyle.width = .points(120)
    customStyle.height = .points(30)

    let red = NodeDescriptor(
      id: redID, style: childStyle,
      visual: NodeVisual(background: .srgb(red: 0.9, green: 0.1, blue: 0.1))
    )
    let blue = NodeDescriptor(
      id: blueID, style: childStyle,
      visual: NodeVisual(background: .srgb(red: 0.1, green: 0.2, blue: 0.95))
    )
    var cachedSubtree = NodeDescriptor(
      id: cachedRootID, style: customStyle, visual: .empty,
      customLayout: solver, children: [red, blue]
    )
    cachedSubtree.cacheToken = 777

    var rootStyle = CompactStyle()
    rootStyle.display = .flex
    rootStyle.direction = .column
    rootStyle.width = .points(200)
    rootStyle.height = .points(80)
    let root = NodeDescriptor(
      id: NodeID(rawValue: 949), style: rootStyle, visual: .empty, children: [cachedSubtree]
    )

    let c1 = session.buildCommit(root: root, viewport: SIMD2(200, 80), scale: 1.0, at: 0.0)
    await pipeline.apply(c1)
    _ = try await pipeline.renderFrame(at: 0.0)
    let rect1 = try #require(session.lastLayoutRect(for: cachedRootID))
    #expect(session.lastLayoutRect(for: redID) != nil)
    #expect(session.lastLayoutRect(for: blueID) == nil)

    // Flip winner to Blue while keeping identical cacheToken (777), root absRect, & inheritedClip.
    flag.pickBlue = true
    let c2 = session.buildCommit(root: root, viewport: SIMD2(200, 80), scale: 1.0, at: 0.02)
    await pipeline.apply(c2)
    _ = try await pipeline.renderFrame(at: 0.02)
    let rect2 = try #require(session.lastLayoutRect(for: cachedRootID))
    #expect(rect2 == rect1)
    #expect(session.lastLayoutRect(for: redID) == nil)
    #expect(session.lastLayoutRect(for: blueID) != nil)
    let pick = await pipeline.pick(at: SIMD2(30, 15))
    #expect(pick.hits.contains { $0.nodeID == blueID })
    #expect(!pick.hits.contains { $0.nodeID == redID })
    let fb = await pipeline.framebuffer()
    let px = fb.pixel(x: 30, y: 15)
    #expect(Int(px.b) > 180 && Int(px.r) < 80)
  }
}
