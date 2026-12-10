import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaGPU

@Suite("Metal Bridge, Backend Selector & Surface Contracts")
struct SerenaGPUMetalBridgeTests {
  static var isSerenaMetalCompiledIn: Bool {
    #if SerenaMetal && (os(macOS) || os(iOS))
      true
    #else
      false
    #endif
  }

  private static let cachedMetalHardwareAvailable: Bool = {
    guard isSerenaMetalCompiledIn else { return false }
    return
      (try? SerenaGPUBackend(
        width: 1,
        height: 1,
        executionMode: .hardwareOnly,
        backendPreference: .metal
      )) != nil
  }()

  static var isSerenaMetalAvailableOrRequired: Bool {
    guard isSerenaMetalCompiledIn else { return false }
    return GPUTestEnvironment.requiresGPU || cachedMetalHardwareAvailable
  }

  static var isBundledWGPUAvailable: Bool {
    WebGPUDynamicLoader.isBundledStaticAvailable
  }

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

  @Test("Backend selection honors reference mode in automatic and hardwareOnly")
  func backendSelectionReferenceMode() throws {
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
  }

  @Test(
    "Explicit searchPaths and .wgpu override select bundled WebGPU before Metal",
    .enabled(
      if: SerenaGPUMetalBridgeTests.isBundledWGPUAvailable
        && HardwareTestEnv.isHardwareAvailableOrRequired
    )
  )
  func backendSelectionBundledWGPUPriority() throws {
    // Explicit non-empty `searchPaths` tries WebGPU first rather than silently picking Metal.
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
  }

  // MARK: - Native Apple Metal Default Selection, Parity & Surface Contracts

  @Test(
    "Apple Metal is selected automatically with unified-memory and native sentinel metadata",
    .enabled(if: SerenaGPUMetalBridgeTests.isSerenaMetalAvailableOrRequired)
  )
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
    #expect(pipelines.count == (hwExplicit.adapterInfo.supportsDualSourceBlending ? 19 : 18))
    #expect(pipelines.contains("effect"))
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

  @Test(
    "MetalHardwareRenderer end-to-end SDF, text & image parity (delta <= 1) and timings",
    .enabled(if: SerenaGPUMetalBridgeTests.isSerenaMetalAvailableOrRequired)
  )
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

  @Test(
    "MetalHardwareRenderer end-to-end layer & backdrop blur parity (delta <= 2) and timings",
    .enabled(if: SerenaGPUMetalBridgeTests.isSerenaMetalAvailableOrRequired)
  )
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

  @Test(
    "Metal GPUSurfaceTarget rejects null CAMetalLayer and non-Metal descriptors cleanly",
    .enabled(if: SerenaGPUMetalBridgeTests.isSerenaMetalAvailableOrRequired)
  )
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
}
