import Testing

@testable import SerenaMetal

#if SerenaMetal && (os(macOS) || os(iOS))
  import SerenaRef
#endif

@Suite("SerenaMetal Core Regressions")
struct MetalCoreRegressionTests {
  @Test("Scissor intersection handles negative origins, offscreen rects, and Int overflow")
  func scissorIntersectionMath() {
    let negOrigin = MetalRenderEncoder.intersectScissor(
      x: -4, y: -2, width: 7, height: 5, targetWidth: 8, targetHeight: 8)
    #expect(negOrigin == (0, 0, 3, 3))

    let offLeft = MetalRenderEncoder.intersectScissor(
      x: -20, y: 0, width: 10, height: 8, targetWidth: 16, targetHeight: 16)
    #expect(offLeft == (0, 0, 0, 0))

    let offRight = MetalRenderEncoder.intersectScissor(
      x: 20, y: 0, width: 10, height: 8, targetWidth: 16, targetHeight: 16)
    #expect(offRight == (0, 0, 0, 0))

    let ovOrigin = MetalRenderEncoder.intersectScissor(
      x: Int.max - 2, y: 0, width: 10, height: 8, targetWidth: 16, targetHeight: 16)
    #expect(ovOrigin == (0, 0, 0, 0))

    let ovWidth = MetalRenderEncoder.intersectScissor(
      x: 2, y: 3, width: Int.max, height: Int.max, targetWidth: 16, targetHeight: 12)
    #expect(ovWidth == (2, 3, 14, 9))

    let zeroSize = MetalRenderEncoder.intersectScissor(
      x: 1, y: 1, width: 0, height: -4, targetWidth: 16, targetHeight: 16)
    #expect(zeroSize == (0, 0, 0, 0))
  }

  @Test("CAMetalLayer format allow-list permits only BGRA8Unorm, BGRA8UnormSRGB, and RGBA16Float")
  func drawableFormatAllowList() {
    #expect(MetalLayerBridge.isSupportedDrawableFormat(.bgra8Unorm))
    #expect(MetalLayerBridge.isSupportedDrawableFormat(.bgra8UnormSRGB))
    #expect(MetalLayerBridge.isSupportedDrawableFormat(.rgba16Float))
    #expect(!MetalLayerBridge.isSupportedDrawableFormat(.rgba8Unorm))
    #expect(!MetalLayerBridge.isSupportedDrawableFormat(.rgba8UnormSRGB))
    #expect(!MetalLayerBridge.isSupportedDrawableFormat(.r8Unorm))
    #expect(!MetalLayerBridge.isSupportedDrawableFormat(.rgba32Uint))
  }

  #if SerenaMetal && (os(macOS) || os(iOS))
    @Test("Concurrent TaskGroup validateAllShaders safely populates shared MetalPipelineCache")
    func concurrentPipelineValidation() async throws {
      let ctx = try MetalContext()
      let counts = try await withThrowingTaskGroup(of: Int.self) { group in
        for _ in 0..<8 {
          group.addTask {
            try ctx.validateAllShaders().count
          }
        }
        var results: [Int] = []
        for try await count in group {
          results.append(count)
        }
        return results
      }
      #expect(counts.count == 8)
      for count in counts {
        #expect(count == 18)
      }
    }

    @Test("clearColor caches non-RGBA16Float formats and private RGBA8 readback uses blit fallback")
    func clearColorCachingAndPrivateBlitReadback() throws {
      let ctx = try MetalContext()
      let p1 = try ctx.pipelines.clearColor(pixelFormat: .rgba8Unorm)
      let p2 = try ctx.pipelines.clearColor(pixelFormat: .rgba8Unorm)
      #expect(p1 == p2)

      let privateTex = try MetalOwnedTexture(
        context: ctx, width: 8, height: 8, format: .rgba8Unorm,
        usage: [.renderTarget, .shaderRead], shared: false
      )
      let cmd = try MetalCommandBuffer(context: ctx)
      let enc = try cmd.beginRenderPass(target: privateTex, loadClear: true)
      enc.setPipeline(p1)
      enc.setViewport(width: 8, height: 8)
      enc.setScissor(x: 0, y: 0, width: 8, height: 8, targetWidth: 8, targetHeight: 8)
      enc.setFragmentBytes(SIMD4<Float>(0.0, 0.5, 1.0, 1.0), index: 0)
      enc.draw(primitive: .triangle, vertexCount: 3)
      enc.end()
      try cmd.commitAndWait()

      let fb = try privateTex.readbackRGBA8()
      let px = fb.pixel(x: 4, y: 4)
      #expect(px.r == 0)
      #expect(abs(Int(px.g) - 128) <= 1)
      #expect(px.b == 255)
      #expect(px.a == 255)
    }

    @Test("Out-of-order teardown keeps commandBuffer/context alive until encoder finishes")
    func outOfOrderTeardownAndReleaseAll() throws {
      func makeDetachedEncoder() throws -> MetalRenderEncoder {
        let ctx = try MetalContext()
        let tex = try MetalOwnedTexture(
          context: ctx, width: 4, height: 4, format: .rgba8Unorm,
          usage: [.renderTarget], shared: false
        )
        let cmd = try MetalCommandBuffer(context: ctx)
        return try cmd.beginRenderPass(target: tex, loadClear: true)
      }

      let enc = try makeDetachedEncoder()
      enc.setViewport(width: 4, height: 4)
      enc.end()

      let ctx = try MetalContext()
      _ = try ctx.pipelines.clearColor(pixelFormat: .rgba8Unorm)
      ctx.pipelines.releaseAll()
      ctx.pipelines.releaseAll()
      #expect(throws: MetalError.self) {
        _ = try ctx.pipelines.clearColor(pixelFormat: .rgba8Unorm)
      }
    }

    @Test("Strict upload and readback guards reject invalid formats, strides, and bounds")
    func invalidUploadAndReadbackGuards() throws {
      let ctx = try MetalContext()
      let sharedRGBA = try MetalOwnedTexture(
        context: ctx, width: 4, height: 4, format: .rgba8Unorm,
        usage: [.shaderRead], shared: true
      )
      let validBytes = [UInt8](repeating: 0xAB, count: 4 * 4 * 4)

      #expect(throws: MetalError.self) {
        try sharedRGBA.upload(x: -1, y: 0, width: 2, height: 2, bytes: validBytes, bytesPerRow: 8)
      }
      #expect(throws: MetalError.self) {
        try sharedRGBA.upload(x: 3, y: 0, width: 2, height: 2, bytes: validBytes, bytesPerRow: 8)
      }
      #expect(throws: MetalError.self) {
        try sharedRGBA.upload(x: 0, y: 0, width: 4, height: 4, bytes: validBytes, bytesPerRow: 8)
      }
      #expect(throws: MetalError.self) {
        try sharedRGBA.upload(
          x: 0, y: 0, width: 4, height: 4, bytes: [UInt8](repeating: 0, count: 16), bytesPerRow: 16)
      }
      #expect(throws: MetalError.self) {
        try sharedRGBA.upload(x: 0, y: 0, width: 0, height: 4, bytes: validBytes, bytesPerRow: 16)
      }

      let privateTex = try MetalOwnedTexture(
        context: ctx, width: 4, height: 4, format: .rgba8Unorm,
        usage: [.shaderRead], shared: false
      )
      #expect(throws: MetalError.self) {
        try privateTex.upload(x: 0, y: 0, width: 4, height: 4, bytes: validBytes, bytesPerRow: 16)
      }

      let linearTex = try MetalOwnedTexture(
        context: ctx, width: 4, height: 4, format: .rgba16Float,
        usage: [.renderTarget], shared: false
      )
      #expect(throws: MetalError.self) {
        _ = try linearTex.readbackRGBA8()
      }
    }

    @Test("Double-commit, invalid CAMetalLayer format, and OOB/mismatched blits throw safely")
    func doubleCommitLayerAndBlitGuards() throws {
      let ctx = try MetalContext()
      let dummyLayer = MetalLayerHandle(bitPattern: 0x1000)
      #expect(throws: MetalError.self) {
        try MetalLayerBridge.configure(
          context: ctx, layer: dummyLayer, width: 64, height: 64,
          pixelFormat: .rgba8Unorm, presentMode: .fifo
        )
      }
      #expect(throws: MetalError.self) {
        try MetalLayerBridge.configure(
          context: ctx, layer: MetalLayerHandle(bitPattern: 0), width: 64, height: 64,
          pixelFormat: .bgra8Unorm, presentMode: .fifo
        )
      }

      let srcRGBA = try MetalOwnedTexture(
        context: ctx, width: 4, height: 4, format: .rgba8Unorm,
        usage: [.shaderRead, .renderTarget], shared: true
      )
      let dstRGBA = try MetalOwnedTexture(
        context: ctx, width: 4, height: 4, format: .rgba8Unorm,
        usage: [.shaderRead, .renderTarget], shared: true
      )
      let linearTex = try MetalOwnedTexture(
        context: ctx, width: 4, height: 4, format: .rgba16Float,
        usage: [.shaderRead], shared: false
      )

      let cmd = try MetalCommandBuffer(context: ctx)
      #expect(throws: MetalError.self) {
        try cmd.blitCopyTexture(src: srcRGBA, srcX: -1, srcY: 0, dst: dstRGBA, width: 2, height: 2)
      }
      #expect(throws: MetalError.self) {
        try cmd.blitCopyTexture(src: srcRGBA, srcX: 3, srcY: 0, dst: dstRGBA, width: 2, height: 2)
      }
      #expect(throws: MetalError.self) {
        try cmd.blitCopyTexture(src: srcRGBA, srcX: 0, srcY: 0, dst: linearTex, width: 2, height: 2)
      }
      try cmd.blitCopyTexture(src: srcRGBA, srcX: 0, srcY: 0, dst: dstRGBA, width: 4, height: 4)
      try cmd.commitAndWait()

      #expect(throws: MetalError.self) {
        try cmd.commitAndWait()
      }
      #expect(throws: MetalError.self) {
        _ = try cmd.beginRenderPass(target: dstRGBA, loadClear: true)
      }
      #expect(throws: MetalError.self) {
        try cmd.blitCopyTexture(src: srcRGBA, srcX: 0, srcY: 0, dst: dstRGBA, width: 2, height: 2)
      }
    }

    @Test("Negative-origin and offscreen scissors clip rendered pixels accurately on GPU")
    func negativeAndOffscreenScissorRendering() throws {
      let ctx = try MetalContext()
      let target = try MetalOwnedTexture(
        context: ctx, width: 8, height: 8, format: .rgba8Unorm,
        usage: [.renderTarget, .shaderRead], shared: true
      )
      let clearPipe = try ctx.pipelines.clearColor(pixelFormat: .rgba8Unorm)

      let cmd = try MetalCommandBuffer(context: ctx)
      let enc = try cmd.beginRenderPass(
        target: target, loadClear: true, clearColor: SIMD4(0, 0, 0, 1))
      enc.setPipeline(clearPipe)
      enc.setViewport(width: 8, height: 8)
      // [-4, 3) x [-2, 3) intersected with [0, 8) x [0, 8) == [0, 3) x [0, 3)
      enc.setScissor(x: -4, y: -2, width: 7, height: 5, targetWidth: 8, targetHeight: 8)
      enc.setFragmentBytes(SIMD4<Float>(1.0, 0.0, 0.0, 1.0), index: 0)
      enc.draw(primitive: .triangle, vertexCount: 3)

      // Completely offscreen -> empty (0, 0, 0, 0) scissor must paint zero blue pixels
      enc.setScissor(x: -10, y: 0, width: 5, height: 5, targetWidth: 8, targetHeight: 8)
      enc.setFragmentBytes(SIMD4<Float>(0.0, 0.0, 1.0, 1.0), index: 0)
      enc.draw(primitive: .triangle, vertexCount: 3)
      enc.end()
      try cmd.commitAndWait()

      let fb = try target.readbackRGBA8()
      #expect(fb.pixel(x: 0, y: 0).r == 255 && fb.pixel(x: 0, y: 0).b == 0)
      #expect(fb.pixel(x: 2, y: 2).r == 255 && fb.pixel(x: 2, y: 2).b == 0)
      #expect(fb.pixel(x: 3, y: 0).r == 0 && fb.pixel(x: 3, y: 0).b == 0)
      #expect(fb.pixel(x: 0, y: 3).r == 0 && fb.pixel(x: 0, y: 3).b == 0)
      #expect(fb.pixel(x: 7, y: 7).r == 0 && fb.pixel(x: 7, y: 7).b == 0)
    }
  #endif
}
