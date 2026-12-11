import SerenaCore
import Testing

@testable import SerenaRender

@Suite("NullRenderPipelineBackend & ContactStripComposer")
struct NullBackendAndContactStripTests {
  @Test("NullRenderPipelineBackend clears framebuffer, tracks resources, and validates viewports")
  func nullBackendBasics() throws {
    let red = SIMD4<Float>(1.0, 0.0, 0.0, 1.0)
    let backend = NullRenderPipelineBackend(width: 16, height: 12, clearColor: red)

    #expect(!backend.isUsingHardwareGPU)
    #expect(backend.activeAdapterInfo == nil)
    #expect(backend.adapterInfo.backendKind == .softwareReference)
    #expect(backend.framebuffer.width == 16)
    #expect(backend.framebuffer.height == 12)
    #expect(backend.framebuffer.pixel(x: 0, y: 0) == RGBA8Framebuffer.encodeSRGB(red))

    // Image & glyph page registration, replacement, and truncation.
    let img = RGBA8Framebuffer(width: 2, height: 2, clear: .white)
    #expect(backend.registerImage(img) == 0)
    #expect(backend.registerImage(img) == 1)
    #expect(backend.imageCount == 2)
    backend.replaceImage(at: 1, img)
    #expect(backend.imageCount == 2)
    backend.truncateImages(to: 1)
    #expect(backend.imageCount == 1)

    let page = GlyphPage(width: 8, height: 8, bytes: [UInt8](repeating: 0, count: 64))
    #expect(backend.registerGlyphPage(page) == 0)
    #expect(backend.registerGlyphPage(page) == 1)
    #expect(backend.glyphPageCount == 2)
    backend.truncateGlyphPages(to: 0)
    #expect(backend.glyphPageCount == 0)

    // Submit updates clear color, resizes framebuffer, and updates plan & timings.
    let blue = SIMD4<Float>(0.0, 0.0, 1.0, 1.0)
    backend.clearColor = blue
    let instances = [GPUInstance.roundedRect(rect: SIMD4(0, 0, 8, 8), fill: .red)]
    try backend.submit(
      globals: GlobalsUniform(viewport: SIMD2(24, 10)),
      instances: instances.span
    )
    #expect(backend.framebuffer.width == 24)
    #expect(backend.framebuffer.height == 10)
    #expect(backend.framebuffer.pixel(x: 5, y: 5) == RGBA8Framebuffer.encodeSRGB(blue))
    #expect(backend.lastFramePlan.frameIndex == 1)
    #expect(backend.lastSubmitTimings.instanceCount == 1)

    try backend.submitWithoutReadback(
      globals: GlobalsUniform(viewport: SIMD2(24, 10)),
      instances: instances.span
    )
    #expect(backend.lastFramePlan.frameIndex == 2)

    // Invalid viewport throws .invalidViewport; native surface throws .surfaceError.
    #expect(throws: SerenaGPUError.invalidViewport(width: -1, height: 10)) {
      try backend.submit(
        globals: GlobalsUniform(viewport: SIMD2(-1, 10)),
        instances: instances.span
      )
    }
    #expect(throws: SerenaGPUError.self) {
      _ = try backend.createSurfaceTarget(
        descriptor: .metalLayer(NativeSurfaceHandle(bitPattern: 0x1000)),
        width: 16,
        height: 16
      )
    }
  }

  @Test("NullRenderPipelineBackend handles extreme viewports, NaN/Inf, and Int.max indices safely")
  func nullBackendExtremeViewportsAndIndexBounds() throws {
    let backend = NullRenderPipelineBackend(width: 8, height: 8)
    let emptySpan = Span<GPUInstance>()

    // Huge finite floats clamp to 8_192 before Float->Int conversion without trapping.
    try backend.submitWithoutReadback(
      globals: GlobalsUniform(viewport: SIMD2(Float.greatestFiniteMagnitude, 1e30)),
      instances: emptySpan
    )
    #expect(backend.lastFramePlan.frameIndex == 1)

    try backend.submit(
      globals: GlobalsUniform(viewport: SIMD2(Float.greatestFiniteMagnitude, 0.0)),
      instances: emptySpan
    )
    #expect(backend.framebuffer.width == 8_192)
    #expect(backend.framebuffer.height == 0)

    // NaN, +Inf, -Inf, and negative dimensions throw .invalidViewport.
    for invalid in [
      SIMD2<Float>(.nan, 10),
      SIMD2<Float>(10, .nan),
      SIMD2<Float>(.infinity, 10),
      SIMD2<Float>(10, -.infinity),
      SIMD2<Float>(-0.5, 10),
    ] {
      #expect(throws: SerenaGPUError.self) {
        try backend.submitWithoutReadback(
          globals: GlobalsUniform(viewport: invalid),
          instances: emptySpan
        )
      }
    }

    // Negative and Int.max indices never trap or overflow resource counters.
    let img = RGBA8Framebuffer(width: 2, height: 2)
    let page = GlyphPage(width: 4, height: 4, bytes: [UInt8](repeating: 0, count: 16))
    backend.replaceImage(at: -1, img)
    backend.replaceImage(at: Int.max, img)
    #expect(backend.imageCount == 0)
    backend.replaceGlyphPage(at: -1, page)
    backend.replaceGlyphPage(at: Int.max, page)
    #expect(backend.glyphPageCount == 0)
  }

  @Test("ContactStripComposer tiles frames, fills cells, encodes PNG, and validates errors")
  func contactStripCompositionAndErrors() throws {
    let red = RGBA8Pixel(r: 220, g: 30, b: 30, a: 255)
    let green = RGBA8Pixel(r: 30, g: 220, b: 30, a: 255)
    let blue = RGBA8Pixel(r: 30, g: 30, b: 220, a: 255)
    let sep = RGBA8Pixel(r: 10, g: 10, b: 10, a: 255)
    let bg = RGBA8Pixel(r: 240, g: 240, b: 240, a: 255)

    let frames = [
      RGBA8Framebuffer(width: 4, height: 3, clear: red),
      RGBA8Framebuffer(width: 4, height: 3, clear: green),
      RGBA8Framebuffer(width: 4, height: 3, clear: blue),
    ]
    let sheet = try ContactStripComposer.compose(
      frames,
      columns: 2,
      separatorWidth: 1,
      includeOuterBorder: false,
      separatorColor: sep,
      backgroundColor: bg
    )
    // 2 cols x 2 rows of 4x3 with 1px separator => 9x7
    #expect(sheet.width == 9)
    #expect(sheet.height == 7)
    #expect(sheet.pixel(x: 0, y: 0) == red)
    #expect(sheet.pixel(x: 4, y: 0) == sep)
    #expect(sheet.pixel(x: 5, y: 0) == green)
    #expect(sheet.pixel(x: 0, y: 3) == sep)
    #expect(sheet.pixel(x: 0, y: 4) == blue)
    #expect(sheet.pixel(x: 5, y: 4) == bg)

    let pngBytes = try ContactStripComposer.encodePNG(frames, columns: 2, separatorWidth: 1)
    let decoded = try PNGCodec.decode(pngBytes)
    #expect(decoded.width == 9)
    #expect(decoded.height == 7)

    #expect(throws: ContactStripError.emptyFrames) {
      _ = try ContactStripComposer.compose([])
    }
    #expect(throws: ContactStripError.invalidFrameDimensions(width: 0, height: 4)) {
      _ = try ContactStripComposer.compose([RGBA8Framebuffer(width: 0, height: 4)])
    }
    #expect(
      throws: ContactStripError.mismatchedDimensions(
        expectedWidth: 4, expectedHeight: 3, actualWidth: 2, actualHeight: 3, frameIndex: 1
      )
    ) {
      _ = try ContactStripComposer.compose([
        RGBA8Framebuffer(width: 4, height: 3),
        RGBA8Framebuffer(width: 2, height: 3),
      ])
    }
  }
}
