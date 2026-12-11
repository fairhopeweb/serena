import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@Suite("Phase 2 SerenaRuntime End-to-End Pipeline")
struct SerenaRuntimeTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Full @AppActor layout + TextSystem LeafMeasure -> @RenderActor -> valid PNG")
  func endToEndAppToRenderToPNG() async throws {
    let expectedRenderTID = RenderActor.shared.renderThreadID
    #expect(expectedRenderTID != 0)

    let session = await AppSession.start(
      width: 240,
      height: 120,
      clearColor: Color.srgb(red: 0.05, green: 0.06, blue: 0.09)
    )
    let pipeline = await session.pipeline
    let root = Self.makeGreetingCardTree()

    let commitID = await session.commit(
      root: root,
      viewport: SIMD2(240, 120),
      scale: 1.0,
      at: 0.0
    )
    #expect(commitID == 1)

    let textRect = await session.lastLayoutRect(for: 3)
    #expect(textRect != nil)
    if let textRect {
      #expect(textRect.width > 40)
      #expect(textRect.height > 14)
    }

    let snapshot = await session.snapshot()
    #expect(snapshot?.children.first?.children.first?.text == "Hello Serena")
    #expect(snapshot?.provenance.fileID.contains("SerenaRuntimeTests.swift") == true)

    let stats = try await pipeline.renderFrame(at: 0.0, recordTrace: false)
    #expect(stats.renderThreadID == expectedRenderTID)
    #expect(stats.commitID == 1)
    #expect(stats.frameIndex == 1)
    #expect(stats.instanceCount > 4)
    #expect(stats.stagedBytes > 0)
    #expect(stats.wasWholeRedraw)

    let png = try await pipeline.capturePNG()
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 240)
    #expect(meta.height == 120)
    #expect(meta.chunkTypes == ["IHDR", "IDAT", "IEND"])

    let decoded = try PNGCodec.decode(png)
    let fb = await pipeline.framebuffer()
    #expect(decoded == fb)

    if let textRect {
      let brightPixels = Self.countBrightPixels(in: fb, rect: textRect)
      #expect(brightPixels > 20)
    }
  }

  @Test("Mid-animation stepping on @RenderActor runs at 120 Hz with 0 @AppActor commits & no hitch")
  func renderActorSpringSteppingZeroAppCommits() async throws {
    let expectedTID = RenderActor.shared.renderThreadID
    let session = await AppSession.start(width: 260, height: 80, clearColor: .black, traceHz: 120.0)
    let pipeline = await session.pipeline

    func makeScene(boxX: Float) -> NodeDescriptor {
      NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(260), height: .points(80)),
        visual: NodeVisual(background: .black),
        children: [
          NodeDescriptor(
            id: 2,
            key: "mover",
            style: CompactStyle(
              position: .absolute,
              insets: PositionInsets(top: 20, left: boxX),
              width: .points(40),
              height: .points(40)
            ),
            visual: NodeVisual(background: Color.srgb(red: 0.2, green: 0.8, blue: 0.4)),
            motion: .spring(.snappy)
          )
        ]
      )
    }

    await session.commit(root: makeScene(boxX: 10), viewport: SIMD2(260, 80), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0, recordTrace: true)

    await session.commit(root: makeScene(boxX: 180), viewport: SIMD2(260, 80), at: 1.0 / 120.0)
    #expect(await session.commitCount == 2)

    var observedXs: [Float] = []
    var sawActive = false
    var finalStats: FrameStats?
    for step in 1...180 {
      let t = Double(step) / 120.0
      let stats = try await pipeline.renderFrame(at: t, recordTrace: true)
      #expect(stats.renderThreadID == expectedTID)
      #expect(stats.commitID == 2)
      if stats.activeAnimations > 0 {
        sawActive = true
      }
      if let node = await pipeline.presentedNode(for: 2) {
        observedXs.append(node.rect.x)
      }
      finalStats = stats
    }

    #expect(await session.commitCount == 2)
    #expect(sawActive)
    #expect(finalStats?.activeAnimations == 0)
    #expect(observedXs.contains { $0 > 30 && $0 < 160 })
    #expect(abs((observedXs.last ?? 0) - 180.0) < 0.25)

    let trace = await pipeline.trace
    #expect(trace.frameCount == 181)
    #expect(trace.hasHitch() == false)
    let jsonl = await pipeline.exportTraceJSONL()
    #expect(jsonl.contains("\"type\":\"header\""))
    #expect(jsonl.contains("\"id\":2"))
  }

  @Test("Lock-free Live<SIMD2<Float>> & Live<Color> update pixels & hit rects without @AppActor")
  func lockFreeLiveValueUpdatesZeroCommits() async throws {
    let session = await AppSession.start(width: 200, height: 120, clearColor: .black)
    let pipeline = await session.pipeline

    let liveOffset = Live<SIMD2<Float>>(.zero)
    let liveColor = Live<Color>(Color(red: 1, green: 0, blue: 0, alpha: 1))
    let liveOpacity = Live<Float>(1.0)

    let root = NodeDescriptor(
      id: 1,
      key: "root",
      style: CompactStyle(width: .points(200), height: .points(120)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 10,
          key: "live-box",
          role: "knob",
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 10, left: 10),
            width: .points(40),
            height: .points(40)
          ),
          visual: NodeVisual(
            live: .init(background: liveColor, opacity: liveOpacity, offset: liveOffset)
          )
        )
      ]
    )

    await session.commit(root: root, viewport: SIMD2(200, 120), at: 0.0)
    let frame1 = try await pipeline.renderFrame(at: 0.0)
    #expect(frame1.commitID == 1)

    let fb1 = await pipeline.framebuffer()
    #expect(fb1.pixel(x: 30, y: 30).r > 240)
    #expect(fb1.pixel(x: 30, y: 30).g < 10)
    #expect(fb1.pixel(x: 130, y: 70).r < 10)
    #expect(await pipeline.pick(at: SIMD2(30, 30)).nodeID == 10)

    liveOffset.set(SIMD2(100, 40))
    liveColor.set(Color(red: 0, green: 1, blue: 0, alpha: 1))
    liveOpacity.set(0.8)

    let frame2 = try await pipeline.renderFrame(at: 1.0 / 120.0)
    #expect(frame2.commitID == 1)
    #expect(await session.commitCount == 1)
    #expect(!frame2.wasWholeRedraw)
    #expect(frame2.damageRectCount >= 1 && frame2.damageRectCount <= 4)

    let fb2 = await pipeline.framebuffer()
    #expect(fb2.pixel(x: 30, y: 30).r < 10)
    #expect(fb2.pixel(x: 30, y: 30).g < 10)
    #expect(fb2.pixel(x: 130, y: 70).g > 200)
    #expect(fb2.pixel(x: 130, y: 70).r < 10)

    #expect(await pipeline.pick(at: SIMD2(30, 30)).nodeID == 1)
    let pickNew = await pipeline.pick(at: SIMD2(130, 70))
    #expect(pickNew.nodeID == 10)
    #expect(pickNew.rect == LayoutRect(x: 110, y: 50, width: 40, height: 40))
  }

  @Test("Isolated layers, backdrop blur, gradients, and Windfoil outline text at 2x scale")
  func layersBackdropBlurGradientsAndWindfoilHiDPI() async throws {
    let session = await AppSession.start(
      width: 160,
      height: 100,
      clearColor: .black,
      glyphRenderMode: .windfoilOutline
    )
    let pipeline = await session.pipeline

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(160), height: .points(100)),
      visual: NodeVisual(
        content: .init(
          gradient: .vertical(
            top: Color.srgb(red: 0.1, green: 0.2, blue: 0.6),
            bottom: Color.srgb(red: 0.6, green: 0.2, blue: 0.3)
          )
        )
      ),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            padding: .all(8),
            insets: PositionInsets(top: 16, left: 16),
            width: .points(128),
            height: .points(68)
          ),
          visual: NodeVisual(
            background: Color(red: 0.1, green: 0.1, blue: 0.1, alpha: 0.4),
            borderColor: .white,
            borderWidth: 1,
            cornerRadii: SIMD4(repeating: 10),
            opacity: 0.85,
            layerIsolation: true,
            layer: .init(backdropBlurSigma: 4)
          ),
          children: [
            NodeDescriptor(
              id: 3,
              text: ("HiDPI", TextStyle(fontSize: 16, color: .white))
            )
          ]
        )
      ]
    )

    await session.commit(root: root, viewport: SIMD2(160, 100), scale: 2.0, at: 0.0)
    let stats = try await pipeline.renderFrame(at: 0.0)
    #expect(stats.instanceCount > 4)

    let plan = await pipeline.lastFramePlan
    #expect(plan.layerPlan.scopes.filter(\.disposition.isRender).count == 1)

    let png = try await pipeline.capturePNG()
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 320)
    #expect(meta.height == 200)
  }

  private static func makeGreetingCardTree() -> NodeDescriptor {
    let textStyle = TextStyle(fontSize: 18, color: .white)
    return NodeDescriptor(
      id: 1,
      key: "root",
      role: "window",
      style: CompactStyle(
        direction: .column,
        alignItems: .start,
        padding: .all(12),
        gap: 8,
        width: .points(240),
        height: .points(120)
      ),
      visual: NodeVisual(background: Color.srgb(red: 0.08, green: 0.10, blue: 0.15)),
      children: [
        NodeDescriptor(
          id: 2,
          key: "card",
          role: "group",
          style: CompactStyle(direction: .column, alignItems: .start, padding: .all(10)),
          visual: NodeVisual(
            background: Color.srgb(red: 0.15, green: 0.25, blue: 0.45),
            borderColor: .white,
            borderWidth: 1,
            cornerRadii: SIMD4(repeating: 8),
            shadow: .init(
              color: Color(red: 0, green: 0, blue: 0, alpha: 0.4),
              sigma: 4,
              offset: SIMD2(0, 2)
            )
          ),
          children: [
            NodeDescriptor(
              id: 3,
              key: "greeting",
              role: "text",
              label: "Hello Serena",
              text: ("Hello Serena", textStyle)
            )
          ]
        )
      ]
    )
  }

  private static func countBrightPixels(in fb: RGBA8Framebuffer, rect: LayoutRect) -> Int {
    let x0 = max(0, Int(rect.x))
    let y0 = max(0, Int(rect.y))
    let x1 = min(fb.width, Int((rect.x + rect.width).rounded(.up)))
    let y1 = min(fb.height, Int((rect.y + rect.height).rounded(.up)))
    var bright = 0
    for y in y0..<y1 {
      for x in x0..<x1 {
        let px = fb.pixel(x: x, y: y)
        if px.r > 200 && px.g > 200 && px.b > 200 {
          bright += 1
        }
      }
    }
    return bright
  }
}
