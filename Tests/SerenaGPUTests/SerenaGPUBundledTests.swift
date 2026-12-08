import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaGPU

@Suite("Bundled Static WebGPU Loader & Hardware Tests")
struct SerenaGPUBundledTests {
  static var isBundledStaticAvailable: Bool {
    WebGPUDynamicLoader.isBundledStaticAvailable
  }

  static var hasNoWebGPUEnvOverride: Bool {
    let env = SerenaConfiguration.environmentVariable("SERENA_WEBGPU_LIB")
    return env == nil || env?.isEmpty == true
  }

  static var isDefaultHardwareBackendAllowed: Bool {
    let envPref = GPUBackendPreference.envBackendPreference()
    guard envPref != .reference else { return false }
    #if !(SerenaMetal && (os(macOS) || os(iOS)))
      guard envPref != .metal else { return false }
    #endif
    return true
  }

  @Test("Bundled static WebGPU availability matches BundledWGPU trait")
  func bundledStaticAvailabilityMatchesTrait() {
    #if BundledWGPU && (os(macOS) || os(Linux) || os(Windows))
      #expect(WebGPULibraryBox.isBundledStaticAvailable == true)
      #expect(WebGPUDynamicLoader.isBundledStaticAvailable == true)
    #else
      #expect(WebGPULibraryBox.isBundledStaticAvailable == false)
      #expect(WebGPUDynamicLoader.isBundledStaticAvailable == false)
      let box = WebGPULibraryBox(bundledPath: WebGPULibraryBox.bundledLibrarySentinel)
      #expect(unsafe box.loadSymbol("wgpuCreateInstance") == nil)
      #expect(WebGPUNativeProcs.load(from: box) == nil)
    #endif
  }

  @Test(
    "Bundled static WebGPU resolves all C ABI procs",
    .enabled(if: SerenaGPUBundledTests.isBundledStaticAvailable)
  )
  func bundledStaticProcResolution() {
    #expect(WebGPULibraryBox.bundledLibrarySentinel == "<bundled:wgpu-native>")
    #expect(WebGPUDynamicLoader.bundledLibrarySentinel == "<bundled:wgpu-native>")

    let box = WebGPULibraryBox(bundledPath: WebGPULibraryBox.bundledLibrarySentinel)
    #expect(box.path == "<bundled:wgpu-native>")
    #expect(WebGPUNativeProcs.load(from: box) != nil)
    #expect(unsafe box.loadSymbol("wgpuCreateInstance") != nil)
    #expect(unsafe box.loadSymbol("wgpuDoesNotExist_SerenaTest") == nil)
    #expect(unsafe box.loadSymbol("") == nil)
    #expect(unsafe box.loadSymbol("wgpu\0CreateInstance") == nil)

    if Self.hasNoWebGPUEnvOverride {
      let probe = WebGPUDynamicLoader.probe()
      #expect(probe.adapterInfo.backendKind == .wgpuNative)
      #expect(probe.adapterInfo.libraryPath == "<bundled:wgpu-native>")
      #expect(probe.procTable?.isComplete == true)
      #expect(probe.probedCandidates == ["<bundled:wgpu-native>"])
    }
  }

  @Test(
    "Bundled static WebGPU compiles all WGSL shaders via Naga and renders Uber-SDF with parity",
    .enabled(
      if: SerenaGPUBundledTests.isBundledStaticAvailable
        && HardwareTestEnv.isHardwareAvailableOrRequired
    )
  )
  func bundledStaticHardwareRenderAndNagaValidation() throws {
    guard let loaded = WebGPUDynamicLoader.open() else {
      Issue.record("Expected bundled static WebGPU library to open")
      return
    }
    if Self.hasNoWebGPUEnvOverride {
      #expect(loaded.adapterInfo.backendKind == .wgpuNative)
      #expect(loaded.adapterInfo.libraryPath == "<bundled:wgpu-native>")
      #expect(loaded.procTable.isComplete)
    }

    // Verify direct WebGPUContext bootstrap on the statically linked library.
    let ctx = try WebGPUContext(library: loaded)
    #expect(ctx.adapterInfo.backendKind == .wgpuNative)
    #expect(ctx.maxTextureDimension2D >= 2_048)
    ctx.pushValidationScope()
    #expect(ctx.popValidationScope() == nil)

    // Verify explicit WebGPU preference compiles all WGSL shaders via Naga and matches ref.
    let width = 160
    let height = 120
    let clear = SIMD4<Float>(0.06, 0.08, 0.12, 1.0)
    var wgpu = try SerenaGPUBackend(
      width: width,
      height: height,
      clearColor: clear,
      executionMode: .hardwareOnly,
      backendPreference: .wgpu
    )
    var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

    #expect(wgpu.isUsingHardwareGPU == true)
    #expect(wgpu.adapterInfo.backendKind == .wgpuNative)
    if Self.hasNoWebGPUEnvOverride {
      #expect(wgpu.adapterInfo.libraryPath == "<bundled:wgpu-native>")
    }

    let validatedWGSL = try wgpu.validateAllWGSLShaders()
    let requiredShaders = [
      "classic", "windfoil", "pinned.rect", "pinned.shadow", "pinned.glyph",
      "backdropBlur", "backdropComposite", "layerBlur", "windfoilSprings",
      "blit", "presentBlit", "clear", "clearColor",
    ]
    for shader in requiredShaders {
      #expect(validatedWGSL.contains(shader), "Missing Naga validation for \(shader)")
    }

    let scene = Self.makeUberSDFScene()
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let diff = try wgpu.submitAndVerifyParity(
      against: &ref,
      globals: globals,
      instances: scene.span,
      channelTolerance: 2
    )
    #expect(
      diff.maxChannelDelta <= 2,
      "Bundled static Uber-SDF drift: maxDelta=\(diff.maxChannelDelta), psnr=\(diff.psnr)"
    )
    #expect(diff.mismatchedPixels == 0)
    #expect(wgpu.framebuffer.pixel(x: 40, y: 40).r > 150)
  }

  @Test(
    "Default hardware backend honors SerenaMetal default and env preference with parity",
    .enabled(
      if: SerenaGPUBundledTests.isBundledStaticAvailable
        && SerenaGPUBundledTests.isDefaultHardwareBackendAllowed
        && HardwareTestEnv.isHardwareAvailableOrRequired
    )
  )
  func defaultHardwareBackendHonorsPreferenceAndParity() throws {
    let width = 160
    let height = 120
    let clear = SIMD4<Float>(0.06, 0.08, 0.12, 1.0)
    let envPref = GPUBackendPreference.envBackendPreference()
    var defaultGPU = try SerenaGPUBackend(
      width: width,
      height: height,
      clearColor: clear,
      executionMode: .hardwareOnly
    )
    #expect(defaultGPU.isUsingHardwareGPU == true)
    #if SerenaMetal && (os(macOS) || os(iOS))
      if envPref == .automatic || envPref == .metal {
        #expect(defaultGPU.adapterInfo.backendKind == .metalNative)
        #expect(defaultGPU.adapterInfo.libraryPath == "<native:Metal>")
        let metalPipelines = try defaultGPU.validateAllWGSLShaders()
        #expect(metalPipelines.contains("uber.classic.sourceOver"))
        #expect(metalPipelines.contains("uber.windfoil.sourceOver"))
        #expect(metalPipelines.contains("clearColor"))
      } else {
        #expect(defaultGPU.adapterInfo.backendKind == .wgpuNative)
      }
    #else
      if envPref != .metal {
        #expect(defaultGPU.adapterInfo.backendKind == .wgpuNative)
      }
    #endif
    let scene = Self.makeUberSDFScene()
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    var defaultRef = SerenaRefBackend(width: width, height: height, clearColor: clear)
    let defaultDiff = try defaultGPU.submitAndVerifyParity(
      against: &defaultRef,
      globals: globals,
      instances: scene.span,
      channelTolerance: 2
    )
    #expect(defaultDiff.maxChannelDelta <= 2)
  }

  @Test("Disabled default candidates honestly return softwareReference even when bundled is active")
  func disabledDefaultCandidatesReturnSoftwareReference() {
    let missingPath = "/nonexistent/wgpu.dylib"
    let probe = WebGPUDynamicLoader.probe(
      searchPaths: [missingPath],
      includeDefaultCandidates: false
    )
    #expect(probe.adapterInfo.backendKind == .softwareReference)
    #expect(probe.adapterInfo.libraryPath == nil)
    #expect(probe.procTable == nil)
    #expect(probe.probedCandidates == [missingPath])

    let opened = WebGPUDynamicLoader.open(
      searchPaths: [missingPath],
      includeDefaultCandidates: false
    )
    let openedIsNil = opened == nil
    #expect(openedIsNil)

    let emptyProbe = WebGPUDynamicLoader.probe(
      searchPaths: [],
      includeDefaultCandidates: false
    )
    #expect(emptyProbe.adapterInfo.backendKind == .softwareReference)
    #expect(emptyProbe.adapterInfo.libraryPath == nil)
    #expect(emptyProbe.procTable == nil)
    #expect(emptyProbe.probedCandidates.isEmpty)
    let emptyOpened = WebGPUDynamicLoader.open(searchPaths: [], includeDefaultCandidates: false)
    let emptyOpenedIsNil = emptyOpened == nil
    #expect(emptyOpenedIsNil)
  }

  @Test("Explicit library filenames do not expand as directories and NUL paths are rejected")
  func explicitLibraryFilenameAndNulPathRegression() {
    // 1. SERENA_WEBGPU_LIB pointing at .dylib, .so, versioned .so.0, or .dll must NOT append
    //    nested "/libwgpu_native.*" directory candidates.
    for filePath in [
      "/opt/custom/libwgpu_native.dylib",
      "/opt/custom/libwgpu_native.so",
      "/opt/custom/libwgpu_native.so.0",
      "/opt/custom/libwebgpu_dawn.so.1.2",
      "C:\\wgpu\\wgpu_native.dll",
    ] {
      let candidates = WebGPUDynamicLoader.buildExplicitCandidates(
        searchPaths: [],
        envOverride: filePath
      )
      #expect(candidates.map(\.path) == [filePath])
    }

    // Directory envOverride (even with ".so." in an ancestor directory) still expands candidates.
    let dirEnv = WebGPUDynamicLoader.buildExplicitCandidates(
      searchPaths: [],
      envOverride: "/opt/build.so.1/lib"
    )
    #expect(dirEnv.first?.path == "/opt/build.so.1/lib")
    #expect(dirEnv.count == 1 + WebGPUDynamicLoader.defaultCandidates.count)

    // 2. searchPaths with .dylib and versioned .so.0 filenames probe only those exact paths.
    let fileSearchPaths = [
      "/nonexistent/custom/libwgpu_native.dylib",
      "/nonexistent/custom/libwgpu_native.so.0",
    ]
    let fileProbe = WebGPUDynamicLoader.probe(
      searchPaths: fileSearchPaths,
      includeDefaultCandidates: false
    )
    #expect(fileProbe.adapterInfo.backendKind == .softwareReference)
    #expect(fileProbe.probedCandidates == fileSearchPaths)

    // 3. Embedded NUL paths never truncate in dlopen and are safely rejected.
    let nulPath = "/nonexistent/wgpu\0.dylib"
    let nulOpened = WebGPUDynamicLoader.open(
      searchPaths: [nulPath],
      includeDefaultCandidates: false
    )
    let nulOpenedIsNil = nulOpened == nil
    #expect(nulOpenedIsNil)
    let nulProbe = WebGPUDynamicLoader.probe(
      searchPaths: [nulPath],
      includeDefaultCandidates: false
    )
    #expect(nulProbe.adapterInfo.backendKind == .softwareReference)

    // Even when prefixed by a real library on disk, an embedded NUL path must NOT load it.
    let localDynamic = ".serena-deps/webgpu/lib/\(WebGPUDynamicLoader.wgpuNativeLibraryName)"
    let poisonedPath = "\(localDynamic)\0.dylib"
    let poisonedOpened = WebGPUDynamicLoader.open(
      searchPaths: [poisonedPath],
      includeDefaultCandidates: false
    )
    let poisonedIsNil = poisonedOpened == nil
    #expect(poisonedIsNil)
  }

  @Test(
    "Resolution tier precedence: missing explicit falls through to bundled; valid overrides",
    .enabled(
      if: SerenaGPUBundledTests.isBundledStaticAvailable
        && SerenaGPUBundledTests.hasNoWebGPUEnvOverride
    )
  )
  func tierResolutionPrecedenceWithBundled() {
    let missingPath = "/nonexistent/tier1-override/libwgpu_native.dylib"
    let fallbackProbe = WebGPUDynamicLoader.probe(
      searchPaths: [missingPath],
      includeDefaultCandidates: true
    )
    #expect(fallbackProbe.adapterInfo.backendKind == .wgpuNative)
    #expect(fallbackProbe.adapterInfo.libraryPath == "<bundled:wgpu-native>")
    #expect(fallbackProbe.procTable?.isComplete == true)
    #expect(fallbackProbe.probedCandidates == [missingPath, "<bundled:wgpu-native>"])

    // If a local dynamic library exists, explicit searchPaths (Tier 1) beat bundled (Tier 2).
    let localDynamic = ".serena-deps/webgpu/lib/\(WebGPUDynamicLoader.wgpuNativeLibraryName)"
    let localOpened = WebGPUDynamicLoader.open(
      searchPaths: [localDynamic],
      includeDefaultCandidates: false
    )
    if localOpened != nil {
      let overrideProbe = WebGPUDynamicLoader.probe(
        searchPaths: [localDynamic],
        includeDefaultCandidates: true
      )
      #expect(overrideProbe.adapterInfo.backendKind == .wgpuNative)
      #expect(overrideProbe.adapterInfo.libraryPath == localDynamic)
      #expect(overrideProbe.procTable?.isComplete == true)
      #expect(overrideProbe.probedCandidates == [localDynamic])
    }
  }

  @Test(
    "Without BundledWGPU, default candidate probing omits the bundled sentinel",
    .enabled(if: !SerenaGPUBundledTests.isBundledStaticAvailable)
  )
  func tierResolutionPrecedenceWithoutBundled() {
    let missingPath = "/nonexistent/tier1-override/libwgpu_native.dylib"
    let fallbackProbe = WebGPUDynamicLoader.probe(
      searchPaths: [missingPath],
      includeDefaultCandidates: true
    )
    #expect(fallbackProbe.probedCandidates.first == missingPath)
    #expect(!fallbackProbe.probedCandidates.contains("<bundled:wgpu-native>"))
    #expect(fallbackProbe.probedCandidates.count > 1)
  }

  @Test(
    "Repeated WebGPUContext and WebGPULibraryBox init/deinit cycles never dlclose or double-free",
    .enabled(
      if: SerenaGPUBundledTests.isBundledStaticAvailable
        && HardwareTestEnv.isHardwareAvailableOrRequired
    )
  )
  func repeatedBundledContextInitDeinitCycles() throws {
    // Stress standalone bundled box lifecycle first to confirm deinit skips dlclose.
    for _ in 0..<16 {
      let box = WebGPULibraryBox(bundledPath: WebGPULibraryBox.bundledLibrarySentinel)
      #expect(unsafe box.loadSymbol("wgpuCreateInstance") != nil)
      #expect(unsafe box.loadSymbol("wgpuInstanceRelease") != nil)
    }

    // Stress full WebGPUContext init/poll/deinit cycles on bundled static lib.
    for _ in 0..<6 {
      guard let loaded = WebGPUDynamicLoader.open() else {
        Issue.record("Expected bundled static WebGPU library in lifecycle cycle")
        return
      }
      if Self.hasNoWebGPUEnvOverride {
        #expect(loaded.adapterInfo.libraryPath == "<bundled:wgpu-native>")
      }
      let ctx = try WebGPUContext(library: loaded)
      ctx.pushValidationScope()
      ctx.poll(wait: true)
      #expect(ctx.popValidationScope() == nil)
      #expect(ctx.adapterInfo.backendKind == .wgpuNative)
    }
  }
}

extension SerenaGPUBundledTests {
  private static func makeUberSDFScene() -> [GPUInstance] {
    [
      GPUInstance.shadow(
        rect: SIMD4(16, 16, 72, 56),
        radius: 12,
        color: Color(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.45),
        sigma: 5.0
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(16, 16, 72, 56),
        radius: 12,
        fill: Color(red: 0.88, green: 0.28, blue: 0.32, alpha: 1.0),
        border: Color(red: 0.98, green: 0.85, blue: 0.40, alpha: 1.0),
        borderWidth: 2.0
      ),
      GPUInstance(
        rect: SIMD4(96, 18, 48, 48),
        radii: SIMD4(repeating: 10),
        fill: Color(red: 0.15, green: 0.55, blue: 0.95, alpha: 1.0).simd,
        border: Color(red: 0.95, green: 0.40, blue: 0.20, alpha: 1.0).simd,
        params: SIMD4(2.5, PrimitiveKind.verticalGradient.shaderValue, 0, 1.0),
        uv: Color(red: 0.35, green: 0.90, blue: 0.65, alpha: 1.0).simd
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(24, 80, 32, 32),
        radius: 16,
        fill: Color(red: 0.25, green: 0.78, blue: 0.95, alpha: 1.0)
      ),
      GPUInstance(
        rect: SIMD4(96, 74, 48, 36),
        radii: SIMD4(96, 110, 120, 74),
        fill: Color(red: 0.95, green: 0.65, blue: 0.18, alpha: 1.0).simd,
        params: SIMD4(Float(1 | 2 | 4), PrimitiveKind.triangle.shaderValue, 0, 1.0),
        uv: SIMD4(144, 110, 0, 0)
      ),
    ]
  }
}
