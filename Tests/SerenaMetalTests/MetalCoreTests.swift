import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaMetal

@Suite("SerenaMetal Core")
struct MetalCoreTests {
  @Test("MetalTypes pure-Swift helpers and NaN sanitization")
  func metalTypesHelpers() {
    #expect(MetalPixelFormat.rgba16Float.bytesPerPixel == 8)
    #expect(MetalPixelFormat.rgba8Unorm.bytesPerPixel == 4)
    #expect(MetalPixelFormat.bgra8Unorm.bytesPerPixel == 4)
    #expect(MetalPixelFormat.bgra8UnormSRGB.bytesPerPixel == 4)
    #expect(MetalPixelFormat.r8Unorm.bytesPerPixel == 1)
    #expect(MetalPixelFormat.rgba8UnormSRGB.bytesPerPixel == 4)
    #expect(MetalPixelFormat.rgba32Uint.bytesPerPixel == 16)

    #expect(MetalPixelFormat.bgra8UnormSRGB.isSRGB)
    #expect(MetalPixelFormat.rgba8UnormSRGB.isSRGB)
    #expect(!MetalPixelFormat.rgba16Float.isSRGB)
    #expect(!MetalPixelFormat.rgba8Unorm.isSRGB)

    #expect(SurfacePresentMode.fifo.displaySyncEnabled)
    #expect(SurfacePresentMode.fifoRelaxed.displaySyncEnabled)
    #expect(!SurfacePresentMode.immediate.displaySyncEnabled)
    #expect(!SurfacePresentMode.mailbox.displaySyncEnabled)

    #expect(NativeSurfaceHandle(bitPattern: 0).isNull)
    #expect(!NativeSurfaceHandle(bitPattern: 0x1000).isNull)

    #expect(KeptDraw.whole(reason: .firstFrame).isWhole)
    #expect(!KeptDraw.whole(reason: .firstFrame).isNoOpSkip)
    #expect(KeptDraw.partial([]).isNoOpSkip)
    #expect(!KeptDraw.partial([PixelRect(x0: 0, y0: 0, x1: 8, y1: 8)]).isNoOpSkip)

    let sanitized = GPUSubmitTimings(
      uploadMs: .nan,
      encodeMs: -3.0,
      submitMs: .infinity,
      readbackMs: 1.5,
      totalGpuMs: 2.0,
      commandBufferCount: -1,
      drawCallCount: 4,
      layerPassCount: -2,
      instanceCount: 10
    )
    #expect(sanitized.uploadMs == 0.0)
    #expect(sanitized.encodeMs == 0.0)
    #expect(sanitized.submitMs == 0.0)
    #expect(sanitized.readbackMs == 1.5)
    #expect(sanitized.commandBufferCount == 0)
    #expect(sanitized.drawCallCount == 4)
    #expect(sanitized.layerPassCount == 0)
    #expect(sanitized.instanceCount == 10)
  }

  @Test(
    "Unified MSL source contains ABI static assertions, function constants, and all entry points")
  func unifiedMSLSourceStructure() {
    let msl = MetalShaders.unifiedMSLSource
    #expect(msl.contains("static_assert(sizeof(GPUInstance) == 128"))
    #expect(msl.contains("static_assert(sizeof(GlobalsUniform) == 32"))
    #expect(msl.contains("function_constant(0)"))
    #expect(msl.contains("function_constant(1)"))
    #expect(msl.contains("function_constant(2)"))
    #expect(msl.contains("function_constant(3)"))

    let expectedEntries = [
      "uber_vs",
      "uber_fs",
      "uber_fs_lcd",
      "uber_fs_unit_clamp",
      "backdrop_blur_vs",
      "backdrop_blur_fs_down",
      "backdrop_blur_fs_up",
      "backdrop_composite_vs",
      "backdrop_composite_fs",
      "layer_blur_vs",
      "layer_blur_fs",
      "clear_color_vs",
      "clear_color_fs",
      "present_blit_vs",
      "present_blit_fs",
    ]
    for entry in expectedEntries {
      #expect(msl.contains(entry), "Missing MSL entry point \(entry)")
    }
  }

  @Test(
    "Hardware Metal device reports real Apple GPU adapter info",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func hardwareAdapterInfo() throws {
    #expect(MetalContext.isSupported)
    let ctx = try MetalContext()
    #expect(!ctx.adapterInfo.name.isEmpty)
    #expect(ctx.adapterInfo.maxTextureDimension2D >= 8_192)
    #expect(ctx.adapterInfo.supportsDualSourceBlending)
    #expect(ctx.deviceRegistryID != 0)
  }

  @Test(
    "All Metal render pipelines compile cleanly from unified MSL library",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func validateAllMetalShaders() throws {
    let ctx = try MetalContext()
    let validated = try ctx.validateAllShaders()
    #expect(validated.count >= 12)
    #expect(validated.contains("uber.classic.sourceOver"))
    #expect(validated.contains("uber.windfoil.sourceOver"))
    #expect(validated.contains("uber.windfoil.additive"))
    #expect(validated.contains("uber.windfoil.unitClamp"))
    #expect(validated.contains("uber.lcdDualSource"))
    #expect(validated.contains("uber.pinned.rect"))
    #expect(validated.contains("uber.pinned.shadow"))
    #expect(validated.contains("uber.pinned.glyph"))
    #expect(validated.contains("backdropBlur.down"))
    #expect(validated.contains("backdropBlur.up"))
    #expect(validated.contains("backdropComposite"))
    #expect(validated.contains("layerBlur.normal"))
    #expect(validated.contains("uber.windfoil.dstOut"))
    #expect(validated.contains("clearColor"))
    #expect(validated.contains("presentBlit.rgba8Unorm"))
    #expect(validated.contains("presentBlit.bgra8Unorm"))
    #expect(validated.contains("presentBlit.bgra8UnormSRGB"))
  }

  @Test(
    "Process-level MTLLibrary cache makes second MetalContext init fast (< 25 ms)",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func cachedLibraryInitLatency() throws {
    let warm = try MetalContext()
    #expect(!warm.adapterInfo.name.isEmpty)

    let start = ContinuousClock.now
    let cached = try MetalContext()
    let elapsed = start.duration(to: ContinuousClock.now)
    let (sec, atto) = elapsed.components
    let ms = Double(sec) * 1_000.0 + Double(atto) / 1_000_000_000_000_000.0

    #expect(cached.deviceRegistryID == warm.deviceRegistryID)
    #expect(ms < 25.0, "Expected cached MetalContext init < 25 ms, measured \(ms) ms")
  }

  @Test(
    "MetalResourcePool manages shared buffers, glyph/image atlases, and outlines",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func resourcePoolAtlasesAndBuffers() throws {
    let ctx = try MetalContext()
    let pool = try MetalResourcePool(context: ctx)

    let probe: [UInt8] = [0x11, 0x22, 0x33, 0x44, 0xAA, 0xBB, 0xCC, 0xDD]
    let sharedBuf = try MetalOwnedBuffer(context: ctx, byteLength: 64)
    sharedBuf.write(offset: 8, bytes: probe.span.bytes)
    #expect(sharedBuf.readBytes(offset: 8, count: probe.count) == probe)

    let rect = GPUInstance.roundedRect(
      rect: SIMD4(2, 2, 10, 10), radius: 0, fill: Color(red: 1, green: 0, blue: 0, alpha: 1))
    let instBuf = try pool.uploadInstancesWithSlot([rect].span).buffer
    #expect(instBuf.byteLength >= MemoryLayout<GPUInstance>.stride)

    try pool.uploadGlyphPage(
      GlyphPage(width: 16, height: 16, bytes: [UInt8](repeating: 180, count: 256)))
    #expect(pool.glyphPageCount == 1)
    #expect(pool.glyphTexture(at: 0).format == .r8Unorm)
    try pool.replaceGlyphPage(
      at: 0, GlyphPage(width: 16, height: 16, bytes: [UInt8](repeating: 255, count: 256)))
    try pool.replaceGlyphPage(
      at: 0, GlyphPage(width: 32, height: 16, bytes: [UInt8](repeating: 64, count: 512)))
    #expect(pool.glyphTexture(at: 0).width == 32)
    pool.truncateGlyphPages(to: 0)
    #expect(pool.glyphTexture(at: 0) === pool.dummyGlyphTexture)

    let img = RGBA8Framebuffer(
      width: 8, height: 8, clear: RGBA8Pixel(r: 10, g: 20, b: 30, a: 255))
    try pool.uploadImage(img)
    #expect(pool.imageTexture(at: 0).format == .rgba8UnormSRGB)
    try pool.replaceImage(at: 0, RGBA8Framebuffer(width: 12, height: 8, clear: .white))
    #expect(pool.imageTexture(at: 0).width == 12)

    var store = WindfoilOutlineStore()
    _ = store.register([
      QuadraticOutlinePiece(p0: SIMD2(0, 0), p1: SIMD2(4, 0), p2: SIMD2(8, 8))
    ])
    try pool.uploadOutlineStore(store)
    #expect(pool.activeOutlineTexture !== pool.dummyOutlineTexture)
    #expect(pool.activeOutlineTexture.width == MetalResourcePool.outlineRowWidth)
    #expect(pool.activeOutlineTexture.format == .rgba32Uint)
    try pool.uploadPackedOutlineWords([1, 2, 3, 4, 5, 6, 7, 8])
    #expect(pool.activeOutlineTexture.width == MetalResourcePool.outlineRowWidth)
  }

  @Test(
    "MetalResourcePool buckets, reuses, and prunes cached layer targets",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func resourcePoolLayerTargets() throws {
    let ctx = try MetalContext()
    let pool = try MetalResourcePool(context: ctx)

    let first = try pool.ensureLayerTarget(targetID: 42, width: 100, height: 50)
    #expect(first.isFresh)
    #expect(first.texture.width == 128)
    #expect(first.texture.height == 64)
    let second = try pool.ensureLayerTarget(targetID: 42, width: 80, height: 40)
    #expect(!second.isFresh)
    #expect(second.texture === first.texture)

    for id in UInt64(100)..<UInt64(135) {
      _ = try pool.ensureLayerTarget(targetID: id, width: 64, height: 64)
    }
    let evicted = pool.pruneLayerTargets(keeping: [42, 100])
    #expect(!evicted.isEmpty)
    #expect(!evicted.contains(42))
    #expect(!evicted.contains(100))
  }

  @Test(
    "Real Metal clearColor + presentBlit + unified memory RGBA8 readback matches IEC sRGB",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func clearColorAndPresentBlitReadback() throws {
    let ctx = try MetalContext()
    let pool = try MetalResourcePool(context: ctx)
    let width = 16
    let height = 16
    let linearTarget = try pool.ensureMainLinearTarget(width: width, height: height)
    let readbackTarget = try pool.ensureReadbackTarget(width: width, height: height)

    let clearLinear = SIMD4<Float>(0.5, 0.25, 0.125, 1.0)
    let clearPipe = try ctx.pipelines.clearColor()
    let blitPipe = try ctx.pipelines.presentBlit(format: .rgba8Unorm)

    let cmd = try MetalCommandBuffer(queue: MetalSubmissionQueue(context: ctx))
    do {
      let enc = try cmd.beginRenderPass(target: linearTarget, loadClear: true)
      enc.setPipeline(clearPipe)
      enc.setViewport(width: width, height: height)
      enc.setScissor(
        x: 0, y: 0, width: width, height: height, targetWidth: width, targetHeight: height)
      enc.setFragmentBytes(clearLinear, index: 0)
      enc.draw(primitive: .triangle, vertexCount: 3)
      enc.end()
    }
    do {
      let enc = try cmd.beginRenderPass(target: readbackTarget, loadClear: true)
      enc.setPipeline(blitPipe)
      enc.setViewport(width: width, height: height)
      enc.setScissor(
        x: 0, y: 0, width: width, height: height, targetWidth: width, targetHeight: height)
      enc.setFragmentTexture(linearTarget, index: 0)
      enc.setFragmentBytes(SIMD4<Float>(1.0, 0.0, 0.0, 0.0), index: 0)
      enc.draw(primitive: .triangle, vertexCount: 3)
      enc.end()
    }
    try cmd.commitAndWait()

    let fb = try readbackTarget.readbackRGBA8()
    let expected = RGBA8Framebuffer.encodeSRGB(clearLinear)
    let center = fb.pixel(x: 8, y: 8)
    let corner = fb.pixel(x: 0, y: 0)
    #expect(abs(Int(center.r) - Int(expected.r)) <= 1)
    #expect(abs(Int(center.g) - Int(expected.g)) <= 1)
    #expect(abs(Int(center.b) - Int(expected.b)) <= 1)
    #expect(center.a == 255)
    #expect(corner == center)
  }

  @Test(
    "Instanced uber_vs + uber_fs respects 128B GPUInstance ABI and baseInstance indexing",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func uberInstancedBaseInstanceDraw() throws {
    let ctx = try MetalContext()
    let pool = try MetalResourcePool(context: ctx)
    let width = 32
    let height = 32
    let linearTarget = try pool.ensureMainLinearTarget(width: width, height: height)
    let readbackTarget = try pool.ensureReadbackTarget(width: width, height: height)

    let instances = [
      GPUInstance.roundedRect(
        rect: SIMD4(4, 4, 24, 24),
        radius: 0,
        fill: Color(red: 1, green: 0, blue: 0, alpha: 1)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(4, 4, 24, 24),
        radius: 0,
        fill: Color(red: 0, green: 1, blue: 0, alpha: 1)
      ),
    ]
    let instBuf = try pool.uploadInstancesWithSlot(instances.span).buffer
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let projection = SIMD4<Float>.zero

    let uberPipe = try ctx.pipelines.uberPipeline(
      variant: .windfoil, blendMode: .sourceOver, pinnedKind: .rect)
    let blitPipe = try ctx.pipelines.presentBlit(format: .rgba8Unorm)

    let cmd = try MetalCommandBuffer(queue: MetalSubmissionQueue(context: ctx))
    do {
      let enc = try cmd.beginRenderPass(
        target: linearTarget, loadClear: true, clearColor: SIMD4(0, 0, 0, 1))
      enc.setPipeline(uberPipe)
      enc.setViewport(width: width, height: height)
      enc.setScissor(
        x: 0, y: 0, width: width, height: height, targetWidth: width, targetHeight: height)
      enc.setVertexBytes(globals, index: 0)
      enc.setVertexBuffer(instBuf, offset: 0, index: 1)
      enc.setVertexBytes(projection, index: 2)
      enc.setFragmentBytes(globals, index: 0)
      enc.setFragmentBytes(projection, index: 2)
      enc.setFragmentTexture(pool.dummyGlyphTexture, index: 0)
      enc.setFragmentTexture(pool.dummyImageTexture, index: 1)
      enc.setFragmentTexture(pool.activeOutlineTexture, index: 2)
      enc.setFragmentSampler(ctx.linearSampler, index: 0)
      enc.draw(primitive: .triangleStrip, vertexCount: 4, instanceCount: 1, baseInstance: 1)
      enc.end()
    }
    do {
      let enc = try cmd.beginRenderPass(target: readbackTarget, loadClear: true)
      enc.setPipeline(blitPipe)
      enc.setViewport(width: width, height: height)
      enc.setScissor(
        x: 0, y: 0, width: width, height: height, targetWidth: width, targetHeight: height)
      enc.setFragmentTexture(linearTarget, index: 0)
      enc.setFragmentBytes(SIMD4<Float>(1.0, 0.0, 0.0, 0.0), index: 0)
      enc.draw(primitive: .triangle, vertexCount: 3)
      enc.end()
    }
    try cmd.commitAndWait()

    let fb = try readbackTarget.readbackRGBA8()
    let inside = fb.pixel(x: 16, y: 16)
    let outside = fb.pixel(x: 1, y: 1)
    #expect(inside == RGBA8Pixel(r: 0, g: 255, b: 0, a: 255))
    #expect(outside == RGBA8Pixel(r: 0, g: 0, b: 0, a: 255))
  }

  @Test(
    "MetalContext reports unsupported when SerenaMetal trait is disabled",
    .enabled(if: !MetalTestEnv.isMetalCompiledIn)
  )
  func disabledTraitFallback() {
    #expect(!MetalContext.isSupported)
    #expect(throws: SerenaGPUError.self) {
      _ = try MetalContext()
    }
  }
}

extension MetalCoreTests {
  @Test("MetalLibraryCacheKey hashes and distinguishes registry IDs and MSL source")
  func libraryCacheKeyEqualityAndHashing() {
    let srcA = "#include <metal_stdlib>\nkernel void k0() {}\n"
    let srcB = "#include <metal_stdlib>\nkernel void k1() {}\n"
    let hashA = MetalLibraryCacheKey.fnv1a64(srcA)

    let k1 = MetalLibraryCacheKey(registryID: 42, source: srcA)
    let k2 = MetalLibraryCacheKey(registryID: 42, source: srcA, precomputedHash: hashA)
    let kDiffReg = MetalLibraryCacheKey(registryID: 99, source: srcA)
    let kDiffSrc = MetalLibraryCacheKey(registryID: 42, source: srcB)

    #expect(k1 == k2)
    #expect(k1.sourceHash == hashA)
    #expect(k1.sourceByteCount == srcA.utf8.count)
    #expect(k1 != kDiffReg)
    #expect(k1 != kDiffSrc)
  }

  @Test(
    "Repeated MetalContext creation hits bounded Swift MTLLibrary cache and evicts cleanly",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func boundedSwiftLibraryCacheHitsAndEviction() throws {
    let ctx0 = try MetalContext()
    let before = MetalLibraryCache.shared.stats
    let ctx1 = try MetalContext()
    let ctx2 = try MetalContext()
    let ctx3 = try MetalContext()
    let after = MetalLibraryCache.shared.stats

    #expect(ctx0.libraryIdentity != 0)
    #expect(ctx1.libraryIdentity == ctx0.libraryIdentity)
    #expect(ctx2.libraryIdentity == ctx0.libraryIdentity)
    #expect(ctx3.libraryIdentity == ctx0.libraryIdentity)
    #expect(after.hitCount >= before.hitCount + 3)
    #expect(after.entryCount >= 1 && after.entryCount <= MetalLibraryCache.defaultCapacity)

    let isolated = MetalLibraryCache(capacity: 2)
    let msl0 = "#include <metal_stdlib>\nkernel void k0() {}\n"
    let msl1 = "#include <metal_stdlib>\nkernel void k1() {}\n"
    let msl2 = "#include <metal_stdlib>\nkernel void k2() {}\n"

    let id0First = try isolated.cachedLibraryIdentity(context: ctx0, source: msl0)
    #expect(isolated.stats == .init(entryCount: 1, hitCount: 0, missCount: 1))

    let id0Second = try isolated.cachedLibraryIdentity(context: ctx0, source: msl0)
    #expect(id0Second == id0First)
    #expect(isolated.stats == .init(entryCount: 1, hitCount: 1, missCount: 1))

    let id1First = try isolated.cachedLibraryIdentity(context: ctx0, source: msl1)
    #expect(isolated.stats == .init(entryCount: 2, hitCount: 1, missCount: 2))

    _ = try isolated.cachedLibraryIdentity(context: ctx0, source: msl2)
    #expect(isolated.stats == .init(entryCount: 2, hitCount: 1, missCount: 3))

    let id1Second = try isolated.cachedLibraryIdentity(context: ctx0, source: msl1)
    #expect(id1Second == id1First)
    #expect(isolated.stats == .init(entryCount: 2, hitCount: 2, missCount: 3))

    _ = try isolated.cachedLibraryIdentity(context: ctx0, source: msl0)
    #expect(isolated.stats == .init(entryCount: 2, hitCount: 2, missCount: 4))
  }
}
