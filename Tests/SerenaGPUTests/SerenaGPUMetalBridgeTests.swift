import Testing

@testable import SerenaGPU

#if SerenaMetal && (os(macOS) || os(iOS))
  import SerenaCore
  import SerenaRef
  import SerenaRender
#endif

@Suite("Phase 13 Wave C Metal Bridge, Backend Selector & Surface Contracts")
struct SerenaGPUMetalBridgeTests {
  // MARK: - SERENA_GPU_BACKEND Parser & Selection Priority

  @Test("GPUBackendPreference parses SERENA_GPU_BACKEND values case-insensitively")
  func backendPreferenceParser() {
    #expect(GPUBackendPreference.parse("metal") == .metal)
    #expect(GPUBackendPreference.parse("METAL") == .metal)
    #expect(GPUBackendPreference.parse("  MeTaL \t") == .metal)
    #expect(GPUBackendPreference.parse("wgpu") == .wgpu)
    #expect(GPUBackendPreference.parse("WGPU") == .wgpu)
    #expect(GPUBackendPreference.parse("webgpu") == .wgpu)
    #expect(GPUBackendPreference.parse("WebGPU") == .wgpu)
    #expect(GPUBackendPreference.parse("ref") == .reference)
    #expect(GPUBackendPreference.parse("REF") == .reference)
    #expect(GPUBackendPreference.parse("reference") == .reference)
    #expect(GPUBackendPreference.parse("software") == .reference)
    #expect(GPUBackendPreference.parse("Software") == .reference)
    #expect(GPUBackendPreference.parse("") == .automatic)
    #expect(GPUBackendPreference.parse("   ") == .automatic)
    #expect(GPUBackendPreference.parse("unknown") == .automatic)
    #expect(GPUBackendPreference.parse("metal extra") == .automatic)
    #expect(GPUBackendPreference.parse(nil) == .automatic)
  }

  @Test("Backend selection honors reference mode, explicit wgpu override, and searchPaths priority")
  func backendSelectionPriority() throws {
    // `.reference` disables hardware GPU cleanly in `.automatic` and throws in `.hardwareOnly`.
    let refAuto = try SerenaGPUBackend(
      width: 64,
      height: 64,
      executionMode: .automatic,
      backendPreference: .reference
    )
    #expect(refAuto.isUsingHardwareGPU == false)
    #expect(refAuto.adapterInfo.backendKind == .softwareReference)
    #expect(refAuto.activeAdapterInfo == nil)

    do {
      _ = try SerenaGPUBackend(
        width: 64,
        height: 64,
        executionMode: .hardwareOnly,
        backendPreference: .reference
      )
      Issue.record("Expected .hardwareUnavailable when preference is .reference in .hardwareOnly")
    } catch SerenaGPUError.hardwareUnavailable(let message) {
      #expect(message == "SERENA_GPU_BACKEND=ref disabled hardware GPU")
    }

    // Explicit non-empty `searchPaths` tries WebGPU first rather than silently picking Metal.
    #if BundledWGPU && (os(macOS) || os(Linux) || os(Windows))
      let withSearchPaths = try SerenaGPUBackend(
        width: 64,
        height: 64,
        executionMode: .hardwareOnly,
        searchPaths: ["/nonexistent/serena-wgpu-override"]
      )
      #expect(withSearchPaths.isUsingHardwareGPU == true)
      #expect(withSearchPaths.adapterInfo.backendKind == .wgpuNative)

      let explicitWGPU = try SerenaGPUBackend(
        width: 64,
        height: 64,
        executionMode: .hardwareOnly,
        backendPreference: .wgpu
      )
      #expect(explicitWGPU.isUsingHardwareGPU == true)
      #expect(explicitWGPU.adapterInfo.backendKind == .wgpuNative)
    #endif
  }

  // MARK: - Native Apple Metal Default Selection, Parity & Surface Contracts

  #if SerenaMetal && (os(macOS) || os(iOS))
    @Test("Apple Metal is selected automatically with unified-memory and native sentinel metadata")
    func appleMetalAutomaticAndHardwareOnlySelection() throws {
      let autoExplicit = try SerenaGPUBackend(
        width: 64,
        height: 64,
        executionMode: .automatic,
        backendPreference: .automatic
      )
      #expect(autoExplicit.isUsingHardwareGPU == true)
      #expect(autoExplicit.adapterInfo.backendKind == .metalNative)
      #expect(autoExplicit.adapterInfo.libraryPath == "<native:Metal>")
      #expect(autoExplicit.activeAdapterInfo == autoExplicit.adapterInfo)
      #expect(!autoExplicit.adapterInfo.name.isEmpty)
      #if arch(arm64)
        #expect(autoExplicit.adapterInfo.supportsUnifiedMemoryDirectWrite == true)
      #endif

      let hwExplicit = try SerenaGPUBackend(
        width: 64,
        height: 64,
        executionMode: .hardwareOnly,
        backendPreference: .automatic
      )
      #expect(hwExplicit.isUsingHardwareGPU == true)
      #expect(hwExplicit.adapterInfo.backendKind == .metalNative)
      #expect(hwExplicit.adapterInfo.libraryPath == "<native:Metal>")

      let pipelines = try hwExplicit.validateAllWGSLShaders()
      #expect(pipelines.count == (hwExplicit.adapterInfo.supportsDualSourceBlending ? 18 : 17))
      #expect(pipelines.contains("uber.classic.sourceOver"))
      #expect(pipelines.contains("uber.windfoil.sourceOver"))
      #expect(pipelines.contains("presentBlit.bgra8Unorm"))

      // Verify default initializers without explicit preference match SERENA_GPU_BACKEND.
      let envPref = GPUBackendPreference.envBackendPreference()
      if envPref == .automatic || envPref == .metal {
        let defaultAuto = try SerenaGPUBackend(
          width: 64,
          height: 64,
          executionMode: .automatic
        )
        let defaultHW = try SerenaGPUBackend(
          width: 64,
          height: 64,
          executionMode: .hardwareOnly
        )
        #expect(defaultAuto.adapterInfo.backendKind == .metalNative)
        #expect(defaultHW.adapterInfo.backendKind == .metalNative)
        #expect(defaultHW.adapterInfo.libraryPath == "<native:Metal>")
        #if arch(arm64)
          #expect(defaultAuto.adapterInfo.supportsUnifiedMemoryDirectWrite == true)
          #expect(defaultHW.adapterInfo.supportsUnifiedMemoryDirectWrite == true)
        #endif
      } else if envPref == .wgpu {
        let envWGPU = try SerenaGPUBackend(
          width: 64,
          height: 64,
          executionMode: .hardwareOnly
        )
        #expect(envWGPU.adapterInfo.backendKind == .wgpuNative)
      }
    }

    @Test("MetalHardwareRenderer end-to-end SDF, text & image parity (delta <= 1) and timings")
    func metalEndToEndCrispParityAndTimings() throws {
      let width = 180
      let height = 140
      let clear = SIMD4<Float>(0.05, 0.07, 0.11, 1.0)
      var gpu = try SerenaGPUBackend(
        width: width, height: height, clearColor: clear,
        executionMode: .hardwareOnly, backendPreference: .metal
      )
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

      let glyphPage = HardwareTestEnv.makeTestGlyphPage(width: 32, height: 32)
      let gPage = gpu.registerGlyphPage(glyphPage)
      #expect(gPage == ref.registerGlyphPage(glyphPage))

      let img = HardwareTestEnv.makeTestImage(width: 16, height: 16)
      let imgPage = gpu.registerImage(img)
      #expect(imgPage == ref.registerImage(img))

      let (outlines, squareRec, _) = HardwareTestEnv.makeOutlineStore()
      gpu.outlineStore = outlines
      ref.outlineStore = outlines

      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
      let crispScene = Self.makeCrispMetalScene(
        glyphPage: gPage, squareRec: squareRec, imagePage: imgPage
      )
      let crispDiff = try gpu.submitAndVerifyParity(
        against: &ref, globals: globals, instances: crispScene.span, channelTolerance: 1
      )
      #expect(
        crispDiff.maxChannelDelta <= 1,
        "Metal SDF/text/image drift: maxDelta=\(crispDiff.maxChannelDelta), psnr=\(crispDiff.psnr)"
      )
      #expect(crispDiff.mismatchedPixels == 0)
      #expect(gpu.lastFramePlan.backendKind == .metalNative)

      let timings = gpu.lastSubmitTimings
      #expect(timings.wasSkipped == false)
      #expect(timings.totalGpuMs > 0.0)
      #expect(timings.uploadMs >= 0.0 && timings.uploadMs.isFinite)
      #expect(timings.encodeMs >= 0.0 && timings.encodeMs.isFinite)
      #expect(timings.submitMs >= 0.0 && timings.submitMs.isFinite)
      #expect(timings.readbackMs >= 0.0 && timings.readbackMs.isFinite)
      #expect(timings.commandBufferCount == 1)
      #expect(timings.drawCallCount >= 1)
      #expect(timings.layerPassCount == 0)
      #expect(timings.instanceCount == crispScene.count)

      // Steady-state identical submit skips GPU work cleanly.
      try gpu.submit(globals: globals, instances: crispScene.span)
      #expect(gpu.lastSubmitTimings.wasSkipped == true)
      #expect(gpu.lastSubmitTimings.commandBufferCount == 0)
    }

    @Test("MetalHardwareRenderer end-to-end layer & backdrop blur parity (delta <= 2) and timings")
    func metalEndToEndBlurParityAndTimings() throws {
      let width = 180
      let height = 140
      let clear = SIMD4<Float>(0.05, 0.07, 0.11, 1.0)
      var gpu = try SerenaGPUBackend(
        width: width, height: height, clearColor: clear,
        executionMode: .hardwareOnly, backendPreference: .metal
      )
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
      let blurScene: [GPUInstance] = [
        GPUInstance.roundedRect(
          rect: SIMD4(8, 8, 96, 64), radius: 8,
          fill: Color(red: 0.85, green: 0.25, blue: 0.25, alpha: 1.0)
        ),
        GPUInstance.backdropBlur(
          rect: SIMD4(24, 20, 72, 48), radii: SIMD4(repeating: 10), sigma: 5.0, opacity: 0.85
        ),
        GPUInstance.layerBegin(rect: SIMD4(108, 72, 52, 52), opacity: 0.9, blurSigma: 3.0),
        GPUInstance.roundedRect(
          rect: SIMD4(116, 80, 36, 36), radius: 6,
          fill: Color(red: 0.95, green: 0.82, blue: 0.20, alpha: 1.0)
        ),
        GPUInstance.layerEnd(),
      ]
      let blurDiff = try gpu.submitAndVerifyParity(
        against: &ref, globals: globals, instances: blurScene.span, channelTolerance: 2
      )
      #expect(
        blurDiff.maxChannelDelta <= 2,
        "Metal blur drift: maxDelta=\(blurDiff.maxChannelDelta), psnr=\(blurDiff.psnr)"
      )
      #expect(gpu.lastSubmitTimings.wasSkipped == false)
      #expect(gpu.lastSubmitTimings.commandBufferCount == 1)
      #expect(gpu.lastSubmitTimings.layerPassCount >= 1)
      #expect(gpu.lastSubmitTimings.instanceCount == blurScene.count)
    }

    @Test("Metal GPUSurfaceTarget rejects null CAMetalLayer and non-Metal descriptors cleanly")
    func metalSurfaceDescriptorGuards() throws {
      let gpu = try SerenaGPUBackend(
        width: 64,
        height: 64,
        executionMode: .hardwareOnly,
        backendPreference: .metal
      )
      #expect(gpu.adapterInfo.backendKind == .metalNative)

      let nullHandle = NativeSurfaceHandle(bitPattern: 0)
      let nonNullDummy = NativeSurfaceHandle(bitPattern: 0x1000)
      let rejectedDescriptors: [NativeSurfaceDescriptor] = [
        .metalLayer(nullHandle),
        .wayland(display: nonNullDummy, surface: nonNullDummy),
        .xlib(display: nonNullDummy, window: 1),
        .xcb(connection: nonNullDummy, window: 1),
        .win32(hinstance: nonNullDummy, hwnd: nonNullDummy),
        .androidNativeWindow(nonNullDummy),
      ]
      for descriptor in rejectedDescriptors {
        do {
          _ = try gpu.createSurfaceTarget(descriptor: descriptor, width: 64, height: 64)
          Issue.record("Expected .surfaceError for descriptor \(descriptor)")
        } catch SerenaGPUError.surfaceError {
          // Expected clean surface error without crashing.
        }
      }
    }

    private static func makeCrispMetalScene(
      glyphPage: Int,
      squareRec: Int,
      imagePage: Int
    ) -> [GPUInstance] {
      [
        GPUInstance.roundedRect(
          rect: SIMD4(12, 12, 64, 48), radius: 10,
          fill: Color(red: 0.22, green: 0.42, blue: 0.85, alpha: 1.0),
          border: Color(red: 0.95, green: 0.88, blue: 0.45, alpha: 1.0), borderWidth: 2.0
        ),
        GPUInstance(
          rect: SIMD4(88, 16, 20, 20),
          fill: Color(red: 0.96, green: 0.94, blue: 0.88, alpha: 1.0).simd,
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, Float(glyphPage), 1.0),
          uv: SIMD4(4, 4, 0, 0)
        ),
        GPUInstance(
          rect: SIMD4(120, 14, 28, 28), radii: SIMD4(124, 38, 1.8, 1.0),
          fill: Color(red: 1.0, green: 0.78, blue: 0.30, alpha: 1.0).simd,
          border: SIMD4(Float(squareRec), 0, 0, 0),
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
        ),
        GPUInstance.image(
          rect: SIMD4(16, 72, 48, 48), uv: SIMD4(0, 0, 16, 16),
          pageIndex: imagePage, radii: SIMD4(repeating: 6), nearest: true
        ),
      ]
    }
  #endif
}

// MARK: - Reviewer Regression Tests

extension SerenaGPUMetalBridgeTests {
  @Test("Backend selection matrix: referenceOnly, preference before searchPaths, and empty paths")
  func backendSelectionMatrix() throws {
    // `.referenceOnly` ignores preference and non-empty searchPaths.
    for pref in [GPUBackendPreference.automatic, .metal, .wgpu, .reference] {
      let refOnly = try SerenaGPUBackend(
        width: 32, height: 32, executionMode: .referenceOnly,
        searchPaths: ["/tmp"], backendPreference: pref
      )
      #expect(refOnly.isUsingHardwareGPU == false)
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

    #if SerenaMetal && (os(macOS) || os(iOS))
      // Explicit `.metal` beats non-empty `searchPaths`; empty strings do not bypass Metal.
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
    #else
      // Without SerenaMetal, explicit `.metal` falls back to SerenaRef (not WebGPU) or throws.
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
    #endif
  }

  #if SerenaMetal && (os(macOS) || os(iOS))
    @Test("Metal backend image/glyph replace & truncate and setPackedOutlineTexels match SerenaRef")
    func metalAtlasMutationAndPackedOutlinesParity() throws {
      let clear = SIMD4<Float>(0.03, 0.05, 0.08, 1.0)
      var gpu = try SerenaGPUBackend(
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

    @Test("Unconfigured (0,0) Metal GPUSurfaceTarget parity, exception safety & backend mismatch")
    func metalUnconfiguredSurfaceAndCrossBackendMismatch() throws {
      var metalA = try SerenaGPUBackend(
        width: 64, height: 64, executionMode: .hardwareOnly, backendPreference: .metal
      )
      var metalB = try SerenaGPUBackend(
        width: 64, height: 64, executionMode: .hardwareOnly, backendPreference: .metal
      )
      var refOnly = try SerenaGPUBackend(width: 64, height: 64, executionMode: .referenceOnly)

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
        using: &metalA, globals: globals, instances: Span<GPUInstance>()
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

      // Cross-context Metal mismatch & reference-only backend reject cleanly.
      do {
        _ = try surface.renderAndPresent(
          using: &metalB, globals: globals, instances: Span<GPUInstance>())
        Issue.record("Expected .surfaceError when presenting Metal surface on different context")
      } catch SerenaGPUError.surfaceError {}

      do {
        _ = try surface.renderAndPresent(
          using: &refOnly, globals: globals, instances: Span<GPUInstance>())
        Issue.record("Expected .hardwareUnavailable when presenting on referenceOnly backend")
      } catch SerenaGPUError.hardwareUnavailable {}

      #if BundledWGPU
        var wgpu = try SerenaGPUBackend(
          width: 64, height: 64, executionMode: .hardwareOnly, backendPreference: .wgpu
        )
        do {
          _ = try surface.renderAndPresent(
            using: &wgpu, globals: globals, instances: Span<GPUInstance>())
          Issue.record("Expected .surfaceError when presenting Metal surface on WebGPU backend")
        } catch SerenaGPUError.surfaceError {}
      #endif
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
  #endif
}
