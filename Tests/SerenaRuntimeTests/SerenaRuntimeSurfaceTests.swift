import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@Suite("Phase 6 SerenaRuntime Live Surface & Backend Preservation")
struct SerenaRuntimeSurfaceTests {
  @Test("Surface lifecycle rejects null handles cleanly and detachSurface is idempotent")
  func surfaceLifecycleNullRejectionAndIdempotentDetach() async throws {
    for preferGPU in [false, true] {
      let session = await AppSession.start(
        width: 120,
        height: 80,
        clearColor: .black,
        preferNativeWebGPU: preferGPU
      )
      let pipeline = await session.pipeline

      #expect(await pipeline.hasAttachedSurface == false)
      #expect(await session.hasAttachedSurface == false)
      let usesGPU = await pipeline.isUsingHardwareGPU
      #expect(await session.isUsingHardwareGPU == usesGPU)
      if !preferGPU {
        #expect(usesGPU == false)
        #expect(await pipeline.activeAdapterInfo == nil)
        #expect(await session.activeAdapterInfo == nil)
      } else {
        #expect((await pipeline.activeAdapterInfo != nil) == usesGPU)
        #expect((await session.activeAdapterInfo != nil) == usesGPU)
      }

      let scene = Self.makeBoxScene(width: 120, height: 80, boxX: 16)
      await session.commit(root: scene, viewport: SIMD2(120, 80), at: 0.0)
      let (firstStats, firstStatus) = try await session.renderAndPresentFrame(at: 0.0)
      #expect(firstStatus == .presented)
      #expect(firstStats.wasWholeRedraw)

      let nullHandle = NativeSurfaceHandle(bitPattern: 0)
      let invalidDescriptors: [NativeSurfaceDescriptor] = [
        .metalLayer(nullHandle),
        .wayland(display: nullHandle, surface: nullHandle),
        .xlib(display: nullHandle, window: 0),
        .xcb(connection: nullHandle, window: 0),
        .win32(hinstance: nullHandle, hwnd: nullHandle),
        .androidNativeWindow(nullHandle),
      ]
      for descriptor in invalidDescriptors {
        await #expect(throws: SerenaGPUError.self) {
          try await session.attachSurface(descriptor, width: 120, height: 80)
        }
        #expect(await pipeline.hasAttachedSurface == false)
      }

      await #expect(throws: SerenaGPUError.self) {
        try await session.resizeSurface(width: 120, height: 80)
      }
      #expect(await pipeline.hasAttachedSurface == false)

      // Detaching repeatedly while already detached must be idempotent and keep damage state.
      await session.detachSurface()
      await pipeline.detachSurface()
      #expect(await pipeline.hasAttachedSurface == false)

      let (secondStats, secondStatus) = try await pipeline.renderAndPresentFrame(at: 1.0 / 60.0)
      #expect(secondStatus == .presented)
      #expect(!secondStats.wasWholeRedraw)
      #expect(secondStats.damageRectCount == 0)
      #expect(await pipeline.framebuffer().pixel(x: 32, y: 32).g > 180)
    }
  }

  @Test("renderAndPresentFrame without surface matches renderFrame and skips steady frames")
  func renderAndPresentFrameNoSurfaceFallbackAndSteadySkip() async throws {
    let refSession = await AppSession.start(
      width: 160, height: 100, clearColor: .black, preferNativeWebGPU: false
    )
    let presentSession = await AppSession.start(
      width: 160, height: 100, clearColor: .black, preferNativeWebGPU: false
    )
    let refPipeline = await refSession.pipeline
    let presentPipeline = await presentSession.pipeline
    let scene = Self.makeBoxScene(width: 160, height: 100, boxX: 20)

    await refSession.commit(root: scene, viewport: SIMD2(160, 100), at: 0.0)
    await presentSession.commit(root: scene, viewport: SIMD2(160, 100), at: 0.0)

    let refStats1 = try await refPipeline.renderFrame(at: 0.0)
    let (presentStats1, status1) = try await presentSession.renderAndPresentFrame(at: 0.0)
    #expect(status1 == .presented)
    #expect(presentStats1 == refStats1)
    #expect(await presentPipeline.framebuffer() == refPipeline.framebuffer())

    let refStats2 = try await refPipeline.renderFrame(at: 1.0 / 60.0)
    let (presentStats2, status2) = try await presentPipeline.renderAndPresentFrame(at: 1.0 / 60.0)
    #expect(status2 == .presented)
    #expect(presentStats2 == refStats2)
    #expect(!presentStats2.wasWholeRedraw)
    #expect(presentStats2.damageRectCount == 0)
    #expect(await presentPipeline.lastFramePlan.skippedRedraw)

    // Verify default `.automatic` mode also skips steady-state frames cleanly.
    let autoSession = await AppSession.start(width: 160, height: 100, clearColor: .black)
    await autoSession.commit(root: scene, viewport: SIMD2(160, 100), at: 0.0)
    let (auto1, autoStatus1) = try await autoSession.renderAndPresentFrame(at: 0.0)
    #expect(autoStatus1 == .presented)
    #expect(auto1.wasWholeRedraw)
    let (auto2, autoStatus2) = try await autoSession.renderAndPresentFrame(at: 1.0 / 60.0)
    #expect(autoStatus2 == .presented)
    #expect(!auto2.wasWholeRedraw)
    #expect(auto2.damageRectCount == 0)
  }

  @Test("hasActiveAnimations tracks spring animations, exit transitions, and scroll flings")
  func hasActiveAnimationsTransitionsAccurately() async throws {
    let session = await AppSession.start(width: 240, height: 100, clearColor: .black)
    let pipeline = await session.pipeline

    await session.commit(
      root: Self.makeSpringScene(boxX: 10, includeBadge: true),
      viewport: SIMD2(240, 100),
      at: 0.0
    )
    _ = try await session.renderAndPresentFrame(at: 0.0)
    #expect(await pipeline.hasActiveAnimations == false)
    #expect(await session.hasActiveAnimations == false)

    // Spring layout animation activates immediately on commit and settles to false.
    await session.commit(
      root: Self.makeSpringScene(boxX: 170, includeBadge: true),
      viewport: SIMD2(240, 100),
      at: 1.0 / 120.0
    )
    #expect(await pipeline.hasActiveAnimations)
    #expect(await session.hasActiveAnimations)

    _ = try await session.renderAndPresentFrame(at: 4.0 / 120.0)
    #expect(await pipeline.hasActiveAnimations)

    var t = 4.0 / 120.0
    for _ in 0..<240 {
      t += 1.0 / 120.0
      _ = try await pipeline.renderAndPresentFrame(at: t)
      if await !pipeline.hasActiveAnimations {
        break
      }
    }
    #expect(await pipeline.hasActiveAnimations == false)
    #expect(await session.hasActiveAnimations == false)

    // Exit transition keeps hasActiveAnimations true until unmount finishes.
    await session.commit(
      root: Self.makeSpringScene(boxX: 170, includeBadge: false),
      viewport: SIMD2(240, 100),
      at: t
    )
    #expect(await pipeline.hasActiveAnimations)
    _ = try await pipeline.renderAndPresentFrame(at: t + 0.08)
    #expect(await pipeline.hasActiveAnimations)
    _ = try await pipeline.renderAndPresentFrame(at: t + 0.40)
    #expect(await pipeline.hasActiveAnimations == false)

    // GPU spring flag also reports active animations while enabled.
    await pipeline.setGPUSpringsActive(true)
    #expect(await pipeline.hasActiveAnimations)
    await pipeline.setGPUSpringsActive(false)
    #expect(await pipeline.hasActiveAnimations == false)
  }

  @Test("hasActiveAnimations tracks scroll fling momentum and overscroll bounce to settle")
  func hasActiveAnimationsScrollFlingAndOverscroll() async throws {
    let session = await AppSession.start(width: 120, height: 100, clearColor: .black)
    let pipeline = await session.pipeline
    let scroller = Self.makeScrollScene()

    await session.commit(root: scroller, viewport: SIMD2(120, 100), at: 0.0)
    _ = try await pipeline.renderAndPresentFrame(at: 0.0)
    #expect(await pipeline.hasActiveAnimations == false)

    await pipeline.fling(nodeID: 1, velocity: SIMD2(0, 420))
    #expect(await pipeline.hasActiveAnimations)

    var t = 0.0
    var sawActiveAfterStep = false
    for _ in 0..<400 {
      t += 1.0 / 120.0
      _ = try await pipeline.renderAndPresentFrame(at: t)
      if await pipeline.hasActiveAnimations {
        sawActiveAfterStep = true
      } else {
        break
      }
    }
    #expect(sawActiveAfterStep)
    #expect(await pipeline.hasActiveAnimations == false)
    #expect((await pipeline.scrollOffset(for: 1)?.y ?? 0) > 20)

    // Pull into negative overscroll; bounce-back stays active until returning to 0.
    await pipeline.scroll(nodeID: 1, delta: SIMD2(0, -1_000))
    #expect(await pipeline.hasActiveAnimations)
    for _ in 0..<240 {
      t += 1.0 / 120.0
      _ = try await pipeline.renderAndPresentFrame(at: t)
      if await !pipeline.hasActiveAnimations {
        break
      }
    }
    #expect(await pipeline.hasActiveAnimations == false)
    #expect(abs(await pipeline.scrollOffset(for: 1)?.y ?? 99) < 0.1)
  }

  @Test("Viewport resize and incremental glyph updates preserve backend instance and damage state")
  func incrementalSyncPreservesBackendAcrossResizeAndGlyphUpdates() async throws {
    let session = await AppSession.start(width: 180, height: 80, clearColor: .black)
    let pipeline = await session.pipeline

    await session.commit(
      root: Self.makeTextScene(text: "Hello", width: 180, height: 80),
      viewport: SIMD2(180, 80),
      scale: 1.0,
      at: 0.0
    )
    _ = try await pipeline.renderAndPresentFrame(at: 0.0)
    #expect(await pipeline.lastFramePlan.frameIndex == 1)
    #expect(await pipeline.lastFramePlan.keptDraw.isWhole)

    // Unchanged commit must NOT reset backend or wipe damage baseline.
    await session.commit(
      root: Self.makeTextScene(text: "Hello", width: 180, height: 80),
      viewport: SIMD2(180, 80),
      scale: 1.0,
      at: 0.016
    )
    let (steady, _) = try await pipeline.renderAndPresentFrame(at: 0.016)
    #expect(await pipeline.lastFramePlan.frameIndex == 2)
    #expect(await pipeline.lastFramePlan.skippedRedraw)
    #expect(steady.damageRectCount == 0)

    // Pure viewport resize preserves backend (frameIndex 3, .viewportChanged, NOT .firstFrame).
    await session.commit(
      root: Self.makeTextScene(text: "Hello", width: 240, height: 100),
      viewport: SIMD2(240, 100),
      scale: 1.0,
      at: 0.032
    )
    _ = try await pipeline.renderAndPresentFrame(at: 0.032)
    #expect(await pipeline.lastFramePlan.frameIndex == 3)
    #expect(await pipeline.lastFramePlan.keptDraw == .whole(reason: .viewportChanged))
    #expect(await pipeline.framebuffer().width == 240)
    #expect(await pipeline.framebuffer().height == 100)

    // HiDPI scale change + new glyphs update page 0 via remap without recreating backend.
    await session.commit(
      root: Self.makeTextScene(text: "Hello World 789", width: 240, height: 100),
      viewport: SIMD2(240, 100),
      scale: 2.0,
      at: 0.048
    )
    _ = try await pipeline.renderAndPresentFrame(at: 0.048)
    #expect(await pipeline.lastFramePlan.frameIndex == 4)
    #expect(await pipeline.lastFramePlan.keptDraw == .whole(reason: .invalidated))
    #expect(await pipeline.framebuffer().width == 480)
    #expect(await pipeline.framebuffer().height == 200)
    let fb = await pipeline.framebuffer()
    let rightHalfBright = Self.countBrightPixels(
      in: fb, xRange: 140..<460, yRange: 0..<120
    )
    #expect(rightHalfBright > 15)

    // Subsequent steady frame skips cleanly without re-uploading glyph pages.
    let (steadyAfterText, _) = try await pipeline.renderAndPresentFrame(at: 0.064)
    #expect(await pipeline.lastFramePlan.frameIndex == 5)
    #expect(await pipeline.lastFramePlan.skippedRedraw)
    #expect(steadyAfterText.damageRectCount == 0)
  }

  @Test(
    "Appending a second glyph page via SceneCommit registers incrementally without backend reset")
  func incrementalAppendedGlyphPagePreservesBackend() async throws {
    let pipeline = await RenderPipeline(width: 64, height: 64, clearColor: .black)
    let page0 = GlyphPage(width: 16, height: 16, bytes: [UInt8](repeating: 255, count: 16 * 16))
    let page1 = GlyphPage(width: 16, height: 16, bytes: [UInt8](repeating: 200, count: 16 * 16))
    let rect = LayoutRect(x: 0, y: 0, width: 64, height: 64)

    let glyphOnPage0 = GPUInstance(
      rect: SIMD4(4, 4, 12, 12),
      radii: .zero,
      fill: Color.white.simd,
      border: .zero,
      params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0),
      uv: SIMD4(0, 0, 0, 0),
      clip: GPUInstance.noClip,
      fade: .zero
    )
    let glyphOnPage1 = GPUInstance(
      rect: SIMD4(28, 4, 12, 12),
      radii: .zero,
      fill: Color.white.simd,
      border: .zero,
      params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 1, 1.0),
      uv: SIMD4(0, 0, 0, 0),
      clip: GPUInstance.noClip,
      fade: .zero
    )

    func makeCommit(id: UInt64, pages: [GlyphPage], glyphs: [GPUInstance]) -> SceneCommit {
      let payload = PresentedNodePayload(
        nodeID: 1, parentID: nil, childIDs: [], key: nil, role: "text", label: nil,
        layoutRect: rect, contentInsetOrigin: .zero, visual: NodeVisual(background: .black),
        textInstances: glyphs, scrollSpec: nil, provenance: SourceProvenance()
      )
      return SceneCommit(
        commitID: id, timestamp: Double(id) * 0.016, viewport: SIMD2(64, 64),
        animateInsertions: false,
        targets: [
          SceneTargetNode(
            id: 1, rect: rect, fill: .black, transition: .identity, layoutCurve: .instant
          )
        ],
        nodes: [payload], atlasGlyphPages: pages
      )
    }

    await pipeline.apply(makeCommit(id: 1, pages: [page0], glyphs: [glyphOnPage0]))
    _ = try await pipeline.renderAndPresentFrame(at: 0.016)
    #expect(await pipeline.lastFramePlan.frameIndex == 1)
    #expect(await pipeline.framebuffer().pixel(x: 8, y: 8).r > 200)

    // Re-applying identical page0 preserves damage baseline.
    await pipeline.apply(makeCommit(id: 2, pages: [page0], glyphs: [glyphOnPage0]))
    _ = try await pipeline.renderAndPresentFrame(at: 0.032)
    #expect(await pipeline.lastFramePlan.frameIndex == 2)
    #expect(await pipeline.lastFramePlan.skippedRedraw)

    // Appending page1 registers only page1 while keeping backend intact (frameIndex == 3).
    await pipeline.apply(
      makeCommit(id: 3, pages: [page0, page1], glyphs: [glyphOnPage0, glyphOnPage1])
    )
    _ = try await pipeline.renderAndPresentFrame(at: 0.048)
    #expect(await pipeline.lastFramePlan.frameIndex == 3)
    #expect(await pipeline.lastFramePlan.keptDraw == .whole(reason: .invalidated))
    let fb = await pipeline.framebuffer()
    #expect(fb.pixel(x: 8, y: 8).r > 200)
    #expect(fb.pixel(x: 32, y: 8).r > 150)
  }
}

extension SerenaRuntimeSurfaceTests {
  private static func makeBoxScene(width: Float, height: Float, boxX: Float) -> NodeDescriptor {
    NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(width), height: .points(height)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 16, left: boxX),
            width: .points(40),
            height: .points(40)
          ),
          visual: NodeVisual(background: Color.srgb(red: 0.1, green: 0.85, blue: 0.3))
        )
      ]
    )
  }

  private static func makeSpringScene(boxX: Float, includeBadge: Bool) -> NodeDescriptor {
    var children: [NodeDescriptor] = [
      NodeDescriptor(
        id: 2,
        key: "mover",
        style: CompactStyle(
          position: .absolute,
          insets: PositionInsets(top: 20, left: boxX),
          width: .points(40),
          height: .points(40)
        ),
        visual: NodeVisual(background: Color.srgb(red: 0.2, green: 0.7, blue: 0.9)),
        motion: .spring(.snappy)
      )
    ]
    if includeBadge {
      children.append(
        NodeDescriptor(
          id: 3,
          key: "badge",
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 10, left: 10),
            width: .points(24),
            height: .points(24)
          ),
          visual: NodeVisual(background: Color(red: 1, green: 0.2, blue: 0.2, alpha: 1)),
          transition: Transition(
            opacity: 0.0,
            enterCurve: .linear(duration: 0.15),
            exitCurve: .linear(duration: 0.2)
          )
        )
      )
    }
    return NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(240), height: .points(100)),
      visual: NodeVisual(background: .black),
      children: children
    )
  }

  private static func makeScrollScene() -> NodeDescriptor {
    var rows: [NodeDescriptor] = []
    for idx in 0..<5 {
      let red: Float = idx.isMultiple(of: 2) ? 0.0 : 1.0
      let green: Float = idx.isMultiple(of: 2) ? 1.0 : 0.0
      let color = Color(red: red, green: green, blue: 0.4, alpha: 1.0)
      rows.append(
        NodeDescriptor(
          id: NodeID(UInt64(100 + idx)),
          style: CompactStyle(width: .points(120), height: .points(50), flexShrink: 0),
          visual: NodeVisual(background: color)
        )
      )
    }
    return NodeDescriptor(
      id: 1,
      style: CompactStyle(direction: .column, width: .points(120), height: .points(100)),
      visual: NodeVisual(background: .black, clipToBounds: true),
      scrollEnabled: true,
      scrollAxisLock: .vertical,
      children: rows
    )
  }

  private static func makeTextScene(text: String, width: Float, height: Float) -> NodeDescriptor {
    NodeDescriptor(
      id: 1,
      style: CompactStyle(
        direction: .column,
        alignItems: .start,
        padding: .all(8),
        width: .points(width),
        height: .points(height)
      ),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          text: (text, TextStyle(fontSize: 18, color: .white))
        )
      ]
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
