import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@Suite("Phase 6 SerenaRuntime Surface Edge & Regression Tests")
struct SerenaRuntimeSurfaceEdgeTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("60 in-place glyph page updates and page shrinks keep glyphPageCount strictly bounded")
  func inPlaceGlyphPageUpdatesAndShrinkKeepPageCountBounded() async throws {
    let pipeline = await RenderPipeline(width: 64, height: 64, clearColor: .black)
    let rect = LayoutRect(x: 0, y: 0, width: 64, height: 64)
    let glyph0 = Self.makeGlyphInstance(x: 4, y: 4, pageIndex: 0)
    let glyph1 = Self.makeGlyphInstance(x: 28, y: 4, pageIndex: 1)

    for step in 1...60 {
      let coverage = UInt8(min(step * 4 + 15, 255))
      let page0 = GlyphPage(
        width: 16, height: 16, bytes: [UInt8](repeating: coverage, count: 16 * 16)
      )
      await pipeline.apply(
        Self.makeGlyphCommit(id: UInt64(step), rect: rect, pages: [page0], glyphs: [glyph0])
      )
      _ = try await pipeline.renderAndPresentFrame(at: Double(step) * 0.016)
      #expect(await pipeline.glyphPageCount == 1)
      #expect(await pipeline.lastFramePlan.frameIndex == UInt64(step))
      if step == 1 {
        #expect(await pipeline.framebuffer().pixel(x: 8, y: 8).r < 120)
      }
    }
    #expect(await pipeline.framebuffer().pixel(x: 8, y: 8).r > 200)

    // Replacing page 0 with different dimensions (32x32) keeps glyphPageCount == 1.
    let resizedPage0 = GlyphPage(
      width: 32, height: 32, bytes: [UInt8](repeating: 240, count: 32 * 32)
    )
    await pipeline.apply(
      Self.makeGlyphCommit(id: 61, rect: rect, pages: [resizedPage0], glyphs: [glyph0])
    )
    _ = try await pipeline.renderAndPresentFrame(at: 61.0 * 0.016)
    #expect(await pipeline.glyphPageCount == 1)
    #expect(await pipeline.lastFramePlan.frameIndex == 61)
    #expect(await pipeline.framebuffer().pixel(x: 8, y: 8).r > 190)

    // Appending page 1 raises glyphPageCount to 2 without resetting backend.
    let page1 = GlyphPage(width: 16, height: 16, bytes: [UInt8](repeating: 220, count: 16 * 16))
    await pipeline.apply(
      Self.makeGlyphCommit(
        id: 62, rect: rect, pages: [resizedPage0, page1], glyphs: [glyph0, glyph1]
      )
    )
    _ = try await pipeline.renderAndPresentFrame(at: 62.0 * 0.016)
    #expect(await pipeline.glyphPageCount == 2)
    #expect(await pipeline.lastFramePlan.frameIndex == 62)
    let fbTwo = await pipeline.framebuffer()
    #expect(fbTwo.pixel(x: 8, y: 8).r > 190)
    #expect(fbTwo.pixel(x: 32, y: 8).r > 160)

    // Shrinking to 1 page and then 0 pages truncates backend storage without resetting frameIndex.
    await pipeline.apply(
      Self.makeGlyphCommit(id: 63, rect: rect, pages: [resizedPage0], glyphs: [glyph0])
    )
    _ = try await pipeline.renderAndPresentFrame(at: 63.0 * 0.016)
    #expect(await pipeline.glyphPageCount == 1)
    #expect(await pipeline.lastFramePlan.frameIndex == 63)

    await pipeline.apply(Self.makeGlyphCommit(id: 64, rect: rect, pages: [], glyphs: []))
    _ = try await pipeline.renderAndPresentFrame(at: 64.0 * 0.016)
    #expect(await pipeline.glyphPageCount == 0)
    #expect(await pipeline.lastFramePlan.frameIndex == 64)

    // Out-of-bounds backend replace/truncate calls must remain safe no-ops.
    var refBackend = SerenaRefBackend(width: 16, height: 16)
    refBackend.replaceGlyphPage(at: -1, page1)
    refBackend.replaceGlyphPage(at: 0, page1)
    refBackend.truncateGlyphPages(to: -5)
    refBackend.truncateGlyphPages(to: 10)
    #expect(refBackend.glyphPageCount == 0)
  }

  @Test("attachSurface rejects invalid dimensions upfront without mutating state")
  func attachSurfaceRejectsInvalidDimensionsUpfrontWithoutMutatingState() async throws {
    for preferGPU in [false, true] {
      let session = await AppSession.start(
        width: 120,
        height: 80,
        clearColor: .black,
        preferNativeWebGPU: preferGPU
      )
      let pipeline = await session.pipeline
      let maxDim = await pipeline.adapterInfo.maxTextureDimension2D

      let box = NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(120), height: .points(80)),
        visual: NodeVisual(background: Color.srgb(red: 0.1, green: 0.8, blue: 0.3))
      )
      await session.commit(root: box, viewport: SIMD2(120, 80), at: 0.0)
      let (f1, _) = try await pipeline.renderAndPresentFrame(at: 0.0)
      #expect(f1.wasWholeRedraw)

      let nonNullDesc = NativeSurfaceDescriptor.metalLayer(NativeSurfaceHandle(bitPattern: 0x1000))
      let badDimensions = [
        (0, 0),
        (0, 80),
        (80, 0),
        (-1, 80),
        (80, -1),
        (maxDim + 1, 80),
        (80, maxDim + 1),
      ]
      for (w, h) in badDimensions {
        do {
          try await session.attachSurface(nonNullDesc, width: w, height: h)
          Issue.record("Expected attachSurface(\(w)x\(h)) to throw SerenaGPUError.surfaceError")
        } catch .surfaceError {
          // Expected upfront dimension rejection before touching WebGPU.
        } catch {
          Issue.record("Expected .surfaceError for \(w)x\(h), got \(error)")
        }
        #expect(await pipeline.hasAttachedSurface == false)
      }

      // Pipeline state and steady-state damage baseline remain completely untouched.
      let (f2, status2) = try await pipeline.renderAndPresentFrame(at: 1.0 / 60.0)
      #expect(status2 == .presented)
      #expect(!f2.wasWholeRedraw)
      #expect(f2.damageRectCount == 0)
      #expect(await pipeline.framebuffer().pixel(x: 60, y: 40).g > 180)
    }
  }

  @Test("Windfoil outline updates under default WebGPU preserve backend and skip steady frames")
  func windfoilOutlineUpdatesPreserveBackendAndSkipSteadyFrames() async throws {
    let session = await AppSession.start(
      width: 240,
      height: 100,
      clearColor: .black,
      glyphRenderMode: .windfoilOutline
    )
    let pipeline = await session.pipeline

    await session.commit(
      root: Self.makeTextScene(text: "Hi", width: 240, height: 100),
      viewport: SIMD2(240, 100),
      at: 0.0
    )
    _ = try await pipeline.renderAndPresentFrame(at: 0.0)
    #expect(await pipeline.lastFramePlan.frameIndex == 1)
    let leftBright = Self.countBrightPixels(
      in: await pipeline.framebuffer(), xRange: 0..<100, yRange: 0..<80
    )
    #expect(leftBright > 10)

    await session.commit(
      root: Self.makeTextScene(text: "Hi", width: 240, height: 100),
      viewport: SIMD2(240, 100),
      at: 0.016
    )
    let (steady1, _) = try await pipeline.renderAndPresentFrame(at: 0.016)
    #expect(await pipeline.lastFramePlan.frameIndex == 2)
    #expect(await pipeline.lastFramePlan.skippedRedraw)
    #expect(steady1.damageRectCount == 0)

    // Adding new glyphs compiles new Windfoil outline records and updates in-place.
    await session.commit(
      root: Self.makeTextScene(text: "Hi Serena 2026", width: 240, height: 100),
      viewport: SIMD2(240, 100),
      at: 0.032
    )
    _ = try await pipeline.renderAndPresentFrame(at: 0.032)
    #expect(await pipeline.lastFramePlan.frameIndex == 3)
    #expect(await pipeline.lastFramePlan.keptDraw == .whole(reason: .invalidated))
    let rightBright = Self.countBrightPixels(
      in: await pipeline.framebuffer(), xRange: 80..<235, yRange: 0..<80
    )
    #expect(rightBright > 15)

    let (steady2, _) = try await pipeline.renderAndPresentFrame(at: 0.048)
    #expect(await pipeline.lastFramePlan.frameIndex == 4)
    #expect(await pipeline.lastFramePlan.skippedRedraw)
    #expect(steady2.damageRectCount == 0)
  }

  @Test("hasActiveAnimations tracks enter transition settling and content-shrink overscroll bounce")
  func hasActiveAnimationsEnterTransitionAndContentShrinkOverscroll() async throws {
    let session = await AppSession.start(width: 140, height: 100, clearColor: .black)
    let pipeline = await session.pipeline

    // Part A: Enter transition activates on insertion commit and settles to .present.
    await session.commit(
      root: Self.makeEnterScene(includeBadge: false), viewport: SIMD2(140, 100), at: 0.0)
    _ = try await pipeline.renderAndPresentFrame(at: 0.0)
    #expect(await pipeline.hasActiveAnimations == false)

    await session.commit(
      root: Self.makeEnterScene(includeBadge: true),
      viewport: SIMD2(140, 100),
      at: 0.05,
      animateInsertions: true
    )
    #expect(await pipeline.hasActiveAnimations)
    #expect(await pipeline.presencePhase(for: 20) == .entering)

    _ = try await pipeline.renderAndPresentFrame(at: 0.15)
    #expect(await pipeline.hasActiveAnimations)
    #expect(await pipeline.presencePhase(for: 20) == .entering)

    _ = try await pipeline.renderAndPresentFrame(at: 0.35)
    #expect(await pipeline.hasActiveAnimations == false)
    #expect(await pipeline.presencePhase(for: 20) == .present)

    // Part B: Content shrink puts an already-scrolled offset past maxOffset -> bounce-back.
    let scrollSession = await AppSession.start(width: 140, height: 100, clearColor: .black)
    let scrollPipeline = await scrollSession.pipeline
    await scrollSession.commit(
      root: Self.makeScrollScene(rowCount: 6), viewport: SIMD2(140, 100), at: 0.0)
    _ = try await scrollPipeline.renderAndPresentFrame(at: 0.0)
    await scrollPipeline.scroll(nodeID: 1, delta: SIMD2(0, 180))
    _ = try await scrollPipeline.renderAndPresentFrame(at: 0.02)
    #expect(await scrollPipeline.hasActiveAnimations == false)
    #expect(await scrollPipeline.scrollOffset(for: 1) == SIMD2(0, 180))

    // Shrink content from 300pt (6 rows) to 150pt (3 rows => maxOffset.y == 50).
    await scrollSession.commit(
      root: Self.makeScrollScene(rowCount: 3), viewport: SIMD2(140, 100), at: 0.04)
    #expect(await scrollPipeline.hasActiveAnimations)

    var t = 0.04
    for _ in 0..<240 {
      t += 1.0 / 120.0
      _ = try await scrollPipeline.renderAndPresentFrame(at: t)
      if await !scrollPipeline.hasActiveAnimations {
        break
      }
    }
    #expect(await scrollPipeline.hasActiveAnimations == false)
    #expect(abs((await scrollPipeline.scrollOffset(for: 1)?.y ?? 0.0) - 50.0) < 0.2)
  }
}

extension SerenaRuntimeSurfaceEdgeTests {
  private static func makeGlyphInstance(x: Float, y: Float, pageIndex: Float) -> GPUInstance {
    GPUInstance(
      rect: SIMD4(x, y, 12, 12),
      radii: .zero,
      fill: Color.white.simd,
      border: .zero,
      params: SIMD4(0, PrimitiveKind.glyph.shaderValue, pageIndex, 1.0),
      uv: .zero,
      clip: GPUInstance.noClip,
      fade: .zero
    )
  }

  private static func makeGlyphCommit(
    id: UInt64,
    rect: LayoutRect,
    pages: [GlyphPage],
    glyphs: [GPUInstance]
  ) -> SceneCommit {
    let payload = PresentedNodePayload(
      nodeID: 1, parentID: nil, childIDs: [], key: nil, role: "text", label: nil,
      layoutRect: rect, contentInsetOrigin: .zero, visual: NodeVisual(background: .black),
      textInstances: glyphs, scrollSpec: nil, provenance: SourceProvenance()
    )
    return SceneCommit(
      commitID: id, timestamp: Double(id) * 0.016, viewport: SIMD2(rect.width, rect.height),
      animateInsertions: false,
      targets: [
        SceneTargetNode(
          id: 1, rect: rect, fill: .black, transition: .identity, layoutCurve: .instant
        )
      ],
      nodes: [payload], atlasGlyphPages: pages
    )
  }

  private static func makeTextScene(text: String, width: Float, height: Float) -> NodeDescriptor {
    NodeDescriptor(
      id: 1,
      style: CompactStyle(
        direction: .column, alignItems: .start, padding: .all(8),
        width: .points(width), height: .points(height)
      ),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(id: 2, text: (text, TextStyle(fontSize: 18, color: .white)))
      ]
    )
  }

  private static func makeEnterScene(includeBadge: Bool) -> NodeDescriptor {
    var children: [NodeDescriptor] = []
    if includeBadge {
      children.append(
        NodeDescriptor(
          id: 20,
          key: "enter-badge",
          style: CompactStyle(
            position: .absolute, insets: PositionInsets(top: 16, left: 16),
            width: .points(40), height: .points(40)
          ),
          visual: NodeVisual(background: Color(red: 0.2, green: 0.9, blue: 0.4, alpha: 1)),
          transition: Transition(
            opacity: 0.0, enterCurve: .linear(duration: 0.2), exitCurve: .linear(duration: 0.2)
          )
        )
      )
    }
    return NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(140), height: .points(100)),
      visual: NodeVisual(background: .black),
      children: children
    )
  }

  private static func makeScrollScene(rowCount: Int) -> NodeDescriptor {
    var rows: [NodeDescriptor] = []
    for idx in 0..<rowCount {
      let color = Color(
        red: idx.isMultiple(of: 2) ? 0.8 : 0.2,
        green: idx.isMultiple(of: 2) ? 0.2 : 0.8,
        blue: 0.4,
        alpha: 1.0
      )
      rows.append(
        NodeDescriptor(
          id: NodeID(UInt64(100 + idx)),
          style: CompactStyle(width: .points(140), height: .points(50), flexShrink: 0),
          visual: NodeVisual(background: color)
        )
      )
    }
    return NodeDescriptor(
      id: 1,
      style: CompactStyle(direction: .column, width: .points(140), height: .points(100)),
      visual: NodeVisual(background: .black, clipToBounds: true),
      scrollEnabled: true,
      scrollAxisLock: .vertical,
      children: rows
    )
  }

  private static func countBrightPixels(
    in fb: RGBA8Framebuffer,
    xRange: Range<Int>,
    yRange: Range<Int>
  ) -> Int {
    let x0 = max(0, xRange.lowerBound)
    let x1 = min(fb.width, xRange.upperBound)
    let y0 = max(0, yRange.lowerBound)
    let y1 = min(fb.height, yRange.upperBound)
    var count = 0
    for y in y0..<y1 {
      for x in x0..<x1 {
        let px = fb.pixel(x: x, y: y)
        if px.r > 180 && px.g > 180 && px.b > 180 {
          count += 1
        }
      }
    }
    return count
  }
}
