import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@Suite("Phase 9 SerenaRuntime Media, ClipFade, & Span Edge Tests")
struct SerenaRuntimeMediaEdgeTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Mid-commit atlas eviction routes evicted sibling cleanly without cross-node corruption")
  func midCommitAtlasEvictionPreservesAllSiblingImages() async throws {
    let redFB = RGBA8Framebuffer(
      width: 40,
      height: 40,
      clear: RGBA8Pixel(r: 255, g: 0, b: 0, a: 255)
    )
    let blueFB = RGBA8Framebuffer(
      width: 40,
      height: 40,
      clear: RGBA8Pixel(r: 0, g: 0, b: 255, a: 255)
    )
    let redKey = ImageKey.from(bytes: redFB.bytes, targetWidth: 40, targetHeight: 40)
    let blueKey = ImageKey.from(bytes: blueFB.bytes, targetWidth: 40, targetHeight: 40)

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(110), height: .points(60)),
      visual: NodeVisual(background: .black),
      children: [
        MediaTestHelpers.makeImageChild(
          id: 10,
          origin: SIMD2(10, 10),
          size: SIMD2(40, 40),
          image: NodeImage(key: redKey, framebuffer: redFB, contentMode: .stretch, nearest: true)
        ),
        MediaTestHelpers.makeImageChild(
          id: 11,
          origin: SIMD2(60, 10),
          size: SIMD2(40, 40),
          image: NodeImage(key: blueKey, framebuffer: blueFB, contentMode: .stretch, nearest: true)
        ),
      ]
    )

    // 64x64 single-page atlas (16_384 bytes) forces the second 40x40 image to evict the first.
    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root,
      width: 110,
      height: 60,
      clearColor: .black,
      imageAtlasPageSize: 64,
      imageAtlasMaxBytes: 16_384
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)
    MediaTestHelpers.expectDominantRed(gpuFB.pixel(x: 30, y: 30))
    MediaTestHelpers.expectDominantBlue(gpuFB.pixel(x: 80, y: 30))
  }

  @Test("Oversized image, 0x0 image, truncated bytes, and shared ImageKey with distinct tint/mode")
  func oversizedInvalidAndSharedKeyImages() async throws {
    let root = Self.makeOversizedAndInvalidRoot()
    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root,
      width: 220,
      height: 60,
      clearColor: .black,
      imageAtlasPageSize: 64
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)
    // Oversized 64x64 image (exceeds 64-2 atlas limit) renders cleanly via standalone page.
    MediaTestHelpers.expectDominantRed(gpuFB.pixel(x: 15, y: 30))
    MediaTestHelpers.expectDominantGreen(gpuFB.pixel(x: 30, y: 30))
    MediaTestHelpers.expectDominantBlue(gpuFB.pixel(x: 45, y: 30))
    // 0x0 and truncated images remain safely suppressed (black background).
    #expect(gpuFB.pixel(x: 70, y: 20).r < 5 && gpuFB.pixel(x: 95, y: 20).r < 5)
    // Shared ImageKey renders independent red and blue tints on sibling nodes.
    MediaTestHelpers.expectDominantRed(gpuFB.pixel(x: 135, y: 30))
    MediaTestHelpers.expectDominantBlue(gpuFB.pixel(x: 185, y: 30))

    // Verify PresentedNodePayload strips visual.image pixel storage on @RenderActor.
    let session = await AppSession.start(
      width: 220,
      height: 60,
      clearColor: .black,
      preferNativeWebGPU: false,
      imageAtlasPageSize: 64
    )
    let commit = await session.buildCommit(root: root, viewport: SIMD2(220, 60), at: 0.0)
    #expect(commit.nodes.allSatisfy { $0.visual.image == nil })
  }

  @Test(
    "Nested clipped containers compose outer/inner clipFade & rounded radii with GPU/Ref parity")
  func nestedClipFadeAndRoundedRadiiComposition() async throws {
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(120)),
      visual: NodeVisual(
        background: .clear,
        cornerRadii: SIMD4(20, 20, 20, 20),
        clipToBounds: true,
        layer: .init(clipFade: SIMD4(20, 0, 20, 0))
      ),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 6, left: 6),
            width: .points(108),
            height: .points(108)
          ),
          visual: NodeVisual(
            background: .clear,
            cornerRadii: SIMD4(0, 12, 0, 12),
            clipToBounds: true,
            layer: .init(clipFade: SIMD4(12, 16, 12, 16))
          ),
          children: [
            NodeDescriptor(
              id: 3,
              style: CompactStyle(width: .points(108), height: .points(108)),
              visual: NodeVisual(background: .white)
            )
          ]
        )
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root,
      width: 120,
      height: 120,
      clearColor: .clear
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)

    // Outer 20px top-left corner cuts (7, 7) even though inner container has cornerRadii.x == 0!
    #expect(gpuFB.pixel(x: 7, y: 7).a == 0)
    // Inner top-right 12px corner also clips (113, 7).
    #expect(gpuFB.pixel(x: 113, y: 7).a == 0)
    // Interior is opaque; top/left/right/bottom fade edges ramp smoothly below 255.
    #expect(gpuFB.pixel(x: 60, y: 60).a == 255)
    #expect(gpuFB.pixel(x: 60, y: 10).a > 0 && gpuFB.pixel(x: 60, y: 10).a < 180)
    #expect(gpuFB.pixel(x: 12, y: 60).a > 0 && gpuFB.pixel(x: 12, y: 60).a < 180)
    #expect(gpuFB.pixel(x: 108, y: 60).a > 0 && gpuFB.pixel(x: 108, y: 60).a < 180)
  }

  @Test("Asymmetric 4-edge clipFade SIMD4(8, 24, 16, 32) matches expected edge widths on GPU & Ref")
  func asymmetricFourEdgeClipFade() async throws {
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(100)),
      visual: NodeVisual(
        background: .clear,
        clipToBounds: true,
        layer: .init(clipFade: SIMD4(8, 24, 16, 32))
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

    // Top=8px: halfway at y=4, opaque by y=9.
    #expect(gpuFB.pixel(x: 60, y: 4).a > 100 && gpuFB.pixel(x: 60, y: 4).a < 180)
    #expect(gpuFB.pixel(x: 60, y: 9).a == 255)
    // Right=24px: opaque at x=94, fading at x=108.
    #expect(gpuFB.pixel(x: 94, y: 50).a == 255)
    #expect(gpuFB.pixel(x: 108, y: 50).a > 90 && gpuFB.pixel(x: 108, y: 50).a < 170)
    // Bottom=16px: opaque at y=82, fading at y=92.
    #expect(gpuFB.pixel(x: 60, y: 82).a == 255)
    #expect(gpuFB.pixel(x: 60, y: 92).a > 90 && gpuFB.pixel(x: 60, y: 92).a < 170)
    // Left=32px: fading at x=16, opaque by x=33.
    #expect(gpuFB.pixel(x: 16, y: 50).a > 90 && gpuFB.pixel(x: 16, y: 50).a < 170)
    #expect(gpuFB.pixel(x: 33, y: 50).a == 255)
  }

  @Test(
    "Multi-line wrapped textSpans render across lines and display: .none suppresses spans & images")
  func multiLineWrappedTextSpansAndDisplayNoneSuppression() async throws {
    let text = "alpha beta gamma delta"
    let baseStyle = TextStyle(fontSize: 20, weight: .regular, color: .white)
    let red = Color.srgb(red: 0.95, green: 0.15, blue: 0.15)
    let green = Color.srgb(red: 0.15, green: 0.95, blue: 0.25)
    let spans: [TextSpan] = [
      TextSpan(range: 0..<5, color: red, weight: .bold),
      TextSpan(range: 17..<22, color: green, weight: .bold),
    ]

    let wrappedRoot = NodeDescriptor(
      id: 1,
      style: CompactStyle(
        direction: .column,
        alignItems: .start,
        padding: .all(8),
        width: .points(110),
        height: .points(110)
      ),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(94)),
          text: (text, baseStyle),
          textSpans: spans
        )
      ]
    )
    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: wrappedRoot,
      width: 110,
      height: 110,
      clearColor: .black
    )
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 2).maxChannelDelta <= 2)

    let redY = Self.yRangeOfMatchingPixels(in: gpuFB) { px in
      px.r > 150 && px.g < 70 && px.b < 70
    }
    let greenY = Self.yRangeOfMatchingPixels(in: gpuFB) { px in
      px.g > 150 && px.r < 70 && px.b < 70
    }
    #expect(redY != nil && greenY != nil)
    if let rY = redY, let gY = greenY {
      // "delta" wrapped onto a strictly lower line than "alpha".
      #expect(gY.lowerBound > rY.upperBound)
    }

    // display: .none suppresses both NodeImage and rich textSpans completely.
    let imgFB = RGBA8Framebuffer(width: 16, height: 16, clear: .white)
    let imgKey = ImageKey.from(bytes: imgFB.bytes, targetWidth: 16, targetHeight: 16)
    let hiddenRoot = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(60)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(display: .none, width: .points(100), height: .points(40)),
          visual: NodeVisual(content: .init(image: NodeImage(key: imgKey, framebuffer: imgFB))),
          text: (text, baseStyle),
          textSpans: spans
        )
      ]
    )
    let hiddenSession = await AppSession.start(
      width: 120,
      height: 60,
      clearColor: .black,
      preferNativeWebGPU: true
    )
    let hiddenCommit = await hiddenSession.buildCommit(
      root: hiddenRoot,
      viewport: SIMD2(120, 60),
      at: 0.0
    )
    #expect(hiddenCommit.atlasImagePages == nil)
    let hiddenPipe = await hiddenSession.pipeline
    await hiddenPipe.apply(hiddenCommit)
    _ = try await hiddenPipe.renderFrame(at: 0.0)
    #expect(await hiddenPipe.imageCount == 0)
    let hiddenFB = await hiddenPipe.framebuffer()
    #expect(hiddenFB.pixel(x: 20, y: 20) == .black)
  }
}

extension SerenaRuntimeMediaEdgeTests {
  private static func makeOversizedAndInvalidRoot() -> NodeDescriptor {
    let oversizedFB = MediaTestHelpers.makeHorizontalTriBandImage(width: 64, height: 64)
    let oversizedKey = ImageKey.from(bytes: oversizedFB.bytes, targetWidth: 64, targetHeight: 64)

    let emptyFB = RGBA8Framebuffer(width: 0, height: 0)
    let emptyKey = ImageKey(lo: 9_001, hi: 0)

    var truncatedFB = RGBA8Framebuffer(width: 16, height: 16, clear: .white)
    truncatedFB.bytes = [255, 0, 0]
    let truncatedKey = ImageKey(lo: 9_002, hi: 0)

    let iconFB = RGBA8Framebuffer(width: 16, height: 16, clear: .white)
    let iconKey = ImageKey.from(bytes: iconFB.bytes, targetWidth: 16, targetHeight: 16)

    return NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(220), height: .points(60)),
      visual: NodeVisual(background: .black),
      children: [
        MediaTestHelpers.makeImageChild(
          id: 20,
          origin: SIMD2(10, 10),
          size: SIMD2(40, 40),
          image: NodeImage(
            key: oversizedKey,
            framebuffer: oversizedFB,
            contentMode: .stretch,
            nearest: true
          )
        ),
        MediaTestHelpers.makeImageChild(
          id: 21,
          origin: SIMD2(60, 10),
          size: SIMD2(20, 20),
          image: NodeImage(key: emptyKey, framebuffer: emptyFB)
        ),
        MediaTestHelpers.makeImageChild(
          id: 22,
          origin: SIMD2(85, 10),
          size: SIMD2(20, 20),
          image: NodeImage(key: truncatedKey, framebuffer: truncatedFB)
        ),
        MediaTestHelpers.makeImageChild(
          id: 23,
          origin: SIMD2(115, 10),
          size: SIMD2(40, 40),
          image: NodeImage(
            key: iconKey,
            framebuffer: iconFB,
            contentMode: .fit,
            tint: Color.srgb(red: 1.0, green: 0.0, blue: 0.0)
          )
        ),
        MediaTestHelpers.makeImageChild(
          id: 24,
          origin: SIMD2(165, 10),
          size: SIMD2(40, 40),
          image: NodeImage(
            key: iconKey,
            framebuffer: iconFB,
            contentMode: .stretch,
            tint: Color.srgb(red: 0.0, green: 0.0, blue: 1.0)
          )
        ),
      ]
    )
  }

  private static func yRangeOfMatchingPixels(
    in fb: RGBA8Framebuffer,
    where predicate: (RGBA8Pixel) -> Bool
  ) -> ClosedRange<Int>? {
    var minY = Int.max
    var maxY = Int.min
    for y in 0..<fb.height {
      for x in 0..<fb.width where predicate(fb.pixel(x: x, y: y)) {
        minY = min(minY, y)
        maxY = max(maxY, y)
      }
    }
    guard minY <= maxY else {
      return nil
    }
    return minY...maxY
  }
}
