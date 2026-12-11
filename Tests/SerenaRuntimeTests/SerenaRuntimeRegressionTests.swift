import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@Suite("Phase 2 SerenaRuntime Regression Suite")
struct SerenaRuntimeRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Steady-state frames skip redraw (skippedRedraw == true, damageRectCount == 0)")
  func steadyStateFramesSkipRedraw() async throws {
    let session = await AppSession.start(width: 160, height: 100, clearColor: .black)
    let pipeline = await session.pipeline

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(160), height: .points(100)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 10, left: 10),
            width: .points(40),
            height: .points(40)
          ),
          visual: NodeVisual(background: Color(red: 1, green: 0, blue: 0, alpha: 1))
        )
      ]
    )

    await session.commit(root: root, viewport: SIMD2(160, 100), at: 0.0)
    let f1 = try await pipeline.renderFrame(at: 0.0)
    #expect(f1.wasWholeRedraw)
    #expect(await pipeline.lastFramePlan.skippedRedraw == false)

    // Advancing timestamp with no active changes must skip redraw cleanly.
    let f2 = try await pipeline.renderFrame(at: 1.0 / 60.0)
    #expect(!f2.wasWholeRedraw)
    #expect(f2.damageRectCount == 0)
    #expect(await pipeline.lastFramePlan.skippedRedraw)
  }

  @Test("Duplicate NodeIDs in AppSession and cyclic childIDs in RenderPipeline are handled safely")
  func duplicateAndCyclicNodeIDs() async throws {
    let session = await AppSession.start(width: 120, height: 80, clearColor: .black)
    let pipeline = await session.pipeline

    let duplicateTree = NodeDescriptor(
      id: 1,
      style: CompactStyle(direction: .row, width: .points(120), height: .points(80)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(40), height: .points(40)),
          visual: NodeVisual(background: .white),
          children: [
            NodeDescriptor(
              id: 3,
              style: CompactStyle(width: .points(20), height: .points(20)),
              visual: NodeVisual(background: Color(red: 1, green: 0, blue: 0, alpha: 1))
            )
          ]
        ),
        // Duplicate sibling colliding with id 2 and descendant id 3:
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(40), height: .points(40)),
          visual: NodeVisual(background: Color(red: 0, green: 1, blue: 0, alpha: 1))
        ),
        NodeDescriptor(
          id: 3,
          style: CompactStyle(width: .points(40), height: .points(40)),
          visual: NodeVisual(background: Color(red: 0, green: 0, blue: 1, alpha: 1))
        ),
      ]
    )

    await session.commit(root: duplicateTree, viewport: SIMD2(120, 80), at: 0.0)
    #expect(await session.liveLayoutNodeCount == 3)
    #expect(await session.snapshot()?.children.count == 1)
    let stats = try await pipeline.renderFrame(at: 0.0)
    #expect(stats.instanceCount == 3)

    // Defense-in-depth: cyclic SceneCommit fed directly to RenderPipeline terminates cleanly.
    let prov = SourceProvenance()
    let rect = LayoutRect(x: 0, y: 0, width: 40, height: 40)
    let cyclicCommit = SceneCommit(
      commitID: 99,
      timestamp: 0.1,
      viewport: SIMD2(120, 80),
      targets: [
        SceneTargetNode(id: 1, rect: rect, fill: .white),
        SceneTargetNode(id: 2, rect: rect, fill: .white),
      ],
      nodes: [
        PresentedNodePayload(
          nodeID: 1, parentID: nil, childIDs: [2], key: nil, role: "view", label: nil,
          layoutRect: rect, contentInsetOrigin: .zero, visual: NodeVisual(background: .white),
          textInstances: [], scrollSpec: nil, provenance: prov
        ),
        PresentedNodePayload(
          nodeID: 2, parentID: 1, childIDs: [1, 2], key: nil, role: "view", label: nil,
          layoutRect: rect, contentInsetOrigin: .zero, visual: NodeVisual(background: .white),
          textInstances: [], scrollSpec: nil, provenance: prov
        ),
      ]
    )
    await pipeline.apply(cyclicCommit)
    let cyclicStats = try await pipeline.renderFrame(at: 0.1)
    #expect(cyclicStats.instanceCount == 2)
  }

  @Test("Viewport, scale, timestamp sanitization and fractional pixel dimensions")
  func sanitizationAndFractionalPixels() async throws {
    let session = await AppSession.start(width: 100, height: 50, clearColor: .black)
    let pipeline = await session.pipeline

    let box = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(100), height: .points(50)),
      visual: NodeVisual(background: Color(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    )

    // Non-finite / out-of-range viewport, scale, and timestamp must not crash or trap.
    let badCommit = await session.buildCommit(
      root: box,
      viewport: SIMD2(.nan, -50),
      scale: -3.0,
      at: .nan
    )
    #expect(badCommit.viewport == .zero)
    #expect(badCommit.scale == 1.0)
    #expect(badCommit.timestamp == 0.0)
    await pipeline.apply(badCommit)
    _ = try await pipeline.renderFrame(at: .infinity)
    #expect(await pipeline.framebuffer().width == 0)

    // Huge finite viewport clamps cleanly without Int overflow trap.
    await session.commit(
      root: box, viewport: SIMD2(1e20, 1e20), scale: 100.0, at: 0.1
    )
    #expect(await pipeline.framebuffer().width <= 8_192)
    #expect(await pipeline.framebuffer().height <= 8_192)

    // Fractional viewport (100.4 x 50.7) floors consistently to 100 x 50 across commits.
    await session.commit(root: box, viewport: SIMD2(100.4, 50.7), scale: 1.0, at: 0.2)
    let f1 = try await pipeline.renderFrame(at: 0.2)
    #expect(f1.wasWholeRedraw)
    #expect(await pipeline.framebuffer().width == 100)
    #expect(await pipeline.framebuffer().height == 50)

    await session.commit(root: box, viewport: SIMD2(100.4, 50.7), scale: 1.0, at: 0.3)
    let f2 = try await pipeline.renderFrame(at: 0.3)
    #expect(!f2.wasWholeRedraw)
    #expect(await pipeline.lastFramePlan.skippedRedraw)
  }

  @Test("Exiting parent retains children without duplicate painting and cleans up on settle")
  func exitingParentRetainsChildrenSinglePaint() async throws {
    let session = await AppSession.start(width: 120, height: 120, clearColor: .black)
    let pipeline = await session.pipeline

    let exitFade = Transition(
      opacity: 0.0,
      enterCurve: .linear(duration: 0.2),
      exitCurve: .linear(duration: 0.2)
    )
    let childWithNoTransition = NodeDescriptor(
      id: 3,
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: 10, left: 10),
        width: .points(40),
        height: .points(40)
      ),
      visual: NodeVisual(background: Color(red: 0, green: 1, blue: 0, alpha: 1))
    )
    let childWithTransition = NodeDescriptor(
      id: 4,
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: 10, left: 55),
        width: .points(20),
        height: .points(20)
      ),
      visual: NodeVisual(background: Color(red: 0, green: 0, blue: 1, alpha: 1)),
      transition: exitFade
    )
    let card = NodeDescriptor(
      id: 2,
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: 10, left: 10),
        width: .points(90),
        height: .points(80)
      ),
      visual: NodeVisual(background: Color(red: 0.3, green: 0.1, blue: 0.1, alpha: 1)),
      transition: exitFade,
      children: [childWithNoTransition, childWithTransition]
    )
    let withCard = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(120)),
      visual: NodeVisual(background: .black),
      children: [card]
    )
    let withoutCard = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(120)),
      visual: NodeVisual(background: .black)
    )

    await session.commit(root: withCard, viewport: SIMD2(120, 120), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)
    #expect(await pipeline.framebuffer().pixel(x: 35, y: 35).g > 240)

    // Remove card at t = 0.05; at t = 0.15 (50% exit), child 3 (transition: nil) MUST still be
    // visibly rendered inside card's fade group, and child 4 (transition: fade) painted ONCE!
    await session.commit(root: withoutCard, viewport: SIMD2(120, 120), at: 0.05)
    let mid = try await pipeline.renderFrame(at: 0.15)
    // Exact instances: root(1) + layerBegin(1) + card(1) + child3(1) + child4(1) + layerEnd(1) = 6
    #expect(mid.instanceCount == 6)
    let midGreen = await pipeline.framebuffer().pixel(x: 35, y: 35).g
    #expect(midGreen > 80 && midGreen < 235)

    // After settling (t = 0.50), card and both children disappear cleanly.
    let end = try await pipeline.renderFrame(at: 0.50)
    #expect(end.instanceCount == 1)
    #expect(await pipeline.framebuffer().pixel(x: 35, y: 35).g == 0)
  }

  @Test("backdropBlur blurs scene behind isolated layer and blur sigma animates smoothly")
  func backdropBlurAndAnimatedBlur() async throws {
    let session = await AppSession.start(width: 100, height: 80, clearColor: .black)
    let pipeline = await session.pipeline

    // Red left half (0..<50) and blue right half (50..<100) behind a frosted isolated card.
    let glassScene = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(100), height: .points(80)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 0, left: 0),
            width: .points(50), height: .points(80)
          ),
          visual: NodeVisual(background: Color(red: 1, green: 0, blue: 0, alpha: 1))
        ),
        NodeDescriptor(
          id: 3,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 0, left: 50),
            width: .points(50), height: .points(80)
          ),
          visual: NodeVisual(background: Color(red: 0, green: 0, blue: 1, alpha: 1))
        ),
        NodeDescriptor(
          id: 4,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 10, left: 20),
            width: .points(60), height: .points(60)
          ),
          visual: NodeVisual(
            background: Color(red: 0.05, green: 0.05, blue: 0.05, alpha: 0.1),
            layerIsolation: true,
            layer: .init(backdropBlurSigma: 6)
          )
        ),
      ]
    )

    await session.commit(root: glassScene, viewport: SIMD2(100, 80), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)
    let seamPx = await pipeline.framebuffer().pixel(x: 49, y: 40)
    // Blurred red+blue seam must contain strong contributions from BOTH red and blue!
    #expect(seamPx.r > 80 && seamPx.b > 80)

    // Animated layerBlurSigma: 0 -> 10 over 0.2s linear tween must evaluate ~5 at midpoint.
    func blurTree(sigma: Float) -> NodeDescriptor {
      NodeDescriptor(
        id: 10,
        style: CompactStyle(width: .points(100), height: .points(80)),
        visual: NodeVisual(background: .black),
        children: [
          NodeDescriptor(
            id: 11,
            style: CompactStyle(
              position: .absolute, insets: PositionInsets(top: 10, left: 10),
              width: .points(40), height: .points(40)
            ),
            visual: NodeVisual(background: .white, layer: .init(blurSigma: sigma)),
            motion: .linear(duration: 0.2)
          )
        ]
      )
    }

    await session.commit(root: blurTree(sigma: 0), viewport: SIMD2(100, 80), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)
    await session.commit(root: blurTree(sigma: 10), viewport: SIMD2(100, 80), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.1)
    let midBlur = await pipeline.presentedNode(for: 11)?.blur ?? -1
    #expect(midBlur > 4.0 && midBlur < 6.0)
    let passBlur =
      await pipeline.lastFramePlan.layerPlan.scopes.first(where: \.disposition.isRender)?.blurSigma
      ?? -1
    #expect(passBlur > 4.0 && passBlur < 6.0)
  }
}
