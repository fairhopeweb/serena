import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@Suite("Phase 11 Wave A Blocker Regression Tests")
struct SerenaRuntimePhase11RegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Paint order draws border over Canvas primitives and text over both on GPU and Ref")
  func canvasBorderAndTextPaintOrderMatchesRef() async throws {
    let textStyle = TextStyle(fontSize: 18, color: .white)
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(80)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            padding: .all(10),
            insets: PositionInsets(top: 10, left: 10),
            width: .points(100),
            height: .points(60)
          ),
          visual: NodeVisual(
            background: Color(red: 0, green: 0, blue: 1, alpha: 1),
            borderColor: Color(red: 1, green: 0, blue: 0, alpha: 1),
            borderWidth: 6,
            clipToBounds: true,
            content: .init(
              canvasPrimitives: [
                .rect(
                  origin: .zero,
                  size: SIMD2(100, 60),
                  fill: Color(red: 0, green: 1, blue: 0, alpha: 1)
                )
              ]
            )
          ),
          text: ("HI", textStyle)
        )
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root,
      width: 120,
      height: 80,
      clearColor: .black
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)

    // Node sits at [10..110, 10..70] with 6pt red border: border edge at (12, 40) must be red!
    MediaTestHelpers.expectDominantRed(gpuFB.pixel(x: 12, y: 40))
    // Interior away from text (90, 58) must show green canvas over blue background!
    MediaTestHelpers.expectDominantGreen(gpuFB.pixel(x: 90, y: 58))
    // Text region [20..60, 20..44] must have bright white glyph pixels painted over canvas!
    var whiteCount = 0
    for y in 18..<48 {
      for x in 18..<64 {
        let px = gpuFB.pixel(x: x, y: y)
        if px.r > 220 && px.g > 220 && px.b > 220 {
          whiteCount += 1
        }
      }
    }
    #expect(whiteCount > 15)
  }

  @Test("Leaf Canvas with opacity < 1 isolates multi-primitive group opacity with zero bleed")
  func leafCanvasGroupOpacityIsolationAndSinglePrimitiveFastPath() async throws {
    let overlappingLeaf = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(100), height: .points(80)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 10, left: 10),
            width: .points(80),
            height: .points(60)
          ),
          visual: NodeVisual(
            opacity: 0.5,
            content: .init(
              canvasPrimitives: [
                .rect(
                  origin: .zero,
                  size: SIMD2(60, 60),
                  fill: Color(red: 0, green: 0, blue: 1, alpha: 1)
                ),
                .rect(
                  origin: SIMD2(20, 0),
                  size: SIMD2(60, 60),
                  fill: Color(red: 1, green: 0, blue: 0, alpha: 1)
                ),
              ]
            )
          )
        )
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: overlappingLeaf,
      width: 100,
      height: 80,
      clearColor: .black
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)

    // Overlap region [30..70, 10..70]: opaque red occludes blue inside the isolated layer,
    // so compositing at opacity 0.5 over black must have zero blue bleed-through!
    let overlap = gpuFB.pixel(x: 50, y: 40)
    #expect(overlap.r > 150 && overlap.g < 5 && overlap.b < 5)

    // Single-primitive leaf with opacity < 1 remains layer-free (0 layer passes).
    let singleLeaf = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(80), height: .points(80)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(40), height: .points(40)),
          visual: NodeVisual(
            opacity: 0.5,
            content: .init(
              canvasPrimitives: [
                .rect(
                  origin: .zero,
                  size: SIMD2(40, 40),
                  fill: Color(red: 1, green: 0, blue: 0, alpha: 1)
                )
              ]
            )
          )
        )
      ]
    )
    let session = await AppSession.start(width: 80, height: 80, clearColor: .black)
    let pipeline = await session.pipeline
    await session.commit(root: singleLeaf, viewport: SIMD2(80, 80), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)
    #expect(await pipeline.lastFramePlan.layerPlan.scopes.filter(\.disposition.isRender).isEmpty)
  }

  @Test("GPUInstance.line & .triangle reject non-finite/overflow inputs as zero-draw instances")
  func gpuInstanceLineAndTriangleSanitizeInvalidInputs() {
    let huge = Float.greatestFiniteMagnitude
    let badLines: [GPUInstance] = [
      .line(from: SIMD2(.nan, 0), to: SIMD2(10, 10), width: 4, color: .white),
      .line(from: SIMD2(0, 0), to: SIMD2(.infinity, 10), width: 4, color: .white),
      .line(from: SIMD2(-huge, 0), to: SIMD2(huge, 0), width: 4, color: .white),
      .line(from: SIMD2(0, 0), to: SIMD2(10, 10), width: 0, color: .white),
      .line(from: SIMD2(0, 0), to: SIMD2(10, 10), width: -3, color: .white),
      .line(from: SIMD2(0, 0), to: SIMD2(10, 10), width: .nan, color: .white),
    ]
    for inst in badLines {
      #expect(inst.rect == .zero)
      #expect(inst.radii == .zero)
      #expect(inst.fill == .zero)
      #expect(inst.uv == .zero)
      #expect(inst.params.x == 0.0)
      #expect(inst.params.y == PrimitiveKind.segment.shaderValue)
    }

    let badTriangles: [GPUInstance] = [
      .triangle(p0: SIMD2(.nan, 0), p1: SIMD2(10, 0), p2: SIMD2(5, 10), fill: .white),
      .triangle(p0: SIMD2(0, 0), p1: SIMD2(.infinity, 0), p2: SIMD2(5, 10), fill: .white),
      .triangle(p0: SIMD2(0, 0), p1: SIMD2(10, 0), p2: SIMD2(5, -.infinity), fill: .white),
      .triangle(p0: SIMD2(-huge, 0), p1: SIMD2(huge, 0), p2: SIMD2(0, 10), fill: .white),
    ]
    for inst in badTriangles {
      #expect(inst.rect == .zero)
      #expect(inst.radii == .zero)
      #expect(inst.fill == .zero)
      #expect(inst.uv == .zero)
      #expect(inst.params.x == 0.0)
      #expect(inst.params.y == PrimitiveKind.triangle.shaderValue)
    }
  }

  @Test("Nested scroll sticky pinning, non-finite mutated StickyPinSpec, & display: .none diff")
  func nestedStickyPinInvalidSpecAndDisplayNoneDiff() async throws {
    let session = await AppSession.start(width: 160, height: 140, clearColor: .black)
    let pipeline = await session.pipeline

    await session.commit(root: Self.makeNestedStickyTree(), viewport: SIMD2(160, 140), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)

    // Scroll outer container by 20pt (inner moves from y=40 to y=20) and inner container by 50pt.
    await pipeline.scroll(nodeID: 10, delta: SIMD2(0, 20))
    await pipeline.scroll(nodeID: 20, delta: SIMD2(0, 50))
    _ = try await pipeline.renderFrame(at: 1.0 / 120.0)
    #expect(await session.commitCount == 1)

    // Inner sticky header (id 21) pins at live inner container top y=20 (height=24 -> y=20..44).
    let innerPick = await pipeline.pick(at: SIMD2(80, 30))
    #expect(innerPick.nodeID == 21)
    #expect(abs((innerPick.rect?.y ?? -999) - 20.0) < 0.1)
    MediaTestHelpers.expectDominantRed(await pipeline.framebuffer().pixel(x: 80, y: 30))

    // AppSession.applyScrollSnap forwarding helper animates smoothly to clamped target.
    await session.applyScrollSnap(for: 20, targetOffset: SIMD2(0, 10))
    for step in 1...60 {
      _ = try await pipeline.renderFrame(at: 0.02 + Double(step) / 60.0)
    }
    #expect(abs((await session.scrollGeometry(for: 20)?.contentOffset.y ?? -1) - 10.0) < 0.1)

    // Mutated non-finite StickyPinSpec must act as a no-op (no jump to 0).
    var badPin = StickyPinSpec(scrollContainerID: 10, pinTop: 0, minContentY: 0, maxContentY: 160)
    badPin.pinTop = .nan
    let badTree = Self.makeInvalidStickyAndToggleTree(pin: badPin, hideChild: false)
    await session.commit(root: badTree, viewport: SIMD2(160, 140), at: 2.0)
    await session.setScrollOffset(for: 10, offset: SIMD2(0, 40), animated: false)
    _ = try await pipeline.renderFrame(at: 2.016)
    // Header at layout y=50, scrolled by 40 -> unpinned y=10 (no-op for NaN StickyPinSpec).
    let unpinnedPick = await pipeline.pick(at: SIMD2(80, 20))
    #expect(unpinnedPick.nodeID == 50)
    #expect(abs((unpinnedPick.rect?.y ?? -999) - 10.0) < 0.1)

    // Toggling display: .none on an existing node emits no spurious mount/unmount in diff!
    let hiddenTree = Self.makeInvalidStickyAndToggleTree(pin: badPin, hideChild: true)
    await session.commit(root: hiddenTree, viewport: SIMD2(160, 140), at: 2.032)
    #expect(await session.lastLifecycleDiff == CommitLifecycleDiff(mounted: [], unmounted: []))
    await session.commit(root: badTree, viewport: SIMD2(160, 140), at: 2.048)
    #expect(await session.lastLifecycleDiff == CommitLifecycleDiff(mounted: [], unmounted: []))
  }

  private static func makeNestedStickyTree() -> NodeDescriptor {
    let innerHeader = NodeDescriptor(
      id: 21,
      style: CompactStyle(width: .points(160), height: .points(24), flexShrink: 0),
      visual: NodeVisual(
        background: Color(red: 1, green: 0, blue: 0, alpha: 1),
        layer: .init(
          zIndex: 10,
          stickyPin: StickyPinSpec(
            scrollContainerID: 20,
            pinTop: 0,
            minContentY: 0,
            maxContentY: 180
          )
        )
      )
    )
    let innerBody = NodeDescriptor(
      id: 22,
      style: CompactStyle(width: .points(160), height: .points(216), flexShrink: 0),
      visual: NodeVisual(background: Color(red: 0, green: 1, blue: 0, alpha: 1))
    )
    let innerScroller = NodeDescriptor(
      id: 20,
      style: CompactStyle(
        direction: .column,
        width: .points(160),
        height: .points(100),
        flexShrink: 0
      ),
      visual: NodeVisual(background: .black, clipToBounds: true),
      scrollEnabled: true,
      scrollAxisLock: .vertical,
      children: [innerHeader, innerBody]
    )
    let outerSpacer = NodeDescriptor(
      id: 11,
      style: CompactStyle(width: .points(160), height: .points(40), flexShrink: 0),
      visual: NodeVisual(background: Color(red: 0, green: 0, blue: 1, alpha: 1))
    )
    let outerFooter = NodeDescriptor(
      id: 12,
      style: CompactStyle(width: .points(160), height: .points(160), flexShrink: 0),
      visual: NodeVisual(background: Color(red: 0.2, green: 0.2, blue: 0.2, alpha: 1))
    )
    return NodeDescriptor(
      id: 10,
      style: CompactStyle(direction: .column, width: .points(160), height: .points(140)),
      visual: NodeVisual(background: .black, clipToBounds: true),
      scrollEnabled: true,
      scrollAxisLock: .vertical,
      children: [outerSpacer, innerScroller, outerFooter]
    )
  }

  private static func makeInvalidStickyAndToggleTree(
    pin: StickyPinSpec,
    hideChild: Bool
  ) -> NodeDescriptor {
    NodeDescriptor(
      id: 10,
      style: CompactStyle(direction: .column, width: .points(160), height: .points(140)),
      visual: NodeVisual(background: .black, clipToBounds: true),
      scrollEnabled: true,
      scrollAxisLock: .vertical,
      children: [
        NodeDescriptor(
          id: 49,
          style: CompactStyle(width: .points(160), height: .points(50), flexShrink: 0),
          visual: NodeVisual(background: Color(red: 0, green: 0, blue: 1, alpha: 1))
        ),
        NodeDescriptor(
          id: 50,
          style: CompactStyle(
            display: hideChild ? .none : .flex,
            width: .points(160),
            height: .points(30),
            flexShrink: 0
          ),
          visual: NodeVisual(
            background: Color(red: 1, green: 0, blue: 0, alpha: 1),
            layer: .init(zIndex: 10, stickyPin: pin)
          )
        ),
        NodeDescriptor(
          id: 51,
          style: CompactStyle(width: .points(160), height: .points(180), flexShrink: 0),
          visual: NodeVisual(background: Color(red: 0, green: 1, blue: 0, alpha: 1))
        ),
      ]
    )
  }
}
