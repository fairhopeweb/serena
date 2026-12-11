import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("Phase 25 Visual Runtime: Gradients, Transforms & HitTesting")
struct Phase25VisualRuntimeTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("NodeGradient .linear, .radialStops, .angular and edge cases match SerenaRef <= 2")
  func multiStopNodeGradientsParityAndEdgeCases() async throws {
    let root = Self.makeGradientTestTree()
    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root, width: 260, height: 160, clearColor: .black
    )
    let diff = PixelDiff.compare(gpuFB, refFB, channelTolerance: 2)
    #expect(diff.maxChannelDelta <= 2)

    // Hard step duplicate-stop gradient: left half pure red, right half pure blue.
    #expect(gpuFB.pixel(x: 18, y: 120).r > 230 && gpuFB.pixel(x: 18, y: 120).b < 20)
    #expect(gpuFB.pixel(x: 46, y: 120).b > 230 && gpuFB.pixel(x: 46, y: 120).r < 20)
  }

  @Test("Transformed NodeVisual renders without clipped corners and pick(at:) inverse hits")
  func transformedVisualParityAndInverseHitTesting() async throws {
    let root = Self.makeTransformedCardTree()
    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root, width: 220, height: 200, clearColor: .black
    )
    let diff = PixelDiff.compare(gpuFB, refFB, channelTolerance: 2)
    #expect(diff.maxChannelDelta <= 2)

    let session = await AppSession.start(width: 220, height: 200, clearColor: .black)
    await session.commit(root: root, viewport: SIMD2(220, 200), at: 0.0)
    let pipeline = await session.pipeline
    _ = try await pipeline.renderFrame(at: 0.0)

    // Card center (110, 90); badge center (132, 82) -> scaled (1.5, 0.75) + rot 45 -> (137.5, 109).
    let badgeHit = await pipeline.pick(at: SIMD2(137.5, 109.0))
    #expect(badgeHit.nodeID == 3)

    // Unrotated badge position (132, 82) maps into card interior outside badge.
    let oldBadgeSpot = await pipeline.pick(at: SIMD2(132.0, 82.0))
    #expect(oldBadgeSpot.nodeID == 2)

    // Far transformed right-bottom tip (150.3, 130.3) lies outside unrotated [70..150, 60..120].
    let extendedTip = await pipeline.pick(at: SIMD2(150.3, 130.3))
    #expect(extendedTip.nodeID == 2)
    #expect(gpuFB.pixel(x: 150, y: 130).r > 180)

    // Unrotated top-right corner (148, 62) rotated downward away -> hits root.
    let vacatedCorner = await pipeline.pick(at: SIMD2(148.0, 62.0))
    #expect(vacatedCorner.nodeID == 1)
    #expect(gpuFB.pixel(x: 148, y: 62).r == 0)
  }

  @Test("Nested transforms and clipped ancestors obey exact inverse-transform hit-testing")
  func nestedTransformsAndClippedAncestorHitTesting() async throws {
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(200), height: .points(200)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 20, left: 20),
            width: .points(100), height: .points(100)
          ),
          visual: NodeVisual(clipToBounds: true),
          children: [
            NodeDescriptor(
              id: 3,
              style: CompactStyle(
                position: .absolute, insets: PositionInsets(top: 10, left: 10),
                width: .points(80), height: .points(80)
              ),
              visual: NodeVisual(
                background: Color(red: 0.8, green: 0.2, blue: 0.2, alpha: 1.0),
                transform: .init(scale: SIMD2(2.0, 2.0), scaleAnchor: SIMD2(0.5, 0.5))
              ),
              children: [
                NodeDescriptor(
                  id: 4,
                  style: CompactStyle(
                    position: .absolute, insets: PositionInsets(top: 20, left: 20),
                    width: .points(40), height: .points(40)
                  ),
                  visual: NodeVisual(
                    background: Color(red: 0.2, green: 0.8, blue: 0.4, alpha: 1.0),
                    transform: .init(
                      rotationRadians: Float.pi * 0.5,
                      rotationAnchor: SIMD2(0.5, 0.5)
                    )
                  )
                )
              ]
            )
          ]
        )
      ]
    )

    let session = await AppSession.start(width: 200, height: 200, clearColor: .black)
    await session.commit(root: root, viewport: SIMD2(200, 200), at: 0.0)
    let pipeline = await session.pipeline
    _ = try await pipeline.renderFrame(at: 0.0)

    #expect(await pipeline.pick(at: SIMD2(70, 70)).nodeID == 4)
    #expect(await pipeline.pick(at: SIMD2(105, 70)).nodeID == 4)
    // Scaled node 3 extends to x=150, but clipped parent node 2 stops at x=120.
    #expect(await pipeline.pick(at: SIMD2(130, 70)).nodeID == 1)
  }

  @Test("Deep 100-level nested NodeDescriptor tree commits and renders without stack overflow")
  func deepNestedTreeCommitAndRenderWithoutStackOverflow() async throws {
    let depth = 100
    var current = NodeDescriptor(
      id: NodeID(UInt64(depth)),
      key: "deep-leaf",
      style: CompactStyle(width: .points(40), height: .points(30)),
      visual: NodeVisual(background: Color(red: 0.2, green: 0.85, blue: 0.4, alpha: 1.0))
    )
    for level in stride(from: depth - 1, through: 1, by: -1) {
      current = NodeDescriptor(
        id: NodeID(UInt64(level)),
        style: CompactStyle(width: .points(120), height: .points(80)),
        children: [current]
      )
    }

    let session = await AppSession.start(width: 120, height: 80, clearColor: .black)
    await session.commit(root: current, viewport: SIMD2(120, 80), at: 0.0)
    let liveCount = await session.liveLayoutNodeCount
    #expect(liveCount == depth)

    var cursor = await session.snapshot()
    var walkedDepth = 0
    while let node = cursor {
      walkedDepth += 1
      cursor = node.children.first
    }
    #expect(walkedDepth == depth)

    let pipeline = await session.pipeline
    _ = try await pipeline.renderFrame(at: 0.0)
    let pick = await pipeline.pick(at: SIMD2(20, 15))
    #expect(pick.nodeID == NodeID(UInt64(depth)))
    let fb = await pipeline.framebuffer()
    #expect(fb.pixel(x: 20, y: 15).g > 200)
  }
}

extension Phase25VisualRuntimeTests {
  private static func makeGradientTestTree() -> NodeDescriptor {
    let stops = [
      GradientStop(color: Color(red: 0.95, green: 0.15, blue: 0.2, alpha: 1.0), location: 0.0),
      GradientStop(color: Color(red: 1.0, green: 0.85, blue: 0.15, alpha: 1.0), location: 0.5),
      GradientStop(color: Color(red: 0.15, green: 0.45, blue: 0.98, alpha: 1.0), location: 1.0),
    ]
    let pureRed = Color(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0)
    let pureBlue = Color(red: 0.0, green: 0.0, blue: 1.0, alpha: 1.0)
    let dupStops = [
      GradientStop(color: pureRed, location: 0.0),
      GradientStop(color: pureRed, location: 0.5),
      GradientStop(color: pureBlue, location: 0.5),
      GradientStop(color: pureBlue, location: 1.0),
    ]
    return NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(260), height: .points(160)),
      visual: NodeVisual(background: .black),
      children: [
        makeGradientBox(
          id: 2, top: 8, left: 8, w: 74, h: 74, radius: 10,
          gradient: .linear(stops: stops, start: SIMD2(0, 0), end: SIMD2(1, 1))
        ),
        makeGradientBox(
          id: 3, top: 8, left: 92, w: 74, h: 74, radius: 10,
          gradient: .radialStops(
            stops: stops, center: SIMD2(0.35, 0.35), startRadius: 6, endRadius: 42
          )
        ),
        makeGradientBox(
          id: 4, top: 8, left: 176, w: 74, h: 74, radius: 37,
          gradient: .angular(
            stops: stops, center: SIMD2(0.5, 0.5), startAngle: 0, endAngle: 2.0 * Float.pi
          )
        ),
        makeGradientBox(
          id: 5, top: 92, left: 8, w: 48, h: 56, radius: 0,
          gradient: .linear(stops: dupStops, start: SIMD2(0, 0.5), end: SIMD2(1, 0.5))
        ),
        makeGradientBox(
          id: 6, top: 92, left: 64, w: 36, h: 56, radius: 0,
          gradient: .linear(stops: [], start: SIMD2(0, 0), end: SIMD2(1, 1))
        ),
        makeGradientBox(
          id: 7, top: 92, left: 108, w: 36, h: 56, radius: 0,
          gradient: .linear(stops: [stops[1]], start: SIMD2(0, 0), end: SIMD2(0, 0))
        ),
        makeGradientBox(
          id: 8, top: 92, left: 152, w: 44, h: 56, radius: 0,
          gradient: .radialStops(
            stops: stops, center: SIMD2(0.5, 0.5), startRadius: 15, endRadius: 10
          )
        ),
        makeGradientBox(
          id: 9, top: 92, left: 204, w: 44, h: 56, radius: 0,
          gradient: .angular(stops: stops, center: SIMD2(0.5, 0.5), startAngle: 1, endAngle: 1)
        ),
      ]
    )
  }

  private static func makeGradientBox(
    id: NodeID,
    top: Float,
    left: Float,
    w: Float,
    h: Float,
    radius: Float,
    gradient: NodeGradient
  ) -> NodeDescriptor {
    NodeDescriptor(
      id: id,
      style: CompactStyle(
        position: .absolute, insets: PositionInsets(top: top, left: left),
        width: .points(w), height: .points(h)
      ),
      visual: NodeVisual(cornerRadii: SIMD4(repeating: radius), content: .init(gradient: gradient))
    )
  }

  private static func makeTransformedCardTree() -> NodeDescriptor {
    NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(220), height: .points(200)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          key: "card",
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 60, left: 70),
            width: .points(80), height: .points(60)
          ),
          visual: NodeVisual(
            background: Color(red: 0.9, green: 0.25, blue: 0.2, alpha: 1.0),
            cornerRadii: SIMD4(repeating: 6),
            transform: .init(
              scale: SIMD2(1.5, 0.75),
              scaleAnchor: SIMD2(0.5, 0.5),
              rotationRadians: Float.pi * 0.25,
              rotationAnchor: SIMD2(0.5, 0.5)
            )
          ),
          children: [
            NodeDescriptor(
              id: 3,
              key: "badge",
              style: CompactStyle(
                position: .absolute, insets: PositionInsets(top: 10, left: 50),
                width: .points(24), height: .points(24)
              ),
              visual: NodeVisual(
                background: Color(red: 0.15, green: 0.9, blue: 0.8, alpha: 1.0)
              )
            )
          ]
        )
      ]
    )
  }
}

@Suite("Phase 25 Visual Runtime: Masks & Canvas Media")
struct Phase25MaskAndCanvasRuntimeTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("clipShapePrimitives and maskDescriptor match SerenaRef <= 2 and clamp hit bounds")
  func clipShapeAndMaskDescriptorParity() async throws {
    let root = Self.makeMaskedSceneTree()
    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root, width: 230, height: 130, clearColor: .black
    )
    let diff = PixelDiff.compare(gpuFB, refFB, channelTolerance: 2)
    #expect(diff.maxChannelDelta <= 2)

    #expect(gpuFB.pixel(x: 60, y: 65).r > 120)
    #expect(gpuFB.pixel(x: 14, y: 19).r == 0 && gpuFB.pixel(x: 14, y: 19).b == 0)
    #expect(gpuFB.pixel(x: 170, y: 65).g > 220)
    #expect(gpuFB.pixel(x: 125, y: 20).g == 0)

    let session = await AppSession.start(width: 230, height: 130, clearColor: .black)
    await session.commit(root: root, viewport: SIMD2(230, 130), at: 0.0)
    let pipeline = await session.pipeline
    _ = try await pipeline.renderFrame(at: 0.0)
    #expect(await pipeline.pick(at: SIMD2(115, 65)).nodeID == 1)
    #expect(await pipeline.pick(at: SIMD2(170, 65)).nodeID == 4)
  }

  @Test("CanvasPrimitive .text and .image render in paint order and match SerenaRef <= 2")
  func canvasTextAndImagePrimitivesParity() async throws {
    var imgFB = RGBA8Framebuffer(width: 24, height: 24)
    for y in 0..<24 {
      for x in 0..<24 {
        let r: UInt8 = x < 12 ? 240 : 40
        let g: UInt8 = y < 12 ? 220 : 60
        imgFB.setPixel(x: x, y: y, RGBA8Pixel(r: r, g: g, b: 200, a: 255))
      }
    }
    let nodeImage = NodeImage(
      key: ImageKey(lo: 9001, hi: 0), framebuffer: imgFB, contentMode: .stretch, nearest: true
    )
    let primitives: [CanvasPrimitive] = [
      .rect(
        origin: SIMD2(4, 4), size: SIMD2(192, 92),
        fill: Color(red: 0.1, green: 0.12, blue: 0.18, alpha: 1.0)
      ),
      .image(nodeImage, rect: LayoutRect(x: 12, y: 12, width: 48, height: 48)),
      .text(
        "Canvas 25", style: TextStyle(fontSize: 18, color: .white), origin: SIMD2(70, 18),
        maxWidth: 120
      ),
      .line(
        from: SIMD2(70, 52), to: SIMD2(180, 52), width: 3,
        color: Color(red: 1.0, green: 0.7, blue: 0.2, alpha: 1.0)
      ),
    ]
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(200), height: .points(100)),
      visual: NodeVisual(background: .black, content: .init(canvasPrimitives: primitives))
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root, width: 200, height: 100, scale: 2.0, clearColor: .black
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)

    let imgTopLeft = gpuFB.pixel(x: 40, y: 40)
    #expect(imgTopLeft.r > 210 && imgTopLeft.g > 190 && imgTopLeft.b > 170)
    let imgBotRight = gpuFB.pixel(x: 100, y: 100)
    #expect(imgBotRight.r < 70 && imgBotRight.g < 90 && imgBotRight.b > 170)

    var litGlyphPixels = 0
    for y in 36..<96 {
      for x in 140..<360 {
        let px = gpuFB.pixel(x: x, y: y)
        if px.r > 180 && px.g > 180 && px.b > 180 { litGlyphPixels += 1 }
      }
    }
    #expect(litGlyphPixels > 30)
  }

  @Test("Steady-frame renderFrame reuses emit/hit/gradient scratch buffers without reallocation")
  func steadyFrameScratchReuseAndUnsortedGradientNormalization() async throws {
    let unsortedStops = [
      GradientStop(color: Color(red: 0.1, green: 0.3, blue: 1.0, alpha: 1.0), location: 1.0),
      GradientStop(color: Color(red: 1.0, green: 0.2, blue: 0.2, alpha: 1.0), location: 0.0),
      GradientStop(color: Color(red: 0.2, green: 0.9, blue: 0.3, alpha: 1.0), location: 0.5),
    ]
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(160), height: .points(120)),
      visual: NodeVisual(
        content: .init(
          gradient: .angular(
            stops: unsortedStops, center: SIMD2(0.5, 0.5), startAngle: Float.pi, endAngle: 0.0
          )
        )
      ),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 12, left: 12),
            width: .points(80), height: .points(60)
          ),
          visual: NodeVisual(
            content: .init(
              gradient: .radialStops(
                stops: unsortedStops, center: SIMD2(0.5, 0.5), startRadius: 4, endRadius: 36
              )
            ),
            transform: .init(scale: SIMD2(1.2, 1.2), rotationRadians: 0.25)
          ),
          children: [
            NodeDescriptor(
              id: 3,
              style: CompactStyle(width: .points(30), height: .points(20)),
              visual: NodeVisual(background: .white)
            )
          ]
        )
      ]
    )

    let session = await AppSession.start(width: 160, height: 120, clearColor: .black)
    await session.commit(root: root, viewport: SIMD2(160, 120), at: 0.0)
    let pipeline = await session.pipeline
    _ = try await pipeline.renderFrame(at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.016)

    let before = await { @RenderActor in
      (
        pipeline.encoder.emitStackScratch.capacity,
        pipeline.encoder.activePathScratch.capacity,
        pipeline.sceneTree.nextHitsScratch.capacity,
        pipeline.encoder.gradientEmitter.stopsScratch.capacity
      )
    }()
    #expect(before.0 > 0 && before.1 > 0 && before.2 >= 3 && before.3 == 0)

    for step in 2..<10 {
      _ = try await pipeline.renderFrame(at: Double(step) * 0.016)
    }
    let after = await { @RenderActor in
      (
        pipeline.encoder.emitStackScratch.capacity,
        pipeline.encoder.activePathScratch.capacity,
        pipeline.sceneTree.nextHitsScratch.capacity,
        pipeline.encoder.gradientEmitter.stopsScratch.capacity,
        pipeline.encoder.emitStackScratch.isEmpty
      )
    }()
    #expect(after.0 == before.0 && after.1 == before.1 && after.2 == before.2)
    #expect(after.3 == 0 && after.4)
    #expect(await pipeline.pick(at: SIMD2(52, 42)).nodeID == 2)
  }

  private static func makeMaskedSceneTree() -> NodeDescriptor {
    let diamondMask: [CanvasPrimitive] = [
      .triangle(p0: SIMD2(50, 4), p1: SIMD2(96, 50), p2: SIMD2(4, 50), fill: .white),
      .triangle(p0: SIMD2(4, 50), p1: SIMD2(96, 50), p2: SIMD2(50, 96), fill: .white),
    ]
    let grad = NodeGradient.linear(
      stops: [
        GradientStop(color: Color(red: 1.0, green: 0.2, blue: 0.3, alpha: 1.0), location: 0.0),
        GradientStop(color: Color(red: 0.2, green: 0.4, blue: 1.0, alpha: 1.0), location: 1.0),
      ],
      start: SIMD2(0, 0),
      end: SIMD2(1, 1)
    )
    return NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(230), height: .points(130)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 15, left: 10),
            width: .points(100), height: .points(100)
          ),
          visual: NodeVisual(
            content: .init(gradient: grad),
            layer: .init(clipShapePrimitives: diamondMask)
          ),
          children: [
            NodeDescriptor(
              id: 3,
              style: CompactStyle(
                position: .absolute, insets: PositionInsets(top: 0, left: 0),
                width: .points(150), height: .points(100)
              ),
              visual: NodeVisual(background: .clear)
            )
          ]
        ),
        NodeDescriptor(
          id: 4,
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 15, left: 120),
            width: .points(100), height: .points(100)
          ),
          visual: NodeVisual(background: Color(red: 0.15, green: 0.92, blue: 0.45, alpha: 1.0)),
          maskDescriptor: [
            NodeDescriptor(
              id: 5,
              style: CompactStyle(
                position: .absolute, insets: PositionInsets(top: 15, left: 15),
                width: .points(70), height: .points(70)
              ),
              visual: NodeVisual(background: .white, cornerRadii: SIMD4(repeating: 35))
            )
          ]
        ),
      ]
    )
  }
}
