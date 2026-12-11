import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@Suite("Phase 2 SerenaRuntime Picking, Layout, Scroll & Presence")
struct SerenaRuntimeInteractionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("pick(at:) returns exact top-to-bottom hit stack, GPUInstance range, and #fileID:#line")
  func pickReturnsTopToBottomStackWithProvenance() async throws {
    let session = await AppSession.start(width: 200, height: 160, clearColor: .black)
    let pipeline = await session.pipeline

    let buttonLine: UInt = #line + 1
    let button = NodeDescriptor(
      id: 30,
      key: "primary-button",
      role: "button",
      label: "Submit",
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: 10, left: 10),
        width: .points(80),
        height: .points(36)
      ),
      visual: NodeVisual(background: Color.srgb(red: 0.2, green: 0.4, blue: 0.9))
    )
    let panelLine: UInt = #line + 1
    let panel = NodeDescriptor(
      id: 20,
      key: "panel",
      role: "region",
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: 20, left: 20),
        width: .points(140),
        height: .points(100)
      ),
      visual: NodeVisual(background: Color.srgb(red: 0.15, green: 0.15, blue: 0.2)),
      children: [button]
    )
    let root = NodeDescriptor(
      id: 10,
      key: "root",
      role: "window",
      style: CompactStyle(width: .points(200), height: .points(160)),
      visual: NodeVisual(background: .black),
      children: [panel]
    )

    await session.commit(root: root, viewport: SIMD2(200, 160), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)

    let insideButton = await pipeline.pick(at: SIMD2(50, 45))
    #expect(insideButton.hits.map(\.nodeID) == [30, 20, 10])
    #expect(insideButton.nodeID == 30)
    #expect(insideButton.key == "primary-button")
    #expect(insideButton.topHit?.role == "button")
    #expect(insideButton.topHit?.label == "Submit")
    #expect(insideButton.provenance?.fileID.contains("SerenaRuntimeInteractionTests.swift") == true)
    #expect(insideButton.provenance?.line == UInt32(buttonLine))
    #expect(insideButton.instanceIndices == 2..<3)
    #expect(insideButton.rect == LayoutRect(x: 30, y: 30, width: 80, height: 36))

    #expect(insideButton.hits[1].provenance.line == UInt32(panelLine))
    #expect(insideButton.hits[1].instanceIndices == 1..<2)

    let insidePanelOnly = await pipeline.pick(at: SIMD2(140, 100))
    #expect(insidePanelOnly.hits.map(\.nodeID) == [20, 10])

    let outside = await pipeline.pick(at: SIMD2(250, 250))
    #expect(outside.isEmpty)
  }

  @Test("explainLayout(for:) returns accurate LayoutExplanation from @AppActor")
  func appSessionExplainLayout() async {
    let session = await AppSession.start(width: 300, height: 100, clearColor: .black)

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(
        direction: .row,
        gap: 10,
        width: .points(300),
        height: .points(100)
      ),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(60), height: .points(40))
        ),
        NodeDescriptor(
          id: 3,
          style: CompactStyle(width: .points(40), height: .points(40), flexGrow: 1)
        ),
        NodeDescriptor(
          id: 4,
          style: CompactStyle(
            width: .points(80),
            height: .points(40),
            maxWidth: .points(50)
          )
        ),
        NodeDescriptor(
          id: 5,
          text: ("Leaf", TextStyle(fontSize: 16, color: .white))
        ),
      ]
    )

    await session.commit(root: root, viewport: SIMD2(300, 100), at: 0.0)

    let growExplain = await session.explainLayout(for: 3)
    #expect(growExplain != nil)
    if let growExplain {
      #expect(growExplain.flexDelta > 0)
      #expect(growExplain.reason.contains("grew"))
    }

    let clampExplain = await session.explainLayout(for: 4)
    #expect(clampExplain?.clampedByMinMax == true)
    #expect(clampExplain?.finalRect.width == 50)
    #expect(clampExplain?.reason.contains("clamped") == true)

    let leafExplain = await session.explainLayout(for: 5)
    #expect(leafExplain != nil)
    if let leafExplain {
      #expect(leafExplain.intrinsicSize.x > 0)
      #expect(leafExplain.reason.contains("measured leaf"))
    }

    #expect(await session.explainLayout(for: 999) == nil)
  }

  @Test("ScrollPhysics scrolling shifts rendered child pixels, clips overflow, and updates hits")
  func scrollPhysicsShiftsRenderedPixelsAndHits() async throws {
    let session = await AppSession.start(width: 120, height: 100, clearColor: .black)
    let pipeline = await session.pipeline

    let colors: [Color] = [
      Color(red: 1, green: 0, blue: 0, alpha: 1),
      Color(red: 0, green: 1, blue: 0, alpha: 1),
      Color(red: 0, green: 0, blue: 1, alpha: 1),
      Color(red: 1, green: 1, blue: 0, alpha: 1),
    ]
    let rows = colors.enumerated().map { index, color in
      NodeDescriptor(
        id: NodeID(UInt64(100 + index)),
        key: "row-\(index)",
        role: "row",
        style: CompactStyle(width: .points(120), height: .points(50), flexShrink: 0),
        visual: NodeVisual(background: color)
      )
    }
    let scroller = NodeDescriptor(
      id: 1,
      key: "scroller",
      role: "scrollview",
      style: CompactStyle(direction: .column, width: .points(120), height: .points(100)),
      visual: NodeVisual(background: .black, clipToBounds: true),
      scrollEnabled: true,
      scrollAxisLock: .vertical,
      children: rows
    )

    await session.commit(root: scroller, viewport: SIMD2(120, 100), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)

    let fb0 = await pipeline.framebuffer()
    #expect(fb0.pixel(x: 60, y: 25).r > 240)
    #expect(fb0.pixel(x: 60, y: 75).g > 240)
    #expect(await pipeline.pick(at: SIMD2(60, 25)).nodeID == 100)
    #expect(await pipeline.pick(at: SIMD2(60, 75)).nodeID == 101)

    await pipeline.scroll(nodeID: 1, delta: SIMD2(0, 50))
    _ = try await pipeline.renderFrame(at: 0.016)

    #expect(await pipeline.scrollOffset(for: 1) == SIMD2(0, 50))
    let fb1 = await pipeline.framebuffer()
    #expect(fb1.pixel(x: 60, y: 25).g > 240)
    #expect(fb1.pixel(x: 60, y: 75).b > 240)
    #expect(await pipeline.pick(at: SIMD2(60, 25)).nodeID == 101)
    #expect(await pipeline.pick(at: SIMD2(60, 75)).nodeID == 102)

    await pipeline.fling(nodeID: 1, velocity: SIMD2(0, 400))
    for step in 2...40 {
      _ = try await pipeline.renderFrame(at: Double(step) * 0.016)
    }
    let offsetAfterFling = await pipeline.scrollOffset(for: 1) ?? .zero
    #expect(offsetAfterFling.y > 70)
  }

  @Test("Exiting node stays visible during fade-out and disappears cleanly after settling")
  func exitingNodeFadesOutAndUnmountsCleanly() async throws {
    let session = await AppSession.start(width: 120, height: 120, clearColor: .black)
    let pipeline = await session.pipeline

    let badge = NodeDescriptor(
      id: 99,
      key: "badge",
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: 20, left: 20),
        width: .points(80),
        height: .points(80)
      ),
      visual: NodeVisual(background: Color(red: 1, green: 0, blue: 0, alpha: 1)),
      transition: Transition(
        opacity: 0.0,
        enterCurve: .easeOut(duration: 0.2),
        exitCurve: .linear(duration: 0.2)
      )
    )
    let withBadge = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(120)),
      visual: NodeVisual(background: .black),
      children: [badge]
    )
    let withoutBadge = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(120)),
      visual: NodeVisual(background: .black)
    )

    await session.commit(root: withBadge, viewport: SIMD2(120, 120), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)
    #expect(await pipeline.presencePhase(for: 99) == .present)
    #expect(await pipeline.framebuffer().pixel(x: 60, y: 60).r > 240)

    await session.commit(root: withoutBadge, viewport: SIMD2(120, 120), at: 0.05)
    let midStats = try await pipeline.renderFrame(at: 0.15)
    #expect(await pipeline.presencePhase(for: 99) == .exiting)
    #expect(await pipeline.exitingMotionNodeCount == 1)
    #expect(midStats.activeAnimations > 0)
    let midRed = await pipeline.framebuffer().pixel(x: 60, y: 60).r
    #expect(midRed > 80 && midRed < 235)

    let endStats = try await pipeline.renderFrame(at: 0.50)
    #expect(await pipeline.presencePhase(for: 99) == nil)
    #expect(await pipeline.exitingMotionNodeCount == 0)
    #expect(endStats.activeAnimations == 0)
    #expect(await pipeline.framebuffer().pixel(x: 60, y: 60).r == 0)
  }
}
