#if SerenaMetal && (os(macOS) || os(iOS))
  import SerenaCore
  import SerenaGPU
  import SerenaRef
  import SerenaRender
  import Testing

  @testable import SerenaMetal

  @Suite("SerenaMetal Parity: Core Primitives, Typography, Images & ClipFade")
  struct MetalParityTests {
    // MARK: - 1. Core Uber-SDF Primitives

    @Test("Core Uber-SDF primitives match SerenaRefBackend with maxChannelDelta <= 1")
    func coreUberSDFPrimitivesParity() throws {
      let width = 320
      let height = 240
      let clear = SIMD4<Float>(0.06, 0.08, 0.12, 1.0)
      let renderer = try MetalRenderer()
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

      let scene = Self.makeShapesScene() + Self.makeGradientsAndBordersScene()
      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
      let metalFB = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, layerPlan: .empty, retainedLayerIDs: [],
        keptDraw: .whole, variant: .windfoil, pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: scene.span)

      let diff = PixelDiff.compare(metalFB, ref.framebuffer, channelTolerance: 1)
      #expect(
        diff.maxChannelDelta <= 1,
        "Core Uber-SDF drift: maxDelta=\(diff.maxChannelDelta), mismatched=\(diff.mismatchedPixels)"
      )
      #expect(diff.mismatchedPixels == 0)
      #expect(renderer.lastSubmitTimings.commandBufferCount == 1)
      #expect(renderer.lastSubmitTimings.instanceCount == scene.count)
      #expect(renderer.lastSubmitTimings.drawCallCount > 0)
      #expect(renderer.lastSubmitTimings.layerPassCount == 0)
      #expect(!renderer.lastSubmitTimings.wasSkipped)
    }

    // MARK: - 2. Typography, Windfoil Outlines & Dual-Source LCD

    @Test("R8 glyph atlas, Windfoil outlines, & packed words match SerenaRef <= 1")
    func typographyAndWindfoilOutlinesParity() throws {
      let width = 220
      let height = 140
      let clear = SIMD4<Float>(0.04, 0.05, 0.08, 1.0)
      let renderer = try MetalRenderer()
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

      let page0 = MetalParityHelpers.makeTestGlyphPage(width: 32, height: 32, radius: 6.5)
      let page1 = MetalParityHelpers.makeTestGlyphPage(width: 32, height: 32, radius: 5.0)
      try renderer.uploadGlyphPage(page0)
      try renderer.uploadGlyphPage(page1)
      let g0 = ref.registerGlyphPage(page0)
      let g1 = ref.registerGlyphPage(page1)

      let (outlines, squareRec, curvedRec) = MetalParityHelpers.makeOutlineStore()
      try renderer.uploadOutlineStore(outlines)
      ref.outlineStore = outlines

      let scene = Self.makeTypographyScene(
        g0: g0, g1: g1, squareRec: squareRec, curvedRec: curvedRec)
      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
      let metalFB = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, variant: .windfoil, pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: scene.span)

      let diff = PixelDiff.compare(metalFB, ref.framebuffer, channelTolerance: 1)
      #expect(
        diff.maxChannelDelta <= 1,
        "Typography/Windfoil drift: maxDelta=\(diff.maxChannelDelta)"
      )
      #expect(diff.mismatchedPixels == 0)

      // Also verify raw packed Windfoil UInt32 word upload path matches SerenaRef <= 1.
      try renderer.uploadPackedOutlineWords(MetalParityHelpers.packSingleSquareOutlineWords())
      let packedInst = [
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
      var refPacked = SerenaRefBackend(width: 80, height: 80, clearColor: clear)
      refPacked.outlineStore = outlines
      let packedGlobals = GlobalsUniform(viewport: SIMD2(80, 80))
      let packedFB = try renderer.renderOffscreen(
        width: 80, height: 80, clearColor: clear, globals: packedGlobals,
        instances: packedInst.span, variant: .windfoil, pinnedEnabled: false
      )
      refPacked.submit(globals: packedGlobals, instances: refInst.span)
      let packedDiff = PixelDiff.compare(packedFB, refPacked.framebuffer, channelTolerance: 1)
      #expect(packedDiff.maxChannelDelta <= 1)
      #expect(packedDiff.mismatchedPixels == 0)
    }

    @Test("Dual-source LCD glyphs match analytic per-channel subpixel blend and SerenaRef <= 1")
    func dualSourceLCDSubpixelParity() throws {
      let width = 120
      let height = 80
      let clear = SIMD4<Float>(0.10, 0.14, 0.22, 1.0)
      let renderer = try MetalRenderer()
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

      let lcdPage = MetalParityHelpers.makeLCDGlyphPage(width: 48, height: 24)
      let grayPage = MetalParityHelpers.makeTestGlyphPage(width: 32, height: 32)
      try renderer.uploadGlyphPage(lcdPage)
      try renderer.uploadGlyphPage(grayPage)
      _ = ref.registerGlyphPage(lcdPage)
      _ = ref.registerGlyphPage(grayPage)

      let (outlines, squareRec, _) = MetalParityHelpers.makeOutlineStore()
      try renderer.uploadOutlineStore(outlines)
      ref.outlineStore = outlines

      let uniformScene: [GPUInstance] = [
        GPUInstance.roundedRect(
          rect: SIMD4(8, 8, 40, 28), radius: 6,
          fill: Color(red: 0.25, green: 0.55, blue: 0.85, alpha: 1.0)
        ),
        GPUInstance(
          rect: SIMD4(56, 8, 20, 20), fill: Color(red: 0.95, green: 0.9, blue: 0.8, alpha: 1).simd,
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 1, 1.0), uv: SIMD4(4, 4, 0, 0)
        ),
        GPUInstance(
          rect: SIMD4(82, 8, 28, 28), radii: SIMD4(86, 32, 1.8, 1.0), fill: Color.white.simd,
          border: SIMD4(Float(squareRec), 0, 0, 0),
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
        ),
      ]
      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
      let uniformMetal = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: uniformScene.span, variant: .lcdDualSource, pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: uniformScene.span)
      let uniformDiff = PixelDiff.compare(uniformMetal, ref.framebuffer, channelTolerance: 1)
      #expect(uniformDiff.maxChannelDelta <= 1)
      #expect(uniformDiff.mismatchedPixels == 0)

      let fg = SIMD4<Float>(0.9, 0.8, 0.7, 1.0)
      let subpixelScene: [GPUInstance] = [
        GPUInstance(
          rect: SIMD4(10, 10, 8, 12), radii: SIMD4(1.0, 0, 0, 0), fill: fg,
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0), uv: SIMD4(6, 2, 0, 0)
        ),
        GPUInstance(
          rect: SIMD4(40, 10, 32, 32), radii: SIMD4(44.25, 36.0, 2.0, 1.0),
          fill: Color.white.simd, border: SIMD4(Float(squareRec), 0, 0, 2.0),
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
        ),
      ]
      let lcdFB = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: subpixelScene.span, variant: .lcdDualSource, pinnedEnabled: false
      )
      let cov = SIMD3<Float>(240.0 / 255.0, 140.0 / 255.0, 40.0 / 255.0)
      let meanA = fg.w * (cov.x + cov.y + cov.z) / 3.0
      let expectedLinear = SIMD4<Float>(
        fg.x * cov.x + clear.x * (1.0 - fg.w * cov.x),
        fg.y * cov.y + clear.y * (1.0 - fg.w * cov.y),
        fg.z * cov.z + clear.z * (1.0 - fg.w * cov.z),
        meanA + clear.w * (1.0 - meanA)
      )
      let expectedPx = RGBA8Framebuffer.encodeSRGB(expectedLinear)
      let sampled = lcdFB.pixel(x: 12, y: 14)
      let lcdDelta = max(
        max(abs(Int(sampled.r) - Int(expectedPx.r)), abs(Int(sampled.g) - Int(expectedPx.g))),
        max(abs(Int(sampled.b) - Int(expectedPx.b)), abs(Int(sampled.a) - Int(expectedPx.a)))
      )
      #expect(lcdDelta <= 1)
      #expect(sampled.r > sampled.g && sampled.g > sampled.b)
      #expect(lcdFB.pixel(x: 56, y: 24) == .white)
    }

    // MARK: - 3. Images & Analytic clipFade

    @Test("Images (linear, nearest, tinted) and smoothstep/linear clipFade match SerenaRef <= 1")
    func imagesAndClipFadeParity() throws {
      let width = 260
      let height = 160
      let clear = SIMD4<Float>(0.05, 0.07, 0.11, 1.0)
      let renderer = try MetalRenderer()
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

      let img0 = MetalParityHelpers.makeTestImage(width: 16, height: 16, seed: 0)
      let img1 = MetalParityHelpers.makeTestImage(width: 16, height: 16, seed: 110)
      try renderer.uploadImage(img0)
      try renderer.uploadImage(img1)
      let p0 = ref.registerImage(img0)
      let p1 = ref.registerImage(img1)

      let smoothFade = UberSDF.packFade(
        widths: SIMD4(8, 8, 8, 8), origins: SIMD4(12, 12, 84, 84),
        clip: SIMD4(12, 12, 84, 84), clipRadii: SIMD4(repeating: 10)
      )
      let linearFade = UberSDF.packFade(
        widths: SIMD4(-10, -10, -10, -10), origins: SIMD4(96, 12, 168, 84),
        clip: SIMD4(96, 12, 168, 84), clipRadii: SIMD4(repeating: -12)
      )
      let scene: [GPUInstance] = [
        GPUInstance.image(
          rect: SIMD4(10, 10, 76, 76), uv: SIMD4(0, 0, 16, 16), pageIndex: p0,
          radii: SIMD4(repeating: 8), opacity: 1.0, tint: nil, nearest: false,
          clip: SIMD4(12, 12, 84, 84), fade: smoothFade
        ),
        GPUInstance.image(
          rect: SIMD4(94, 10, 76, 76), uv: SIMD4(0, 0, 16, 16), pageIndex: p1,
          radii: SIMD4(repeating: 4), opacity: 0.9, tint: nil, nearest: true,
          clip: SIMD4(96, 12, 168, 84), fade: linearFade
        ),
        GPUInstance.image(
          rect: SIMD4(182, 14, 64, 64), uv: SIMD4(0, 0, 16, 16), pageIndex: p0,
          radii: SIMD4(repeating: 12), opacity: 0.85,
          tint: Color(red: 1.0, green: 0.6, blue: 0.2, alpha: 1.0), nearest: false
        ),
        GPUInstance(
          rect: SIMD4(16, 98, 224, 48), radii: SIMD4(repeating: 10),
          fill: Color(red: 0.3, green: 0.85, blue: 0.65, alpha: 1.0).simd,
          params: SIMD4(0, PrimitiveKind.rect.shaderValue, 0, 1.0),
          clip: SIMD4(24, 102, 232, 142),
          fade: UberSDF.packFade(
            widths: SIMD4(14, -8, 14, -8), origins: SIMD4(24, 102, 232, 142),
            clip: SIMD4(24, 102, 232, 142), clipRadii: SIMD4(8, 12, 8, 12)
          )
        ),
      ]
      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
      let metalFB = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, variant: .windfoil, pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: scene.span)

      let diff = PixelDiff.compare(metalFB, ref.framebuffer, channelTolerance: 1)
      #expect(
        diff.maxChannelDelta <= 1,
        "Images/ClipFade drift: maxDelta=\(diff.maxChannelDelta)"
      )
      #expect(diff.mismatchedPixels == 0)
    }
  }

  // MARK: - Scene Builders

  extension MetalParityTests {
    private static func makeShapesScene() -> [GPUInstance] {
      [
        GPUInstance.shadow(
          rect: SIMD4(12, 16, 56, 40), radius: 10,
          color: Color(red: 0, green: 0, blue: 0, alpha: 0.55), sigma: 5.0
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(12, 14, 56, 40), radius: 0,
          fill: Color(red: 0.78, green: 0.24, blue: 0.28, alpha: 1.0)
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(80, 14, 56, 40), radius: 10,
          fill: Color(red: 0.2, green: 0.38, blue: 0.78, alpha: 1.0),
          border: Color(red: 0.9, green: 0.95, blue: 1.0, alpha: 1.0), borderWidth: 2.5
        ),
        GPUInstance(
          rect: SIMD4(148, 14, 60, 44), radii: SIMD4(repeating: -12),
          fill: Color(red: 0.16, green: 0.52, blue: 0.42, alpha: 1.0).simd,
          border: Color(red: 1.0, green: 0.82, blue: 0.3, alpha: 1.0).simd,
          params: SIMD4(1.0, PrimitiveKind.rect.shaderValue, 0, 1.0),
          uv: SIMD4(2.0, 4.0, 3.0, 1.5)
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(222, 14, 44, 44), radius: 22,
          fill: Color(red: 0.95, green: 0.45, blue: 0.15, alpha: 1.0),
          border: Color.white, borderWidth: 2.0
        ),
        GPUInstance(
          rect: SIMD4(12, 132, 72, 36), radii: SIMD4(18, 140, 78, 160),
          fill: Color(red: 1.0, green: 0.65, blue: 0.2, alpha: 1.0).simd,
          params: SIMD4(3.0, PrimitiveKind.segment.shaderValue, 1.0, 1.0)
        ),
        GPUInstance(
          rect: SIMD4(12, 174, 72, 24), radii: SIMD4(18, 186, 78, 186),
          fill: Color(red: 0.5, green: 0.85, blue: 1.0, alpha: 1.0).simd,
          params: SIMD4(2.5, PrimitiveKind.segment.shaderValue, 0.0, 1.0)
        ),
        GPUInstance(
          rect: SIMD4(96, 132, 56, 56), radii: SIMD4(96, 132, 152, 132),
          fill: Color(red: 0.85, green: 0.22, blue: 0.28, alpha: 0.7).simd,
          params: SIMD4(Float(1 | 2), PrimitiveKind.triangle.shaderValue, 0, 1.0),
          uv: SIMD4(152, 188, 0, 0)
        ),
        GPUInstance(
          rect: SIMD4(96, 132, 56, 56), radii: SIMD4(96, 132, 152, 188),
          fill: Color(red: 0.85, green: 0.22, blue: 0.28, alpha: 0.7).simd,
          params: SIMD4(Float(2 | 4), PrimitiveKind.triangle.shaderValue, 0, 1.0),
          uv: SIMD4(96, 188, 0, 0)
        ),
      ]
    }

    private static func makeGradientsAndBordersScene() -> [GPUInstance] {
      [
        GPUInstance(
          rect: SIMD4(12, 72, 64, 44), radii: SIMD4(repeating: 8),
          fill: Color(red: 0.95, green: 0.2, blue: 0.3, alpha: 1.0).simd,
          border: Color(red: 0.2, green: 0.35, blue: 0.95, alpha: 1.0).simd,
          params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0, 1.0),
          uv: SIMD4(1.0 / 64.0, 0.0, 0.0, 0.0)
        ),
        GPUInstance(
          rect: SIMD4(88, 72, 64, 44), radii: SIMD4(repeating: 8),
          fill: Color(red: 0.12, green: 0.18, blue: 0.28, alpha: 1.0).simd,
          border: Color(red: 1.0, green: 0.4, blue: 0.2, alpha: 1.0).simd,
          params: SIMD4(3.0, PrimitiveKind.verticalGradient.shaderValue, 0, 1.0),
          uv: Color(red: 0.2, green: 0.72, blue: 1.0, alpha: 1.0).simd
        ),
        GPUInstance(
          rect: SIMD4(164, 72, 60, 44), radii: SIMD4(repeating: 10),
          fill: Color(red: 1.0, green: 0.95, blue: 0.35, alpha: 1.0).simd,
          border: Color(red: 0.45, green: 0.1, blue: 0.75, alpha: 1.0).simd,
          params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0, 1.0),
          uv: SIMD4(30, 22, 28, 22)
        ),
        GPUInstance(
          rect: SIMD4(236, 72, 72, 44), radii: SIMD4(repeating: 8),
          fill: Color(red: 1.0, green: 0.9, blue: 0.2, alpha: 1.0).simd,
          border: Color(red: 0.3, green: 0.9, blue: 0.9, alpha: 1.0).simd,
          params: SIMD4(3.0, PrimitiveKind.dashedBorder.shaderValue, 0, 1.0),
          uv: SIMD4(8.0, 5.0, 2.0, 0.0)
        ),
        GPUInstance(
          rect: SIMD4(172, 132, 64, 52), radii: SIMD4(repeating: 10),
          fill: Color(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.7).simd,
          params: SIMD4(2.0, PrimitiveKind.insetShadow.shaderValue, 4.0, 1.0),
          uv: SIMD4(2, 3, 0, 0)
        ),
      ]
    }

    private static func makeTypographyScene(
      g0: Int,
      g1: Int,
      squareRec: Int,
      curvedRec: Int
    ) -> [GPUInstance] {
      [
        GPUInstance(
          rect: SIMD4(12, 16, 20, 20),
          fill: Color(red: 0.95, green: 0.92, blue: 0.85, alpha: 1.0).simd,
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, Float(g0), 1.0),
          uv: SIMD4(4, 4, 0, 0)
        ),
        GPUInstance(
          rect: SIMD4(44, 16, 20, 20),
          fill: Color(red: 1.0, green: 0.78, blue: 0.25, alpha: 1.0).simd,
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, Float(g1), 1.0),
          uv: SIMD4(4, 4, 0, 0)
        ),
        GPUInstance(
          rect: SIMD4(12, 56, 36, 36),
          fill: Color(red: 0.4, green: 0.85, blue: 1.0, alpha: 1.0).simd,
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, Float(g0), 0.85),
          uv: SIMD4(4, 4, 20, 20)
        ),
        GPUInstance(
          rect: SIMD4(60, 58, 24, 24),
          fill: Color(red: 0.9, green: 0.5, blue: 0.9, alpha: 1.0).simd,
          params: SIMD4(0.45, PrimitiveKind.glyph.shaderValue, Float(g0), 1.0),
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
  }
#endif
