import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaMetal

#if SerenaMetal && canImport(QuartzCore)
  import QuartzCore
#endif

@Suite("SerenaMetal Core Regressions")
struct MetalCoreRegressionTests {
  @Test(
    "Matching pipeline caches do not order independent renderer submissions",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func independentQueues() throws {
    let a = try MetalRenderer()
    let b = try MetalRenderer()
    let surface = try MetalSurface(
      renderer: a, layerHandle: NativeSurfaceHandle(bitPattern: 0x1000), width: 0, height: 0)
    #expect(a.acceptsSurface(surface))
    #expect(!b.acceptsSurface(surface))
    #expect(throws: SerenaGPUError.self) {
      _ = try surface.presentFrame(
        renderer: b, clearColor: .zero, globals: GlobalsUniform(viewport: SIMD2(8, 8)),
        instances: Span<GPUInstance>())
    }
    #expect(a.context === b.context)
    #expect(a.context.pipelineCacheID == b.context.pipelineCacheID)
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      #expect(a.submissions.raw !== b.submissions.raw)
    #endif
  }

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

  @Test(
    "Concurrent TaskGroup validateAllShaders safely populates shared MetalPipelineCache",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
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
      #expect(count == 20)
    }
  }

  @Test(
    "clearColor caches non-RGBA16Float formats and private RGBA8 readback uses blit fallback",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func clearColorCachingAndPrivateBlitReadback() throws {
    let ctx = try MetalContext()
    let p1 = try ctx.pipelines.clearColor(pixelFormat: .rgba8Unorm)
    let p2 = try ctx.pipelines.clearColor(pixelFormat: .rgba8Unorm)
    #expect(p1 == p2)

    let privateTex = try MetalOwnedTexture(
      context: ctx, width: 8, height: 8, format: .rgba8Unorm,
      usage: [.renderTarget, .shaderRead], shared: false
    )
    let cmd = try MetalCommandBuffer(queue: MetalSubmissionQueue(context: ctx))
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

  @Test(
    "Out-of-order teardown keeps commandBuffer/context alive until encoder finishes",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func outOfOrderTeardownAndReleaseAll() throws {
    func makeDetachedEncoder() throws -> MetalRenderEncoder {
      let ctx = try MetalContext()
      let tex = try MetalOwnedTexture(
        context: ctx, width: 4, height: 4, format: .rgba8Unorm,
        usage: [.renderTarget], shared: false
      )
      let cmd = try MetalCommandBuffer(queue: MetalSubmissionQueue(context: ctx))
      return try cmd.beginRenderPass(target: tex, loadClear: true)
    }

    let enc = try makeDetachedEncoder()
    enc.setViewport(width: 4, height: 4)
    enc.end()

    let ctx = try MetalContext()
    _ = try ctx.pipelines.clearColor(pixelFormat: .rgba8Unorm)
    ctx.pipelines.releaseAll()
    ctx.pipelines.releaseAll()
    #expect(throws: SerenaGPUError.self) {
      _ = try ctx.pipelines.clearColor(pixelFormat: .rgba8Unorm)
    }
  }

  @Test(
    "Strict upload and readback guards reject invalid formats, strides, and bounds",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func invalidUploadAndReadbackGuards() throws {
    let ctx = try MetalContext()
    let sharedRGBA = try MetalOwnedTexture(
      context: ctx, width: 4, height: 4, format: .rgba8Unorm,
      usage: [.shaderRead], shared: true
    )
    let validBytes = [UInt8](repeating: 0xAB, count: 4 * 4 * 4)

    #expect(throws: SerenaGPUError.self) {
      try sharedRGBA.upload(x: -1, y: 0, width: 2, height: 2, bytes: validBytes, bytesPerRow: 8)
    }
    #expect(throws: SerenaGPUError.self) {
      try sharedRGBA.upload(x: 3, y: 0, width: 2, height: 2, bytes: validBytes, bytesPerRow: 8)
    }
    #expect(throws: SerenaGPUError.self) {
      try sharedRGBA.upload(x: 0, y: 0, width: 4, height: 4, bytes: validBytes, bytesPerRow: 8)
    }
    #expect(throws: SerenaGPUError.self) {
      try sharedRGBA.upload(
        x: 0, y: 0, width: 4, height: 4, bytes: [UInt8](repeating: 0, count: 16), bytesPerRow: 16)
    }
    #expect(throws: SerenaGPUError.self) {
      try sharedRGBA.upload(x: 0, y: 0, width: 0, height: 4, bytes: validBytes, bytesPerRow: 16)
    }

    let privateTex = try MetalOwnedTexture(
      context: ctx, width: 4, height: 4, format: .rgba8Unorm,
      usage: [.shaderRead], shared: false
    )
    #expect(throws: SerenaGPUError.self) {
      try privateTex.upload(x: 0, y: 0, width: 4, height: 4, bytes: validBytes, bytesPerRow: 16)
    }

    let linearTex = try MetalOwnedTexture(
      context: ctx, width: 4, height: 4, format: .rgba16Float,
      usage: [.renderTarget], shared: false
    )
    #expect(throws: SerenaGPUError.self) {
      _ = try linearTex.readbackRGBA8()
    }
  }

  @Test(
    "Double-commit, invalid CAMetalLayer format, and OOB/mismatched blits throw safely",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func doubleCommitLayerAndBlitGuards() throws {
    let ctx = try MetalContext()
    let dummyLayer = NativeSurfaceHandle(bitPattern: 0x1000)
    #expect(throws: SerenaGPUError.self) {
      try MetalLayerBridge.configure(
        context: ctx, layer: dummyLayer, width: 64, height: 64,
        pixelFormat: .rgba8Unorm, presentMode: .fifo
      )
    }
    #expect(throws: SerenaGPUError.self) {
      try MetalLayerBridge.configure(
        context: ctx, layer: NativeSurfaceHandle(bitPattern: 0), width: 64, height: 64,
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

    let cmd = try MetalCommandBuffer(queue: MetalSubmissionQueue(context: ctx))
    #expect(throws: SerenaGPUError.self) {
      try cmd.blitCopyTexture(src: srcRGBA, srcX: -1, srcY: 0, dst: dstRGBA, width: 2, height: 2)
    }
    #expect(throws: SerenaGPUError.self) {
      try cmd.blitCopyTexture(src: srcRGBA, srcX: 3, srcY: 0, dst: dstRGBA, width: 2, height: 2)
    }
    #expect(throws: SerenaGPUError.self) {
      try cmd.blitCopyTexture(src: srcRGBA, srcX: 0, srcY: 0, dst: linearTex, width: 2, height: 2)
    }
    try cmd.blitCopyTexture(src: srcRGBA, srcX: 0, srcY: 0, dst: dstRGBA, width: 4, height: 4)
    try cmd.commitAndWait()

    #expect(throws: SerenaGPUError.self) {
      try cmd.commitAndWait()
    }
    #expect(throws: SerenaGPUError.self) {
      _ = try cmd.beginRenderPass(target: dstRGBA, loadClear: true)
    }
    #expect(throws: SerenaGPUError.self) {
      try cmd.blitCopyTexture(src: srcRGBA, srcX: 0, srcY: 0, dst: dstRGBA, width: 2, height: 2)
    }
  }

  @Test(
    "Negative-origin and offscreen scissors clip rendered pixels accurately on GPU",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func negativeAndOffscreenScissorRendering() throws {
    let ctx = try MetalContext()
    let target = try MetalOwnedTexture(
      context: ctx, width: 8, height: 8, format: .rgba8Unorm,
      usage: [.renderTarget, .shaderRead], shared: true
    )
    let clearPipe = try ctx.pipelines.clearColor(pixelFormat: .rgba8Unorm)

    let cmd = try MetalCommandBuffer(queue: MetalSubmissionQueue(context: ctx))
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

  @Test(
    "Shared Sendable MetalContext drives per-task MetalRenderer offscreen parity",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func sharedSendableContextPerTaskRendererParity() async throws {
    let ctx = try MetalContext()
    let maxDeltas = try await withThrowingTaskGroup(of: UInt8.self) { group in
      for idx in 0..<4 {
        group.addTask {
          let renderer = try MetalRenderer(context: ctx)
          let clear = SIMD4<Float>(0.08, 0.12, 0.18, 1.0)
          let shift = Float(idx * 4)
          let instances = [
            GPUInstance.roundedRect(
              rect: SIMD4(4 + shift, 4 + shift, 16, 16),
              radius: 3,
              fill: Color(red: 0.9, green: 0.35, blue: 0.2, alpha: 1.0)
            )
          ]
          let globals = GlobalsUniform(viewport: SIMD2(40, 40))
          let metalFB = try renderer.renderOffscreen(
            width: 40,
            height: 40,
            clearColor: clear,
            globals: globals,
            instances: instances.span
          )
          var ref = SerenaRefBackend(width: 40, height: 40, clearColor: clear)
          ref.submit(globals: globals, instances: instances.span)
          return PixelDiff.compare(metalFB, ref.framebuffer, channelTolerance: 2).maxChannelDelta
        }
      }
      var results: [UInt8] = []
      for try await delta in group {
        results.append(delta)
      }
      return results
    }
    #expect(maxDeltas.count == 4)
    for delta in maxDeltas {
      #expect(delta <= 2)
    }
  }

  private static func assertSendable<T: Sendable>(_: T.Type) {}

  @Test("Immutable and Mutex-backed Metal resource types conform to genuine Sendable")
  func sendableResourceTypes() {
    Self.assertSendable(MetalContext.self)
    Self.assertSendable(MetalPipelineCache.self)
    Self.assertSendable(MetalOwnedDrawable.self)
    Self.assertSendable(MetalOwnedBuffer.self)
    Self.assertSendable(MetalOwnedTexture.self)
  }
}

extension MetalCoreRegressionTests {
  #if SerenaMetal && canImport(QuartzCore)
    @Test(
      "MetalSurface presents cleanly with CATransaction sync enabled and toggles back off",
      .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
    )
    func metalSurfacePresentsWithTransactionToggle() throws {
      let renderer = try MetalRenderer()
      let caLayer = CAMetalLayer()
      let rawPtr = unsafe Unmanaged.passUnretained(caLayer).toOpaque()
      let layerHandle = NativeSurfaceHandle(bitPattern: UInt(bitPattern: rawPtr))
      let surface = try MetalSurface(
        renderer: renderer,
        layerHandle: layerHandle,
        width: 64,
        height: 64,
        presentMode: .fifo
      )
      let secondRenderer = try MetalRenderer()
      secondRenderer.setPresentsWithTransaction(true, on: surface)
      #expect(!surface.presentsWithTransaction)
      #expect(!caLayer.presentsWithTransaction)

      let globals = GlobalsUniform(viewport: SIMD2(64, 64))
      let instances = [
        GPUInstance(rect: SIMD4(0, 0, 64, 64), fill: SIMD4(0.2, 0.5, 0.8, 1.0))
      ]

      try withExtendedLifetime(caLayer) {
        surface.setPresentsWithTransaction(true)
        #expect(surface.presentsWithTransaction)
        #expect(caLayer.presentsWithTransaction)
        let statusOn = try surface.presentFrame(
          renderer: renderer,
          clearColor: SIMD4(0.1, 0.2, 0.3, 1.0),
          globals: globals,
          instances: instances.span
        )
        #expect(statusOn == .presented || statusOn == .suboptimalPresented)

        surface.setPresentsWithTransaction(false)
        #expect(!surface.presentsWithTransaction)
        #expect(!caLayer.presentsWithTransaction)
        let statusOff = try surface.presentFrame(
          renderer: renderer,
          clearColor: SIMD4(0.1, 0.2, 0.3, 1.0),
          globals: globals,
          instances: instances.span
        )
        #expect(statusOff == .presented || statusOff == .suboptimalPresented)
      }
    }
  #endif
}
