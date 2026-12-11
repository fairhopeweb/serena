import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@Suite("Phase 9 SerenaGPU Bounded Image Atlas Tests")
struct SerenaGPUImageAtlasTests {
  @Test(
    "30 in-place same-size image replacements keep imageCount == 1 with GPU/Ref parity",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func thirtyInPlaceImageReplacementsStayBounded() throws {
    let clear = SIMD4<Float>(0.02, 0.03, 0.05, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(
      width: 96,
      height: 48,
      clearColor: clear
    )
    var ref = SerenaRefBackend(width: 96, height: 48, clearColor: clear)

    let initial = Self.makeSolidImage(
      width: 16,
      height: 16,
      pixel: RGBA8Pixel(r: 20, g: 40, b: 60, a: 255)
    )
    #expect(gpu.registerImage(initial) == 0 && ref.registerImage(initial) == 0)
    #expect(gpu.imageCount == 1 && ref.imageCount == 1)

    let globals = GlobalsUniform(viewport: SIMD2(96, 48))
    let inst = [
      GPUInstance.image(
        rect: SIMD4(4, 4, 40, 40),
        uv: SIMD4(0, 0, 16, 16),
        pageIndex: 0,
        nearest: true
      )
    ]

    for step in 1...30 {
      let r = UInt8(min(step * 8, 255))
      let g = UInt8(max(255 - step * 8, 0))
      let b = UInt8((step * 17) & 0xFF)
      let updated = Self.makeSolidImage(
        width: 16,
        height: 16,
        pixel: RGBA8Pixel(r: r, g: g, b: b, a: 255)
      )
      gpu.replaceImage(at: 0, updated)
      ref.replaceImage(at: 0, updated)
      #expect(gpu.imageCount == 1 && ref.imageCount == 1)

      let diff = try gpu.submitAndVerifyParity(
        against: &ref,
        globals: globals,
        instances: inst.span,
        channelTolerance: 2
      )
      #expect(diff.maxChannelDelta <= 2)
      #expect(gpu.lastFramePlan.frameIndex == UInt64(step))
      let sampled = gpu.framebuffer.pixel(x: 20, y: 20)
      #expect(abs(Int(sampled.r) - Int(r)) <= 2)
      #expect(abs(Int(sampled.g) - Int(g)) <= 2)
      #expect(abs(Int(sampled.b) - Int(b)) <= 2)
    }
  }

  @Test(
    "Image page resize replacement, multi-page append, and truncate match SerenaRef",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func imagePageResizeAppendAndTruncateParity() throws {
    let clear = SIMD4<Float>(0.02, 0.03, 0.05, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(
      width: 96,
      height: 48,
      clearColor: clear
    )
    var ref = SerenaRefBackend(width: 96, height: 48, clearColor: clear)

    let page0 = Self.makeSolidImage(
      width: 16,
      height: 16,
      pixel: RGBA8Pixel(r: 20, g: 40, b: 60, a: 255)
    )
    #expect(gpu.registerImage(page0) == 0 && ref.registerImage(page0) == 0)

    let resized = Self.makeSolidImage(
      width: 32,
      height: 32,
      pixel: RGBA8Pixel(r: 230, g: 180, b: 40, a: 255)
    )
    gpu.replaceImage(at: 0, resized)
    ref.replaceImage(at: 0, resized)
    #expect(gpu.imageCount == 1 && ref.imageCount == 1)

    let globals = GlobalsUniform(viewport: SIMD2(96, 48))
    let instResized = GPUInstance.image(
      rect: SIMD4(4, 4, 40, 40),
      uv: SIMD4(0, 0, 32, 32),
      pageIndex: 0,
      nearest: true
    )
    let dResized = try gpu.submitAndVerifyParity(
      against: &ref,
      globals: globals,
      instances: [instResized].span,
      channelTolerance: 2
    )
    #expect(dResized.maxChannelDelta <= 2)
    #expect(gpu.framebuffer.pixel(x: 20, y: 20).r > 220)

    let page1 = Self.makeSolidImage(
      width: 16,
      height: 16,
      pixel: RGBA8Pixel(r: 40, g: 220, b: 240, a: 255)
    )
    #expect(gpu.registerImage(page1) == 1 && ref.registerImage(page1) == 1)
    #expect(gpu.imageCount == 2 && ref.imageCount == 2)

    let instTwo = [
      instResized,
      GPUInstance.image(
        rect: SIMD4(52, 4, 40, 40),
        uv: SIMD4(0, 0, 16, 16),
        pageIndex: 1,
        nearest: true
      ),
    ]
    let dTwo = try gpu.submitAndVerifyParity(
      against: &ref,
      globals: globals,
      instances: instTwo.span,
      channelTolerance: 2
    )
    #expect(dTwo.maxChannelDelta <= 2)
    #expect(gpu.framebuffer.pixel(x: 72, y: 20).b > 220)

    gpu.truncateImages(to: 1)
    ref.truncateImages(to: 1)
    #expect(gpu.imageCount == 1 && ref.imageCount == 1)

    gpu.truncateImages(to: 0)
    ref.truncateImages(to: 0)
    #expect(gpu.imageCount == 0 && ref.imageCount == 0)
  }

  @Test("Out-of-bounds image replace/truncate and empty image replacements stay safe in lockstep")
  func imageAtlasEdgeGuardsStaySafe() throws {
    let gpu = try SerenaGPUBackend(width: 32, height: 32, executionMode: .automatic)
    var ref = SerenaRefBackend(width: 32, height: 32)
    let sample = Self.makeSolidImage(width: 8, height: 8, pixel: .white)
    let empty = RGBA8Framebuffer(width: 0, height: 0)

    gpu.replaceImage(at: -1, sample)
    gpu.replaceImage(at: 0, sample)
    gpu.truncateImages(to: -4)
    gpu.truncateImages(to: 10)
    ref.replaceImage(at: -1, sample)
    ref.replaceImage(at: 0, sample)
    ref.truncateImages(to: -4)
    ref.truncateImages(to: 10)
    #expect(gpu.imageCount == 0 && ref.imageCount == 0)

    _ = gpu.registerImage(sample)
    _ = ref.registerImage(sample)
    gpu.replaceImage(at: 0, empty)
    ref.replaceImage(at: 0, empty)
    #expect(gpu.imageCount == 1 && ref.imageCount == 1)

    let globals = GlobalsUniform(viewport: SIMD2(32, 32))
    let inst = [
      GPUInstance.image(rect: SIMD4(0, 0, 32, 32), uv: SIMD4(0, 0, 8, 8), pageIndex: 0)
    ]
    let diff = try gpu.submitAndVerifyParity(
      against: &ref,
      globals: globals,
      instances: inst.span,
      channelTolerance: 1
    )
    #expect(diff.maxChannelDelta <= 1)

    gpu.replaceImage(at: 0, sample)
    ref.replaceImage(at: 0, sample)
    let restoredDiff = try gpu.submitAndVerifyParity(
      against: &ref,
      globals: globals,
      instances: inst.span,
      channelTolerance: 1
    )
    #expect(restoredDiff.maxChannelDelta <= 1)
    #expect(gpu.framebuffer.pixel(x: 16, y: 16) == .white)
  }

  @Test(
    "Replacing dummy slot with 1x1 image allocates new texture leaving other dummy slots clear",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func replacingDummySlotWith1x1LeavesOtherDummySlotsUntouched() throws {
    let gpu = try HardwareTestEnv.makeHardwareBackend(
      width: 48,
      height: 24,
      clearColor: .zero
    )
    var ref = SerenaRefBackend(width: 48, height: 24, clearColor: .zero)
    let empty = RGBA8Framebuffer(width: 0, height: 0)

    // Register two dummy slots (both backed by dummyImageTexture on GPU).
    #expect(gpu.registerImage(empty) == 0 && ref.registerImage(empty) == 0)
    #expect(gpu.registerImage(empty) == 1 && ref.registerImage(empty) == 1)

    // Replace slot 0 with a 1x1 bright red image (same 1x1 dims as dummyImageTexture!).
    let oneByOneRed = Self.makeSolidImage(
      width: 1,
      height: 1,
      pixel: RGBA8Pixel(r: 255, g: 0, b: 0, a: 255)
    )
    gpu.replaceImage(at: 0, oneByOneRed)
    ref.replaceImage(at: 0, oneByOneRed)

    let globals = GlobalsUniform(viewport: SIMD2(48, 24))
    let instances = [
      GPUInstance.image(
        rect: SIMD4(2, 2, 20, 20),
        uv: SIMD4(0, 0, 1, 1),
        pageIndex: 0,
        nearest: true
      ),
      GPUInstance.image(
        rect: SIMD4(26, 2, 20, 20),
        uv: SIMD4(0, 0, 1, 1),
        pageIndex: 1,
        nearest: true
      ),
    ]
    let diff = try gpu.submitAndVerifyParity(
      against: &ref,
      globals: globals,
      instances: instances.span,
      channelTolerance: 1
    )
    #expect(diff.maxChannelDelta <= 1)
    // Slot 0 renders bright red; slot 1 remains untouched transparent clear!
    #expect(gpu.framebuffer.pixel(x: 12, y: 12) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(gpu.framebuffer.pixel(x: 36, y: 12) == .clear)
  }

  private static func makeSolidImage(
    width: Int,
    height: Int,
    pixel: RGBA8Pixel
  ) -> RGBA8Framebuffer {
    RGBA8Framebuffer(width: width, height: height, clear: pixel)
  }
}
