import SerenaCore
import SerenaGPU
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@Suite("Phase 9 SerenaRuntime Media, Rich TextSpans, & Analytic ClipFade Tests")
struct SerenaRuntimeMediaAndSpansTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("NodeImage .stretch/.fit/.fill, tinted SVG icon, & rounded corners match SerenaRef")
  func nodeImageModesTintedSVGAndRoundedCorners() async throws {
    let triBand = MediaTestHelpers.makeHorizontalTriBandImage(width: 32, height: 16)
    let triKey = ImageKey.from(bytes: triBand.bytes, targetWidth: 32, targetHeight: 16)

    let svgMarkup = #"""
      <svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24">
        <circle cx="12" cy="12" r="9" fill="#ffffff"/>
      </svg>
      """#
    let svgFB = try SVGRasterizer.rasterize(Array(svgMarkup.utf8), targetSize: (24, 24))
    let svgKey = ImageKey.from(bytes: Array(svgMarkup.utf8), targetWidth: 24, targetHeight: 24)
    let tintColor = Color.srgb(red: 0.15, green: 0.55, blue: 1.0)

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(260), height: .points(60)),
      visual: NodeVisual(background: .black),
      children: [
        MediaTestHelpers.makeImageChild(
          id: 10,
          origin: SIMD2(10, 10),
          size: SIMD2(40, 40),
          image: NodeImage(key: triKey, framebuffer: triBand, contentMode: .stretch, nearest: true)
        ),
        MediaTestHelpers.makeImageChild(
          id: 11,
          origin: SIMD2(60, 10),
          size: SIMD2(40, 40),
          image: NodeImage(key: triKey, framebuffer: triBand, contentMode: .fit, nearest: true)
        ),
        MediaTestHelpers.makeImageChild(
          id: 12,
          origin: SIMD2(110, 10),
          size: SIMD2(40, 40),
          image: NodeImage(key: triKey, framebuffer: triBand, contentMode: .fill, nearest: true)
        ),
        MediaTestHelpers.makeImageChild(
          id: 13,
          origin: SIMD2(160, 10),
          size: SIMD2(40, 40),
          image: NodeImage(key: svgKey, framebuffer: svgFB, contentMode: .fit, tint: tintColor)
        ),
        MediaTestHelpers.makeImageChild(
          id: 14,
          origin: SIMD2(210, 10),
          size: SIMD2(40, 40),
          image: NodeImage(key: triKey, framebuffer: triBand, contentMode: .stretch, nearest: true),
          cornerRadii: SIMD4(repeating: 14)
        ),
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root,
      width: 260,
      height: 60,
      clearColor: .black
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)
    Self.verifyFiveImageModes(in: gpuFB)
  }

  @Test("Tall NodeImage verifies vertical .fit pillarboxing and vertical .fill cropping")
  func tallImageFitAndFillModes() async throws {
    let tall = MediaTestHelpers.makeVerticalTriBandImage(width: 16, height: 32)
    let tallKey = ImageKey.from(bytes: tall.bytes, targetWidth: 16, targetHeight: 32)

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(110), height: .points(60)),
      visual: NodeVisual(background: .black),
      children: [
        MediaTestHelpers.makeImageChild(
          id: 20,
          origin: SIMD2(10, 10),
          size: SIMD2(40, 40),
          image: NodeImage(key: tallKey, framebuffer: tall, contentMode: .fit, nearest: true)
        ),
        MediaTestHelpers.makeImageChild(
          id: 21,
          origin: SIMD2(60, 10),
          size: SIMD2(40, 40),
          image: NodeImage(key: tallKey, framebuffer: tall, contentMode: .fill, nearest: true)
        ),
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root,
      width: 110,
      height: 60,
      clearColor: .black
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)

    #expect(gpuFB.pixel(x: 12, y: 30).r < 5 && gpuFB.pixel(x: 47, y: 30).r < 5)
    MediaTestHelpers.expectDominantRed(gpuFB.pixel(x: 30, y: 15))
    MediaTestHelpers.expectDominantGreen(gpuFB.pixel(x: 30, y: 30))
    MediaTestHelpers.expectDominantBlue(gpuFB.pixel(x: 30, y: 45))

    MediaTestHelpers.expectDominantGreen(gpuFB.pixel(x: 63, y: 13))
    MediaTestHelpers.expectDominantGreen(gpuFB.pixel(x: 80, y: 30))
    MediaTestHelpers.expectDominantGreen(gpuFB.pixel(x: 97, y: 47))
  }

  @Test("Bounded imageCount across 30 in-place updates, steady skip, and page truncation")
  func boundedImageCountAcrossThirtyUpdatesAndTruncate() async throws {
    let session = await AppSession.start(
      width: 64,
      height: 64,
      clearColor: .black,
      preferNativeWebGPU: true
    )
    if GPUTestEnvironment.requiresGPU {
      #expect(await session.isUsingHardwareGPU)
    }
    let pipeline = await session.pipeline

    var lastImage: NodeImage?
    for step in 1...30 {
      let r = UInt8(min(step * 8, 255))
      let g = UInt8(max(255 - step * 7, 0))
      let b = UInt8((step * 11) & 0xFF)
      let fb = RGBA8Framebuffer(width: 16, height: 16, clear: RGBA8Pixel(r: r, g: g, b: b, a: 255))
      let image = NodeImage(
        key: ImageKey(lo: UInt64(step), hi: 0, targetWidth: 16, targetHeight: 16),
        framebuffer: fb,
        contentMode: .stretch,
        nearest: true
      )
      lastImage = image
      let root = NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(64), height: .points(64)),
        visual: NodeVisual(content: .init(image: image))
      )
      await session.commit(root: root, viewport: SIMD2(64, 64), at: Double(step) * 0.016)
      _ = try await pipeline.renderFrame(at: Double(step) * 0.016)

      #expect(await pipeline.imageCount == 1)
      #expect(await pipeline.lastFramePlan.frameIndex == UInt64(step))
      let px = await pipeline.framebuffer().pixel(x: 32, y: 32)
      #expect(abs(Int(px.r) - Int(r)) <= 2 && abs(Int(px.g) - Int(g)) <= 2)
    }

    if let steadyImage = lastImage {
      let steadyRoot = NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(64), height: .points(64)),
        visual: NodeVisual(content: .init(image: steadyImage))
      )
      let steadyCommit = await session.buildCommit(
        root: steadyRoot,
        viewport: SIMD2(64, 64),
        at: 31.0 * 0.016
      )
      #expect(steadyCommit.atlasImagePages == nil)
      await pipeline.apply(steadyCommit)
      let stats = try await pipeline.renderFrame(at: 31.0 * 0.016)
      #expect(await pipeline.imageCount == 1 && stats.damageRectCount == 0)
      #expect(await pipeline.lastFramePlan.skippedRedraw)
    }

    let rect = LayoutRect(x: 0, y: 0, width: 64, height: 64)
    let page = RGBA8Framebuffer(width: 16, height: 16, clear: .white)
    await pipeline.apply(
      MediaTestHelpers.makeImagePagesCommit(id: 32, rect: rect, pages: [page, page])
    )
    _ = try await pipeline.renderFrame(at: 32.0 * 0.016)
    #expect(await pipeline.imageCount == 2)
    #expect(await pipeline.lastFramePlan.frameIndex == 32)

    await pipeline.apply(MediaTestHelpers.makeImagePagesCommit(id: 33, rect: rect, pages: []))
    _ = try await pipeline.renderFrame(at: 33.0 * 0.016)
    #expect(await pipeline.imageCount == 0)
    #expect(await pipeline.lastFramePlan.frameIndex == 33)
  }

  @Test("Rich NodeDescriptor.textSpans renders distinct colors and preserves exact space advances")
  func richTextSpansColorsAndSpaceAdvances() async throws {
    let baseStyle = TextStyle(fontSize: 24, weight: .regular, color: .white)
    let magenta = Color.srgb(red: 0.95, green: 0.15, blue: 0.85)
    let cyan = Color.srgb(red: 0.15, green: 0.9, blue: 0.95)
    let amber = Color.srgb(red: 0.98, green: 0.78, blue: 0.1)
    let spans: [TextSpan] = [
      TextSpan(range: 0..<3, color: magenta, weight: .bold),
      TextSpan(range: 4..<5, color: cyan, weight: .regular),
      TextSpan(range: 6..<7, color: .white, weight: .regular),
      TextSpan(range: 8..<10, color: amber, weight: .bold),
    ]
    let root = MediaTestHelpers.makeTextRoot(
      text: "let x = 42",
      style: baseStyle,
      spans: spans,
      width: 280
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root,
      width: 280,
      height: 64,
      clearColor: .black
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)

    let measureSession = await AppSession.start(
      width: 280,
      height: 64,
      clearColor: .black,
      preferNativeWebGPU: false
    )
    await measureSession.commit(root: root, viewport: SIMD2(280, 64), at: 0.0)
    let spacedWidth = await measureSession.lastLayoutRect(for: 2)?.width ?? 0
    let compactRoot = MediaTestHelpers.makeTextRoot(
      text: "letx=42",
      style: baseStyle,
      spans: [],
      width: 280
    )
    await measureSession.commit(root: compactRoot, viewport: SIMD2(280, 64), at: 0.02)
    let compactWidth = await measureSession.lastLayoutRect(for: 2)?.width ?? 0
    #expect(spacedWidth > compactWidth + 8.0)

    let magentaRange = MediaTestHelpers.xRangeOfMatchingPixels(in: gpuFB) { px in
      px.r > 160 && px.b > 140 && px.g < 90
    }
    let cyanRange = MediaTestHelpers.xRangeOfMatchingPixels(in: gpuFB) { px in
      px.g > 150 && px.b > 160 && px.r < 90
    }
    let amberRange = MediaTestHelpers.xRangeOfMatchingPixels(in: gpuFB) { px in
      px.r > 170 && px.g > 120 && px.b < 70
    }
    #expect(magentaRange != nil && cyanRange != nil && amberRange != nil)
    if let m = magentaRange, let c = cyanRange, let a = amberRange {
      #expect(m.upperBound + 3 < c.lowerBound)
      #expect(c.upperBound + 3 < a.lowerBound)
    }
  }

  @Test("Bold TextSpan differs from regular glyphs and span-only updates dirty retained layout")
  func boldTextSpanGlyphDiffAndSpanOnlyDirtying() async throws {
    let baseStyle = TextStyle(fontSize: 24, weight: .regular, color: .white)
    let magenta = Color.srgb(red: 0.95, green: 0.15, blue: 0.85)
    let regularRoot = MediaTestHelpers.makeTextRoot(
      text: "let",
      style: baseStyle,
      spans: [TextSpan(range: 0..<3, color: magenta)],
      width: 160
    )
    let boldRoot = MediaTestHelpers.makeTextRoot(
      text: "let",
      style: baseStyle,
      spans: [TextSpan(range: 0..<3, color: magenta, weight: .bold)],
      width: 160
    )
    let (regFB, _) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: regularRoot,
      width: 160,
      height: 64,
      clearColor: .black
    )
    let (boldFB, _) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: boldRoot,
      width: 160,
      height: 64,
      clearColor: .black
    )
    #expect(PixelDiff.compare(regFB, boldFB, channelTolerance: 0).mismatchedPixels > 20)

    let session = await AppSession.start(
      width: 240,
      height: 80,
      clearColor: .black,
      preferNativeWebGPU: false
    )
    await session.commit(
      root: MediaTestHelpers.makeTextRoot(
        text: "let",
        style: baseStyle,
        spans: [TextSpan(range: 0..<3, fontSize: 16)],
        width: 240
      ),
      viewport: SIMD2(240, 80),
      at: 0.0
    )
    let smallW = await session.lastLayoutRect(for: 2)?.width ?? 0
    await session.commit(
      root: MediaTestHelpers.makeTextRoot(
        text: "let",
        style: baseStyle,
        spans: [TextSpan(range: 0..<3, fontSize: 36)],
        width: 240
      ),
      viewport: SIMD2(240, 80),
      at: 0.02
    )
    let largeW = await session.lastLayoutRect(for: 2)?.width ?? 0
    #expect(largeW > smallW * 1.5)
  }
}

extension SerenaRuntimeMediaAndSpansTests {
  @Test("Analytic GPU clipFade ramps smoothly across top & bottom 20px edges on GPU and SerenaRef")
  func analyticClipFadeTopAndBottomMonotonicity() async throws {
    let sanitized = NodeVisual(layer: .init(clipFade: SIMD4(-5, .nan, .infinity, 12)))
    #expect(sanitized.clipFade == SIMD4(0, 0, 0, 12))

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(100)),
      visual: NodeVisual(
        background: .clear,
        clipToBounds: true,
        layer: .init(clipFade: SIMD4(20, 0, 20, 0))
      ),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(120), height: .points(100)),
          visual: NodeVisual(background: .white)
        )
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root,
      width: 120,
      height: 100,
      clearColor: .clear
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)

    for fb in [gpuFB, refFB] {
      for y in 0..<20 {
        #expect(fb.pixel(x: 60, y: y).a <= fb.pixel(x: 60, y: y + 1).a)
      }
      #expect(fb.pixel(x: 60, y: 0).a < 10)
      #expect(fb.pixel(x: 60, y: 5).a < fb.pixel(x: 60, y: 10).a)
      #expect(fb.pixel(x: 60, y: 10).a < fb.pixel(x: 60, y: 15).a)
      #expect(fb.pixel(x: 60, y: 15).a < fb.pixel(x: 60, y: 20).a)
      #expect(fb.pixel(x: 60, y: 25).a == 255 && fb.pixel(x: 60, y: 75).a == 255)

      for y in 79..<99 {
        #expect(fb.pixel(x: 60, y: y).a >= fb.pixel(x: 60, y: y + 1).a)
      }
      #expect(fb.pixel(x: 60, y: 79).a > fb.pixel(x: 60, y: 84).a)
      #expect(fb.pixel(x: 60, y: 84).a > fb.pixel(x: 60, y: 89).a)
      #expect(fb.pixel(x: 60, y: 89).a > fb.pixel(x: 60, y: 94).a)
      #expect(fb.pixel(x: 60, y: 94).a > fb.pixel(x: 60, y: 99).a)
      #expect(fb.pixel(x: 60, y: 99).a < 10)
    }
  }

  @Test(
    "clipFade preserves continuous squircle clip radii at 2x scale and avoids layer double-fade")
  func clipFadePreservesSquircleRadiiAndIsolatedLayers() async throws {
    let squircleRoot = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(80), height: .points(80)),
      visual: NodeVisual(
        background: .clear,
        cornerRadii: SIMD4(repeating: -14),
        clipToBounds: true,
        layer: .init(clipFade: SIMD4(12, 0, 12, 0))
      ),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(80), height: .points(80)),
          visual: NodeVisual(background: .white, layerIsolation: true)
        )
      ]
    )
    let (gpu2x, ref2x) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: squircleRoot,
      width: 80,
      height: 80,
      scale: 2.0,
      clearColor: .clear
    )
    #expect(PixelDiff.compare(gpu2x, ref2x, channelTolerance: 2).maxChannelDelta <= 2)
    #expect(gpu2x.pixel(x: 2, y: 2).a == 0)
    #expect(gpu2x.pixel(x: 80, y: 12).a > 110 && gpu2x.pixel(x: 80, y: 12).a < 165)
    #expect(gpu2x.pixel(x: 80, y: 80).a == 255)
  }

  private static func verifyFiveImageModes(in fb: RGBA8Framebuffer) {
    MediaTestHelpers.expectDominantRed(fb.pixel(x: 15, y: 30))
    MediaTestHelpers.expectDominantGreen(fb.pixel(x: 30, y: 30))
    MediaTestHelpers.expectDominantBlue(fb.pixel(x: 45, y: 30))
    MediaTestHelpers.expectDominantRed(fb.pixel(x: 15, y: 12))

    #expect(fb.pixel(x: 80, y: 12).r < 5 && fb.pixel(x: 80, y: 12).g < 5)
    #expect(fb.pixel(x: 80, y: 47).r < 5 && fb.pixel(x: 80, y: 47).g < 5)
    MediaTestHelpers.expectDominantRed(fb.pixel(x: 65, y: 30))
    MediaTestHelpers.expectDominantGreen(fb.pixel(x: 80, y: 30))
    MediaTestHelpers.expectDominantBlue(fb.pixel(x: 95, y: 30))

    MediaTestHelpers.expectDominantGreen(fb.pixel(x: 113, y: 13))
    MediaTestHelpers.expectDominantGreen(fb.pixel(x: 130, y: 30))
    MediaTestHelpers.expectDominantGreen(fb.pixel(x: 147, y: 47))

    let iconCenter = fb.pixel(x: 180, y: 30)
    #expect(iconCenter.b > 220 && iconCenter.g > 100 && iconCenter.r < 70)
    let iconCorner = fb.pixel(x: 162, y: 12)
    #expect(iconCorner.r < 5 && iconCorner.g < 5 && iconCorner.b < 5)

    let roundedCorner = fb.pixel(x: 211, y: 11)
    #expect(roundedCorner.r < 5 && roundedCorner.g < 5 && roundedCorner.b < 5)
    MediaTestHelpers.expectDominantGreen(fb.pixel(x: 230, y: 30))
  }
}
