import SerenaCore
import SerenaGPU
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@Suite("Image atlas texture replacement")
struct ImageAtlasGrowthTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Growing a page retains image and color glyph texels and an unrelated isolated layer")
  @AppActor
  func growthMatchesFixedReference() async throws {
    let gpu = await AppSession.start(width: 160, height: 80, preferNativeWebGPU: true)
    if GPUTestEnvironment.requiresGPU { #expect(await gpu.isUsingHardwareGPU) }
    // Explicitly request the default size for an independent fixed-size packing oracle.
    let ref = await AppSession.start(
      width: 160, height: 80, preferNativeWebGPU: false, imageAtlasPageSize: 2_048
    )
    let face = try ColorEmojiFixture.makeSbixEmojiFace()
    gpu.registerFallbackFont(face)
    ref.registerFallbackFont(face)
    var previous: RGBA8Framebuffer?
    for frame in 0...2 {
      let root = makeScene(expanded: frame > 0)
      let actual = try await render(gpu, root: root, frame: frame, fixed: false)
      let expected = try await render(ref, root: root, frame: frame, fixed: true)
      let diff = PixelDiff.compare(actual, expected, channelTolerance: 2)
      #expect(diff.maxChannelDelta <= 2, "Frame \(frame) delta \(diff.maxChannelDelta)")
      MediaTestHelpers.expectDominantRed(actual.pixel(x: 8, y: 24))
      MediaTestHelpers.expectDominantGreen(actual.pixel(x: 28, y: 24))
      MediaTestHelpers.expectDominantBlue(actual.pixel(x: 48, y: 24))
      #expect(actual.pixel(x: 108, y: 24).r > 150)
      let cyan = MediaTestHelpers.xRangeOfMatchingPixels(in: actual) { pixel in
        pixel.r < 70 && pixel.g > 180 && pixel.b > 200
      }
      #expect(cyan != nil)
      if frame == 0 {
        #expect(actual.pixel(x: 140, y: 64) == .black)
      } else {
        // Sample all three bands, including texels beyond the initial 64-row texture.
        MediaTestHelpers.expectDominantRed(actual.pixel(x: 140, y: 16))
        MediaTestHelpers.expectDominantGreen(actual.pixel(x: 140, y: 40))
        MediaTestHelpers.expectDominantBlue(actual.pixel(x: 140, y: 64))
      }
      if let previous {
        #expect(previous.pixel(x: 108, y: 24) == actual.pixel(x: 108, y: 24))
        if frame == 2 { #expect(PixelDiff.compare(previous, actual).mismatchedPixels == 0) }
      }
      previous = actual
    }
  }

  @AppActor
  private func render(
    _ session: AppSession, root: NodeDescriptor, frame: Int, fixed: Bool
  ) async throws -> RGBA8Framebuffer {
    let time = Double(frame) * 0.016
    let commit = session.buildCommit(
      root: root, viewport: SIMD2(160, 80), at: time, animateInsertions: false
    )
    let pages = commit.atlasImagePages
    if frame == 2 {
      #expect(pages == nil)
    } else {
      #expect(pages?.count == 1 && pages?.first?.width == 2_048)
      #expect(pages?.first?.height == (fixed ? 2_048 : (frame == 0 ? 64 : 128)))
    }
    let pipeline = session.pipeline
    await pipeline.apply(commit)
    let stats = try await pipeline.renderFrame(at: time)
    #expect(await pipeline.imageCount == 1)
    let plan = await pipeline.lastFramePlan
    if frame == 2 {
      #expect(plan.skippedRedraw && stats.damageRectCount == 0)
    } else {
      #expect(!plan.skippedRedraw && plan.layerPlan.hasIsolatedLayers)
    }
    return await pipeline.framebuffer()
  }

  private func makeScene(expanded: Bool) -> NodeDescriptor {
    let first = MediaTestHelpers.makeHorizontalTriBandImage(width: 48, height: 32)
    var children = [
      MediaTestHelpers.makeImageChild(
        id: 2, origin: SIMD2(4, 8), size: SIMD2(48, 32),
        image: NodeImage(key: ImageKey(lo: 1, hi: 0), framebuffer: first, nearest: true)
      ),
      NodeDescriptor(
        id: 3,
        style: CompactStyle(
          position: .absolute, insets: PositionInsets(top: 12, left: 60),
          width: .points(36), height: .points(48)
        ),
        text: ("\u{1F600}", TextStyle(fontFamily: "Inter", fontSize: 20, color: .white))
      ),
      NodeDescriptor(
        id: 4,
        style: CompactStyle(
          position: .absolute, insets: PositionInsets(top: 8, left: 100),
          width: .points(20), height: .points(32)
        ),
        visual: NodeVisual(background: .white, opacity: 0.75, layerIsolation: true)
      ),
    ]
    if expanded {
      let tall = MediaTestHelpers.makeVerticalTriBandImage(width: 24, height: 64)
      children.append(
        MediaTestHelpers.makeImageChild(
          id: 5, origin: SIMD2(128, 8), size: SIMD2(24, 64),
          image: NodeImage(key: ImageKey(lo: 2, hi: 0), framebuffer: tall, nearest: true)
        )
      )
    }
    return NodeDescriptor(
      id: 1, style: CompactStyle(width: .points(160), height: .points(80)),
      visual: NodeVisual(background: .black), children: children
    )
  }
}
