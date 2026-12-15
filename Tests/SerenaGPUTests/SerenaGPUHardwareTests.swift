import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

internal enum HardwareTestEnv {
  private static let cachedHardwareProbe: Bool = {
    guard
      let backend = try? SerenaGPUBackend(
        width: 1,
        height: 1,
        executionMode: .automatic
      )
    else {
      return false
    }
    return backend.isUsingHardwareGPU
  }()

  static var isHardwareAvailableOrRequired: Bool {
    GPUTestEnvironment.requiresGPU || cachedHardwareProbe
  }

  // Metal availability alone cannot enable tests that explicitly select WebGPU.
  private static let cachedWebGPUProbe =
    (try? SerenaGPUBackend(
      width: 1, height: 1, executionMode: .hardwareOnly, backendPreference: .wgpu
    )) != nil

  static var isWebGPUAvailableOrRequired: Bool {
    GPUTestEnvironment.requiresGPU || cachedWebGPUProbe
  }

  static func makeHardwareBackend(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = SIMD4(0.05, 0.07, 0.10, 1.0)
  ) throws -> SerenaGPUBackend {
    try SerenaGPUBackend(
      width: width,
      height: height,
      clearColor: clearColor,
      executionMode: .hardwareOnly
    )
  }

  static func makeTestImage(width: Int, height: Int, seed: UInt8 = 0) -> RGBA8Framebuffer {
    var fb = RGBA8Framebuffer(width: width, height: height)
    for y in 0..<height {
      for x in 0..<width {
        let r = UInt8((((x * 255) / max(width - 1, 1)) + Int(seed)) & 0xFF)
        let g = UInt8((y * 255) / max(height - 1, 1))
        let b: UInt8 = ((x / 4 + y / 4) % 2 == 0) ? 220 : 40
        fb.setPixel(x: x, y: y, RGBA8Pixel(r: r, g: g, b: b, a: 255))
      }
    }
    return fb
  }

  static func makeTestGlyphPage(width: Int, height: Int, radius: Float = 6.5) -> GlyphPage {
    var bytes = [UInt8](repeating: 0, count: width * height)
    for y in 4..<24 {
      for x in 4..<24 {
        let dx = Float(x) - 13.5
        let dy = Float(y) - 13.5
        let dist = (dx * dx + dy * dy).squareRoot()
        let ring = abs(dist - radius)
        let cov = min(max(1.0 - (ring - 1.5), 0.0), 1.0)
        bytes[y * width + x] = UInt8((cov * 255.0).rounded())
      }
    }
    return GlyphPage(width: width, height: height, bytes: bytes)
  }

  static func makeOutlineStore() -> (WindfoilOutlineStore, Int, Int) {
    var outlines = WindfoilOutlineStore()
    let squareRec = outlines.register([
      QuadraticOutlinePiece(p0: SIMD2(0, 0), p1: SIMD2(6, 0), p2: SIMD2(12, 0)),
      QuadraticOutlinePiece(p0: SIMD2(12, 0), p1: SIMD2(12, 6), p2: SIMD2(12, 12)),
      QuadraticOutlinePiece(p0: SIMD2(12, 12), p1: SIMD2(6, 12), p2: SIMD2(0, 12)),
      QuadraticOutlinePiece(p0: SIMD2(0, 12), p1: SIMD2(0, 6), p2: SIMD2(0, 0)),
    ])
    let curvedRec = outlines.register([
      QuadraticOutlinePiece(p0: SIMD2(0, 0), p1: SIMD2(8, -2), p2: SIMD2(16, 0)),
      QuadraticOutlinePiece(p0: SIMD2(16, 0), p1: SIMD2(18, 8), p2: SIMD2(16, 16)),
      QuadraticOutlinePiece(p0: SIMD2(16, 16), p1: SIMD2(8, 18), p2: SIMD2(0, 16)),
      QuadraticOutlinePiece(p0: SIMD2(0, 16), p1: SIMD2(-2, 8), p2: SIMD2(0, 0)),
    ])
    return (outlines, squareRec, curvedRec)
  }
}

@Suite(
  "SerenaGPU Real WebGPU Hardware & Naga Parity",
  .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
)
struct SerenaGPUHardwareTests {
  // MARK: - 1. Dynamic Discovery & Real Naga WGSL Validation

  @Test("All shader pipeline variants compile cleanly on the active hardware GPU with zero errors")
  func realNagaWGSLValidation() throws {
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 64, height: 64)
    #expect(gpu.isUsingHardwareGPU == true)
    #expect(gpu.activeAdapterInfo != nil)
    #expect(gpu.adapterInfo.backendKind != .softwareReference)
    #expect(gpu.adapterInfo.maxTextureDimension2D >= 2_048)

    let validated = try gpu.validateAllWGSLShaders()
    if gpu.adapterInfo.backendKind == .metalNative {
      let requiredMetalPipelines = [
        "uber.classic.sourceOver", "uber.windfoil.sourceOver", "uber.windfoil.additive",
        "uber.windfoil.unitClamp",
        "uber.pinned.rect", "uber.pinned.shadow", "uber.pinned.glyph",
        "backdropBlur.down", "backdropBlur.up", "backdropComposite",
        "layerBlur.normal", "uber.windfoil.dstOut", "layerBlur.areaPrefilter",
        "layerBlur.shadowComposite", "clearColor", "effect",
        "presentBlit.rgba8Unorm", "presentBlit.bgra8Unorm", "presentBlit.bgra8UnormSRGB",
      ]
      for name in requiredMetalPipelines {
        #expect(validated.contains(name), "Missing Metal pipeline validation for \(name)")
      }
      if gpu.adapterInfo.supportsDualSourceBlending {
        #expect(validated.contains("uber.lcdDualSource"))
        #expect(validated.count == 20)
      }
    } else {
      let requiredNames = [
        "classic", "windfoil", "pinned.rect", "pinned.shadow", "pinned.glyph",
        "backdropBlur", "backdropComposite", "layerBlur",
        "blit", "presentBlit", "clear", "clearColor", "effect",
      ]
      for name in requiredNames {
        #expect(validated.contains(name), "Missing Naga validation for \(name)")
      }
      if gpu.adapterInfo.supportsDualSourceBlending {
        #expect(validated.contains("lcdDualSource"))
      }
    }
  }

  // MARK: - 2. All Uber Primitives GPU vs. SerenaRef Parity

  @Test("All Uber SDF primitives match SerenaRef within maxChannelDelta <= 2 and psnr > 40")
  func allUberPrimitivesHardwareParity() throws {
    let width = 320
    let height = 240
    let clear = SIMD4<Float>(0.06, 0.08, 0.12, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(
      width: width, height: height, clearColor: clear)
    var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

    let img = HardwareTestEnv.makeTestImage(width: 16, height: 16)
    let imgPage = gpu.registerImage(img)
    #expect(imgPage == ref.registerImage(img))

    let scene = Self.makeShapesScene() + Self.makeGradientsAndMediaScene(imagePage: imgPage)
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let diff = try gpu.submitAndVerifyParity(
      against: &ref, globals: globals, instances: scene.span, channelTolerance: 2
    )
    #expect(
      diff.maxChannelDelta <= 2,
      "Uber primitives drift: maxDelta=\(diff.maxChannelDelta), psnr=\(diff.psnr)"
    )
    #expect(diff.psnr > 40.0)
    #expect(diff.mismatchedPixels == 0)
  }

  // MARK: - 3. R8 Glyph Atlas & Windfoil Outlines GPU vs. SerenaRef Parity

  @Test("R8 glyph atlas and Windfoil texture_2d<u32> outlines match SerenaRef within delta <= 2")
  func glyphsAndWindfoilOutlinesHardwareParity() throws {
    let width = 220
    let height = 140
    let clear = SIMD4<Float>(0.04, 0.05, 0.08, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(
      width: width, height: height, clearColor: clear)
    var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

    let glyphPage = HardwareTestEnv.makeTestGlyphPage(width: 32, height: 32)
    let gPage = gpu.registerGlyphPage(glyphPage)
    #expect(gPage == ref.registerGlyphPage(glyphPage))

    let (outlines, squareRec, curvedRec) = HardwareTestEnv.makeOutlineStore()
    gpu.outlineStore = outlines
    ref.outlineStore = outlines

    let scene = Self.makeGlyphScene(gPage: gPage, squareRec: squareRec, curvedRec: curvedRec)
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let diff = try gpu.submitAndVerifyParity(
      against: &ref, globals: globals, instances: scene.span, channelTolerance: 2
    )
    #expect(gpu.shaderVariantState.activeVariant == .windfoil)
    #expect(
      diff.maxChannelDelta <= 2,
      "Glyph/Outline drift: maxDelta=\(diff.maxChannelDelta), psnr=\(diff.psnr)"
    )
  }

  @Test("Explicit packed Windfoil outline texels via setPackedOutlineTexels match SerenaRef")
  func packedOutlineTexelsHardwareParity() throws {
    let clear = SIMD4<Float>(0.04, 0.05, 0.08, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 80, height: 80, clearColor: clear)
    var ref = SerenaRefBackend(width: 80, height: 80, clearColor: clear)

    let (outlines, squareRec, _) = HardwareTestEnv.makeOutlineStore()
    ref.outlineStore = outlines
    gpu.setPackedOutlineTexels(Self.packSingleSquareRecordAtOffset1())

    let globals = GlobalsUniform(viewport: SIMD2(80, 80))
    let gpuInst = [
      GPUInstance(
        rect: SIMD4(20, 20, 32, 32), radii: SIMD4(24, 48, 2.0, 1.0), fill: Color.white.simd,
        border: SIMD4(1, 0, 0, 0), params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
      )
    ]
    let refInst = [
      GPUInstance(
        rect: SIMD4(20, 20, 32, 32), radii: SIMD4(24, 48, 2.0, 1.0), fill: Color.white.simd,
        border: SIMD4(Float(squareRec), 0, 0, 0),
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
      )
    ]
    try gpu.submit(globals: globals, instances: gpuInst.span)
    ref.submit(globals: globals, instances: refInst.span)
    let diff = gpu.verifyParity(against: &ref, channelTolerance: 2)
    #expect(diff.maxChannelDelta <= 2)
  }

  // MARK: - 4. Isolated Layers & BackdropBlur GPU vs. SerenaRef Parity

  @Test("Isolated layers (opacity, blur, rotation) & BackdropBlur match SerenaRef delta <= 3")
  func layersAndBackdropBlurHardwareParity() throws {
    let width = 220
    let height = 180
    let clear = SIMD4<Float>(0.05, 0.06, 0.09, 1.0)
    let gpu = try HardwareTestEnv.makeHardwareBackend(
      width: width, height: height, clearColor: clear)
    var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

    let scene = Self.makeLayersAndBackdropScene()
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let diff = try gpu.submitAndVerifyParity(
      against: &ref, globals: globals, instances: scene.span, channelTolerance: 3
    )
    #expect(
      diff.maxChannelDelta <= 3,
      "Layers/BackdropBlur drift: maxDelta=\(diff.maxChannelDelta), psnr=\(diff.psnr)"
    )
    #expect(diff.psnr > 38.0)
  }
}

// MARK: - Scene Builders

extension SerenaGPUHardwareTests {
  private static func makeShapesScene() -> [GPUInstance] {
    [
      GPUInstance.shadow(
        rect: SIMD4(12, 14, 60, 44), radius: 10,
        color: Color(red: 0, green: 0, blue: 0, alpha: 0.55), sigma: 5
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(12, 12, 60, 44), radius: 10,
        fill: Color(red: 0.2, green: 0.35, blue: 0.75, alpha: 1.0),
        border: Color(red: 0.9, green: 0.95, blue: 1.0, alpha: 1.0), borderWidth: 2.5
      ),
      GPUInstance(
        rect: SIMD4(84, 12, 60, 44), radii: SIMD4(repeating: -12),
        fill: Color(red: 0.16, green: 0.52, blue: 0.42, alpha: 1.0).simd,
        border: Color(red: 1.0, green: 0.82, blue: 0.3, alpha: 1.0).simd,
        params: SIMD4(1.0, PrimitiveKind.rect.shaderValue, 0, 1.0), uv: SIMD4(2.0, 4.0, 3.0, 1.5)
      ),
      GPUInstance(
        rect: SIMD4(156, 12, 60, 44), radii: SIMD4(repeating: 10),
        fill: Color(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.7).simd,
        params: SIMD4(2.0, PrimitiveKind.insetShadow.shaderValue, 4.0, 1.0), uv: SIMD4(2, 3, 0, 0)
      ),
      GPUInstance(
        rect: SIMD4(228, 12, 76, 44), radii: SIMD4(repeating: 8),
        fill: Color(red: 0.12, green: 0.16, blue: 0.24, alpha: 1.0).simd,
        border: Color(red: 1.0, green: 0.4, blue: 0.2, alpha: 1.0).simd,
        params: SIMD4(3.0, PrimitiveKind.verticalGradient.shaderValue, 0, 1.0),
        uv: Color(red: 0.2, green: 0.7, blue: 1.0, alpha: 1.0).simd
      ),
      GPUInstance(
        rect: SIMD4(12, 132, 68, 36), radii: SIMD4(18, 142, 72, 152),
        fill: Color(red: 1.0, green: 0.65, blue: 0.2, alpha: 1.0).simd,
        params: SIMD4(3.0, PrimitiveKind.segment.shaderValue, 1.0, 1.0)
      ),
      GPUInstance(
        rect: SIMD4(12, 156, 68, 28), radii: SIMD4(18, 170, 72, 170),
        fill: Color(red: 0.5, green: 0.85, blue: 1.0, alpha: 1.0).simd,
        params: SIMD4(2.5, PrimitiveKind.segment.shaderValue, 0.0, 1.0)
      ),
      GPUInstance(
        rect: SIMD4(92, 132, 52, 52), radii: SIMD4(92, 132, 144, 132),
        fill: Color(red: 0.8, green: 0.2, blue: 0.2, alpha: 0.6).simd,
        params: SIMD4(Float(1 | 2), PrimitiveKind.triangle.shaderValue, 0, 1.0),
        uv: SIMD4(144, 184, 0, 0)
      ),
      GPUInstance(
        rect: SIMD4(92, 132, 52, 52), radii: SIMD4(92, 132, 144, 184),
        fill: Color(red: 0.8, green: 0.2, blue: 0.2, alpha: 0.6).simd,
        params: SIMD4(Float(2 | 4), PrimitiveKind.triangle.shaderValue, 0, 1.0),
        uv: SIMD4(92, 184, 0, 0)
      ),
    ]
  }

  private static func makeGradientsAndMediaScene(imagePage: Int) -> [GPUInstance] {
    [
      GPUInstance(
        rect: SIMD4(12, 72, 60, 44), radii: SIMD4(repeating: 6),
        fill: Color(red: 0.95, green: 0.2, blue: 0.3, alpha: 1.0).simd,
        border: Color(red: 0.2, green: 0.3, blue: 0.95, alpha: 1.0).simd,
        params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0, 1.0),
        uv: SIMD4(1.0 / 60.0, 0.0, 0.0, 0.0)
      ),
      GPUInstance(
        rect: SIMD4(84, 72, 60, 44), radii: SIMD4(repeating: 10),
        fill: Color(red: 1.0, green: 0.95, blue: 0.35, alpha: 1.0).simd,
        border: Color(red: 0.45, green: 0.1, blue: 0.75, alpha: 1.0).simd,
        params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0, 1.0),
        uv: SIMD4(30, 22, 28, 22)
      ),
      GPUInstance(
        rect: SIMD4(156, 72, 60, 44), radii: SIMD4(repeating: 8),
        fill: Color(red: 1.0, green: 0.2, blue: 0.2, alpha: 1.0).simd,
        border: Color(red: 0.2, green: 0.9, blue: 0.8, alpha: 1.0).simd,
        params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0, 1.0),
        uv: SIMD4(30, 22, -1.0, 0.0)
      ),
      GPUInstance(
        rect: SIMD4(228, 72, 76, 44), radii: SIMD4(repeating: 8),
        fill: Color(red: 1.0, green: 0.9, blue: 0.2, alpha: 1.0).simd,
        border: Color(red: 0.3, green: 0.9, blue: 0.9, alpha: 1.0).simd,
        params: SIMD4(3.0, PrimitiveKind.dashedBorder.shaderValue, 0, 1.0),
        uv: SIMD4(8.0, 5.0, 2.0, 0.0)
      ),
      GPUInstance(
        rect: SIMD4(160, 132, 64, 64), radii: SIMD4(repeating: 10), fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(Float(imagePage), PrimitiveKind.image.shaderValue, 0, 0),
        uv: SIMD4(0, 0, 16, 16), clip: SIMD4(164, 136, 220, 192),
        fade: UberSDF.packFade(
          widths: SIMD4(4, 4, 4, 4), origins: SIMD4(164, 136, 220, 192),
          clip: SIMD4(164, 136, 220, 192), clipRadii: SIMD4(repeating: 8)
        )
      ),
      GPUInstance(
        rect: SIMD4(236, 132, 64, 64), radii: SIMD4(repeating: 4), fill: SIMD4(1, 1, 1, 0.9),
        params: SIMD4(Float(imagePage), PrimitiveKind.image.shaderValue, 4, 0),
        uv: SIMD4(0, 0, 16, 16)
      ),
    ]
  }

  private static func makeGlyphScene(
    gPage: Int,
    squareRec: Int,
    curvedRec: Int
  ) -> [GPUInstance] {
    [
      GPUInstance(
        rect: SIMD4(12, 16, 20, 20),
        fill: Color(red: 0.95, green: 0.92, blue: 0.85, alpha: 1.0).simd,
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, Float(gPage), 1.0),
        uv: SIMD4(4, 4, 0, 0)
      ),
      GPUInstance(
        rect: SIMD4(48, 16, 36, 36),
        fill: Color(red: 0.4, green: 0.85, blue: 1.0, alpha: 1.0).simd,
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, Float(gPage), 0.8),
        uv: SIMD4(4, 4, 20, 20)
      ),
      GPUInstance(
        rect: SIMD4(12, 68, 24, 24),
        fill: Color(red: 0.9, green: 0.5, blue: 0.9, alpha: 1.0).simd,
        params: SIMD4(0.45, PrimitiveKind.glyph.shaderValue, Float(gPage), 1.0),
        uv: SIMD4(4, 4, 20, 20)
      ),
      GPUInstance(
        rect: SIMD4(104, 16, 32, 32), radii: SIMD4(108, 44, 2.0, 1.0),
        fill: Color(red: 1.0, green: 0.75, blue: 0.3, alpha: 1.0).simd,
        border: SIMD4(Float(squareRec), 0, 0, 0),
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
      ),
      GPUInstance(
        rect: SIMD4(148, 16, 40, 40), radii: SIMD4(152, 50, 1.8, 1.5),
        fill: Color(red: 0.6, green: 1.0, blue: 0.5, alpha: 1.0).simd,
        border: SIMD4(Float(curvedRec), 0, 0, 0),
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.15)
      ),
    ]
  }

  private static func makeLayersAndBackdropScene() -> [GPUInstance] {
    [
      GPUInstance.roundedRect(
        rect: SIMD4(8, 8, 96, 72), radius: 10,
        fill: Color(red: 0.9, green: 0.25, blue: 0.2, alpha: 1.0)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(52, 24, 96, 72), radius: 10,
        fill: Color(red: 0.15, green: 0.65, blue: 0.95, alpha: 1.0)
      ),
      GPUInstance.backdropBlur(
        rect: SIMD4(24, 20, 92, 54), radii: SIMD4(repeating: 12), sigma: 6.0, opacity: 0.85
      ),
      GPUInstance.layerBegin(rect: SIMD4(12, 92, 76, 68), opacity: 0.55),
      GPUInstance.roundedRect(
        rect: SIMD4(12, 92, 48, 48), radius: 8,
        fill: Color(red: 1, green: 0.2, blue: 0.2, alpha: 1)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(36, 112, 48, 48), radius: 8,
        fill: Color(red: 0.2, green: 0.9, blue: 0.3, alpha: 1)
      ),
      GPUInstance.layerEnd(),
      GPUInstance.layerBegin(rect: SIMD4(110, 96, 44, 44), opacity: 0.9, blurSigma: 3.5),
      GPUInstance.roundedRect(
        rect: SIMD4(116, 102, 32, 32), radius: 6,
        fill: Color(red: 1.0, green: 0.85, blue: 0.2, alpha: 1.0)
      ),
      GPUInstance.layerEnd(),
      GPUInstance.layerBegin(
        rect: SIMD4(164, 98, 36, 36), opacity: 0.95, rotation: 0.35, pivot: SIMD2(182, 116)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(168, 102, 28, 28), radius: 4,
        fill: Color(red: 0.8, green: 0.4, blue: 1.0, alpha: 1.0)
      ),
      GPUInstance.layerEnd(),
    ]
  }

  private static func packSingleSquareRecordAtOffset1() -> [UInt32] {
    let pieces = [
      QuadraticOutlinePiece(p0: SIMD2(0, 0), p1: SIMD2(6, 0), p2: SIMD2(12, 0)),
      QuadraticOutlinePiece(p0: SIMD2(12, 0), p1: SIMD2(12, 6), p2: SIMD2(12, 12)),
      QuadraticOutlinePiece(p0: SIMD2(12, 12), p1: SIMD2(6, 12), p2: SIMD2(0, 12)),
      QuadraticOutlinePiece(p0: SIMD2(0, 12), p1: SIMD2(0, 6), p2: SIMD2(0, 0)),
    ]
    var texels: [SIMD4<UInt32>] = [
      .zero,
      SIMD4(2, 1, 0, 0),
      SIMD4(3, UInt32(pieces.count), 0, 0),
    ]
    for p in pieces {
      let rightEdge = max(p.p0.x, max(p.p1.x, p.p2.x))
      texels.append(
        SIMD4(p.p0.x.bitPattern, p.p0.y.bitPattern, p.p1.x.bitPattern, p.p1.y.bitPattern))
      texels.append(SIMD4(p.p2.x.bitPattern, p.p2.y.bitPattern, 0, rightEdge.bitPattern))
    }
    var words: [UInt32] = []
    words.reserveCapacity(texels.count * 4)
    for t in texels {
      words.append(contentsOf: [t.x, t.y, t.z, t.w])
    }
    return words
  }
}
