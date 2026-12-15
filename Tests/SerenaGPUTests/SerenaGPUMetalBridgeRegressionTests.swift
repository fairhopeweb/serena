import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaGPU

extension SerenaGPUMetalBridgeTests {
  @Test(
    "Selected renderer retains the GPU-only frame across a skipped submit and lazy readback",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func selectedRendererLazyReadback() throws {
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 16, height: 16)
    switch try #require(gpu.hardwareRenderer) {
    case .webGPU: #expect(gpu.adapterInfo.backendKind == .wgpuNative)
    #if SerenaMetal && (os(macOS) || os(iOS))
      case .metal: #expect(gpu.adapterInfo.backendKind == .metalNative)
    #endif
    }
    let globals = GlobalsUniform(viewport: SIMD2(16, 16))
    let scene = [GPUInstance.roundedRect(rect: SIMD4(2, 2, 12, 12), radius: 0, fill: .white)]
    try gpu.submitWithoutReadback(globals: globals, instances: scene.span)
    #expect(gpu.offscreenReadbackPending)
    #expect(!gpu.hasCurrentFramebuffer)
    try gpu.submit(globals: globals, instances: scene.span)
    #expect(gpu.lastSubmitTimings.wasSkipped)
    let readback = gpu.framebuffer
    #expect(readback.pixel(x: 8, y: 8) == RGBA8Pixel(r: 255, g: 255, b: 255, a: 255))
    #expect(!gpu.offscreenReadbackPending)
    #expect(gpu.hasCurrentFramebuffer)
    #expect(gpu.framebuffer == readback)
  }

  @Test(
    "A fractional parent translation across a texture bucket preserves the isolated child",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func fractionalParentRetainsChild() throws {
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 96, height: 64, clearColor: .zero)
    let globals = GlobalsUniform(viewport: SIMD2(96, 64))
    let key = LayerCacheKey(nodeID: 98, signature: 1)
    for x: Float in [0, 0.5] {
      let scene: [GPUInstance] = [
        .layerBegin(rect: SIMD4(x, 0, 64, 64), cacheKey: key),
        .layerBegin(rect: SIMD4(x + 8, 8, 48, 48), opacity: 0.75),
        .roundedRect(rect: SIMD4(x + 12, 12, 40, 40), fill: .white), .layerEnd(), .layerEnd(),
      ]
      try gpu.submit(globals: globals, instances: scene.span)
      #expect(gpu.lastFramePlan.layerPlan.scopes[1].disposition.isRender)
      #expect(gpu.framebuffer.pixel(x: 32, y: 32).r > 180)
    }
  }

  @Test("Backend selection matrix: referenceOnly and reference preference beat searchPaths")
  func backendSelectionMatrix() throws {
    // `.referenceOnly` ignores preference and non-empty searchPaths.
    for pref in [GPUBackendPreference.automatic, .metal, .wgpu, .reference] {
      let refOnly = try SerenaGPUBackend(
        width: 32, height: 32, executionMode: .referenceOnly,
        searchPaths: ["/tmp"], backendPreference: pref
      )
      #expect(refOnly.hardwareRenderer == nil)
      #expect(refOnly.adapterInfo.backendKind == .softwareReference)
      #expect(refOnly.activeAdapterInfo == nil)
    }

    // `.reference` preference takes precedence over non-empty `searchPaths`.
    let autoRef = try SerenaGPUBackend(
      width: 32, height: 32, executionMode: .automatic,
      searchPaths: ["/tmp"], backendPreference: .reference
    )
    #expect(autoRef.isUsingHardwareGPU == false)
    #expect(autoRef.adapterInfo.backendKind == .softwareReference)

    do {
      _ = try SerenaGPUBackend(
        width: 32, height: 32, executionMode: .hardwareOnly,
        searchPaths: ["/tmp"], backendPreference: .reference
      )
      Issue.record("Expected .hardwareUnavailable for (.hardwareOnly, .reference, searchPaths)")
    } catch SerenaGPUError.hardwareUnavailable(let message) {
      #expect(message == "SERENA_GPU_BACKEND=ref disabled hardware GPU")
    }
  }

  @Test(
    "Explicit .metal beats searchPaths and empty searchPaths preserve Metal default",
    .enabled(if: SerenaGPUMetalBridgeTests.isSerenaMetalAvailableOrRequired)
  )
  func backendSelectionMetalSearchPathPrecedence() throws {
    let autoMetalWithPaths = try SerenaGPUBackend(
      width: 32, height: 32, executionMode: .automatic,
      searchPaths: ["/tmp"], backendPreference: .metal
    )
    #expect(autoMetalWithPaths.adapterInfo.backendKind == .metalNative)

    let autoEmptyPaths = try SerenaGPUBackend(
      width: 32, height: 32, executionMode: .automatic,
      searchPaths: ["", ""], backendPreference: .automatic
    )
    #expect(autoEmptyPaths.adapterInfo.backendKind == .metalNative)

    let hwEmptyPaths = try SerenaGPUBackend(
      width: 32, height: 32, executionMode: .hardwareOnly,
      searchPaths: [""], backendPreference: .automatic
    )
    #expect(hwEmptyPaths.adapterInfo.backendKind == .metalNative)
  }

  @Test(
    "Without SerenaMetal, explicit .metal falls back to SerenaRef or throws in hardwareOnly",
    .enabled(if: !SerenaGPUMetalBridgeTests.isSerenaMetalCompiledIn)
  )
  func backendSelectionMetalDisabledFallback() throws {
    let autoMetalUnavailable = try SerenaGPUBackend(
      width: 32, height: 32, executionMode: .automatic,
      searchPaths: ["/tmp"], backendPreference: .metal
    )
    #expect(autoMetalUnavailable.isUsingHardwareGPU == false)
    #expect(autoMetalUnavailable.adapterInfo.backendKind == .softwareReference)

    #expect(throws: SerenaGPUError.self) {
      _ = try SerenaGPUBackend(
        width: 32, height: 32, executionMode: .hardwareOnly,
        searchPaths: ["/tmp"], backendPreference: .metal
      )
    }
  }

  @Test(
    "Metal backend image/glyph replace & truncate and setPackedOutlineTexels match SerenaRef",
    .enabled(if: SerenaGPUMetalBridgeTests.isSerenaMetalAvailableOrRequired)
  )
  func metalAtlasMutationAndPackedOutlinesParity() throws {
    let clear = SIMD4<Float>(0.03, 0.05, 0.08, 1.0)
    let gpu = try SerenaGPUBackend(
      width: 96, height: 64, clearColor: clear,
      executionMode: .hardwareOnly, backendPreference: .metal
    )
    var ref = SerenaRefBackend(width: 96, height: 64, clearColor: clear)
    let globals = GlobalsUniform(viewport: SIMD2(96, 64))

    // Image register -> replace (same size + resized) -> truncate.
    let red = RGBA8Framebuffer(
      width: 8, height: 8, clear: RGBA8Pixel(r: 220, g: 30, b: 40, a: 255))
    let teal = RGBA8Framebuffer(
      width: 16, height: 16, clear: RGBA8Pixel(r: 20, g: 210, b: 190, a: 255))
    #expect(gpu.registerImage(red) == 0 && ref.registerImage(red) == 0)
    #expect(gpu.registerImage(red) == 1 && ref.registerImage(red) == 1)
    gpu.replaceImage(at: 0, teal)
    ref.replaceImage(at: 0, teal)
    gpu.truncateImages(to: 1)
    ref.truncateImages(to: 1)
    #expect(gpu.imageCount == 1 && ref.imageCount == 1)

    // Glyph page register -> replace -> truncate.
    let gSmall = HardwareTestEnv.makeTestGlyphPage(width: 32, height: 32, radius: 5.5)
    let gLarge = HardwareTestEnv.makeTestGlyphPage(width: 32, height: 32, radius: 7.5)
    #expect(gpu.registerGlyphPage(gSmall) == 0 && ref.registerGlyphPage(gSmall) == 0)
    #expect(gpu.registerGlyphPage(gSmall) == 1 && ref.registerGlyphPage(gSmall) == 1)
    gpu.replaceGlyphPage(at: 0, gLarge)
    ref.replaceGlyphPage(at: 0, gLarge)
    gpu.truncateGlyphPages(to: 1)
    ref.truncateGlyphPages(to: 1)
    #expect(gpu.glyphPageCount == 1 && ref.glyphPageCount == 1)

    // Explicit packed Windfoil outlines via both [SIMD4<UInt32>] and [UInt32] overloads.
    let (outlines, squareRec, _) = HardwareTestEnv.makeOutlineStore()
    ref.outlineStore = outlines
    let packedSIMD4 = Self.packSquareRecordSIMD4()
    gpu.setPackedOutlineTexels(packedSIMD4)

    let gpuScene = Self.makeAtlasAndOutlineScene(outlineRecord: 1)
    let refScene = Self.makeAtlasAndOutlineScene(outlineRecord: squareRec)
    try gpu.submit(globals: globals, instances: gpuScene.span)
    ref.submit(globals: globals, instances: refScene.span)
    #expect(gpu.verifyParity(against: &ref, channelTolerance: 1).maxChannelDelta <= 1)

    let packedWords = packedSIMD4.flatMap { [$0.x, $0.y, $0.z, $0.w] }
    gpu.setPackedOutlineTexels(packedWords)
    try gpu.submit(globals: globals, instances: gpuScene.span)
    #expect(gpu.verifyParity(against: &ref, channelTolerance: 1).maxChannelDelta <= 1)

    gpu.setPackedOutlineTexels([UInt32]())
    gpu.truncateImages(to: 0)
    gpu.truncateGlyphPages(to: 0)
    #expect(gpu.imageCount == 0 && gpu.glyphPageCount == 0)
  }

  @Test(
    "Unconfigured (0,0) Metal GPUSurfaceTarget parity, exception safety & backend mismatch",
    .enabled(if: SerenaGPUMetalBridgeTests.isSerenaMetalAvailableOrRequired)
  )
  func metalUnconfiguredSurfaceAndCrossBackendMismatch() throws {
    let metalA = try SerenaGPUBackend(
      width: 64, height: 64, executionMode: .hardwareOnly, backendPreference: .metal
    )
    let metalB = try SerenaGPUBackend(
      width: 64, height: 64, executionMode: .hardwareOnly, backendPreference: .metal
    )
    let refOnly = try SerenaGPUBackend(width: 64, height: 64, executionMode: .referenceOnly)

    // Null handle must still fail at (0, 0).
    do {
      _ = try metalA.createSurfaceTarget(
        descriptor: .metalLayer(NativeSurfaceHandle(bitPattern: 0)), width: 0, height: 0
      )
      Issue.record("Expected .surfaceError for null handle at (0, 0)")
    } catch SerenaGPUError.surfaceError {}

    // (0, 0) creates an unconfigured target matching OwnedWebGPUSurface parity.
    let fakeHandle = NativeSurfaceHandle(bitPattern: 0x1000)
    var surface = try metalA.createSurfaceTarget(
      descriptor: .metalLayer(fakeHandle), width: 0, height: 0, presentMode: .fifo
    )
    #expect(surface.isConfigured == false)
    #expect(surface.width == 0 && surface.height == 0)
    #expect(surface.presentMode == .fifo)

    // Unconfigured present returns .needsReconfigure and skips cleanly.
    let globals = GlobalsUniform(viewport: SIMD2(64, 64))
    let status = try surface.renderAndPresent(
      using: metalA, globals: globals, instances: Span<GPUInstance>()
    )
    #expect(status == .needsReconfigure)
    #expect(metalA.lastSubmitTimings.wasSkipped == true)

    // Failed configure leaves presentMode uncorrupted.
    do {
      try surface.configure(width: 0, height: 64, presentMode: .immediate)
      Issue.record("Expected .surfaceError for invalid configure dimensions")
    } catch SerenaGPUError.surfaceError {}
    #expect(surface.presentMode == .fifo)
    #expect(surface.isConfigured == false)

    // Cross-renderer Metal mismatch & reference-only backend reject cleanly.
    do {
      _ = try surface.renderAndPresent(
        using: metalB, globals: globals, instances: Span<GPUInstance>())
      Issue.record("Expected .surfaceError when presenting Metal surface on another renderer")
    } catch SerenaGPUError.surfaceError {}

    do {
      _ = try surface.renderAndPresent(
        using: refOnly, globals: globals, instances: Span<GPUInstance>())
      Issue.record("Expected .hardwareUnavailable when presenting on referenceOnly backend")
    } catch SerenaGPUError.hardwareUnavailable {}
  }

  @Test(
    "Presenting Metal GPUSurfaceTarget on a WebGPU backend fails with .surfaceError",
    .enabled(
      if: SerenaGPUMetalBridgeTests.isSerenaMetalAvailableOrRequired
        && SerenaGPUMetalBridgeTests.isBundledWGPUAvailable
    )
  )
  func metalSurfaceRejectedByWebGPUBackend() throws {
    let metal = try SerenaGPUBackend(
      width: 64, height: 64, executionMode: .hardwareOnly, backendPreference: .metal
    )
    let wgpu = try SerenaGPUBackend(
      width: 64, height: 64, executionMode: .hardwareOnly, backendPreference: .wgpu
    )
    var surface = try metal.createSurfaceTarget(
      descriptor: .metalLayer(NativeSurfaceHandle(bitPattern: 0x1000)),
      width: 0,
      height: 0,
      presentMode: .fifo
    )
    let globals = GlobalsUniform(viewport: SIMD2(64, 64))
    do {
      _ = try surface.renderAndPresent(
        using: wgpu, globals: globals, instances: Span<GPUInstance>())
      Issue.record("Expected .surfaceError when presenting Metal surface on WebGPU backend")
    } catch SerenaGPUError.surfaceError {}
  }

  private static func packSquareRecordSIMD4() -> [SIMD4<UInt32>] {
    let pieces = [
      QuadraticOutlinePiece(p0: SIMD2(0, 0), p1: SIMD2(6, 0), p2: SIMD2(12, 0)),
      QuadraticOutlinePiece(p0: SIMD2(12, 0), p1: SIMD2(12, 6), p2: SIMD2(12, 12)),
      QuadraticOutlinePiece(p0: SIMD2(12, 12), p1: SIMD2(6, 12), p2: SIMD2(0, 12)),
      QuadraticOutlinePiece(p0: SIMD2(0, 12), p1: SIMD2(0, 6), p2: SIMD2(0, 0)),
    ]
    var texels: [SIMD4<UInt32>] = [
      .zero, SIMD4(2, 1, 0, 0), SIMD4(3, UInt32(pieces.count), 0, 0),
    ]
    for p in pieces {
      let rightEdge = max(p.p0.x, max(p.p1.x, p.p2.x))
      texels.append(
        SIMD4(p.p0.x.bitPattern, p.p0.y.bitPattern, p.p1.x.bitPattern, p.p1.y.bitPattern))
      texels.append(SIMD4(p.p2.x.bitPattern, p.p2.y.bitPattern, 0, rightEdge.bitPattern))
    }
    return texels
  }

  private static func makeAtlasAndOutlineScene(outlineRecord: Int) -> [GPUInstance] {
    [
      GPUInstance.image(
        rect: SIMD4(4, 8, 24, 24), uv: SIMD4(0, 0, 16, 16), pageIndex: 0, nearest: true
      ),
      GPUInstance(
        rect: SIMD4(36, 8, 20, 20), fill: Color.white.simd,
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0), uv: SIMD4(4, 4, 0, 0)
      ),
      GPUInstance(
        rect: SIMD4(64, 8, 24, 24), radii: SIMD4(66, 28, 1.5, 1.0), fill: Color.white.simd,
        border: SIMD4(Float(outlineRecord), 0, 0, 0),
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
      ),
    ]
  }
}
