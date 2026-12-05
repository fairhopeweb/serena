import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@Suite("SerenaRef Edge Cases & Review Regressions")
struct SerenaRefEdgeCaseTests {
  // MARK: - Viewport Edge Cases & Sync/Parallel Parity

  @Test("Non-tile-aligned viewports (1x1, 13x7, 65x33) and 0x0 viewport match sync vs parallel")
  func oddAndEmptyViewportParity() async {
    let emptyGlobals = GlobalsUniform(viewport: .zero)
    var emptySync = SerenaRefBackend(width: 0, height: 0)
    let sample = [GPUInstance.roundedRect(rect: SIMD4(0, 0, 10, 10), fill: .white)]
    emptySync.submit(globals: emptyGlobals, instances: sample.span)
    #expect(emptySync.framebuffer.bytes.isEmpty)

    var emptyPar = SerenaRefBackend(width: 0, height: 0)
    await emptyPar.submitParallel(globals: emptyGlobals, instances: sample)
    #expect(emptyPar.framebuffer.bytes.isEmpty)

    for (w, h) in [(1, 1), (13, 7), (65, 33)] {
      let globals = GlobalsUniform(viewport: SIMD2(Float(w), Float(h)))
      let instances = [
        GPUInstance.roundedRect(
          rect: SIMD4(0, 0, Float(w), Float(h)),
          radius: 3,
          fill: Color.srgb(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0),
          border: .white,
          borderWidth: 1
        ),
        GPUInstance.shadow(
          rect: SIMD4(2, 1, max(Float(w - 4), 1), max(Float(h - 2), 1)),
          radius: 2,
          color: Color(red: 0, green: 0, blue: 0, alpha: 0.5),
          sigma: 2
        ),
      ]
      var syncBackend = SerenaRefBackend(width: w, height: h, clearColor: Color.black.simd)
      syncBackend.submit(globals: globals, instances: instances.span)
      var parBackend = SerenaRefBackend(width: w, height: h, clearColor: Color.black.simd)
      await parBackend.submitParallel(globals: globals, instances: instances)

      let diff = PixelDiff.compare(syncBackend.framebuffer, parBackend.framebuffer)
      #expect(diff.maxChannelDelta == 0)
      #expect(diff.mismatchedPixels == 0)
      #expect(diff.psnr == .infinity)
    }
  }

  // MARK: - Degenerate Geometry, NaN, & Analytic Shadow Edge Cases

  @Test("Zero/negative rects, inverted clips, NaN inputs, and degenerate primitives draw nothing")
  func degenerateAndNaNInputs() {
    let clip = ClipEvaluator(clip: GPUInstance.noClip, fade: .zero)
    let invertedClip = ClipEvaluator(clip: SIMD4(20, 20, 10, 10), fade: .zero)
    #expect(invertedClip.alpha(at: SIMD2(15, 15)) == 0.0)

    let zeroClip = ClipEvaluator(clip: SIMD4(10, 10, 10, 20), fade: .zero)
    #expect(zeroClip.alpha(at: SIMD2(10, 15)) == 0.0)

    let zeroRect = GPUInstance.roundedRect(rect: SIMD4(5, 5, 0, 20), fill: .white)
    let negRect = GPUInstance.roundedRect(rect: SIMD4(5, 5, -10, 20), fill: .white)
    let zeroSeg = GPUInstance(
      rect: SIMD4(0, 0, 20, 20),
      radii: SIMD4(2, 2, 18, 18),
      fill: Color.white.simd,
      params: SIMD4(0.0, PrimitiveKind.segment.shaderValue, 1.0, 1.0)
    )
    let collinearTri = GPUInstance(
      rect: SIMD4(0, 0, 20, 20),
      radii: SIMD4(0, 0, 10, 10),
      fill: Color.white.simd,
      params: SIMD4(7, PrimitiveKind.triangle.shaderValue, 0, 1.0),
      uv: SIMD4(20, 20, 0, 0)
    )
    let divZeroRadial = GPUInstance(
      rect: SIMD4(0, 0, 20, 20),
      fill: Color.white.simd,
      border: Color.black.simd,
      params: SIMD4(0, PrimitiveKind.radialGradient.shaderValue, 0, 1.0),
      uv: SIMD4(10, 10, 10, 0)  // uv.w == 0
    )
    let nanRect = GPUInstance.roundedRect(
      rect: SIMD4(.nan, 0, 10, 10),
      radius: .nan,
      fill: Color(red: .nan, green: .infinity, blue: -.infinity, alpha: .nan)
    )

    #expect(UberSDF.evaluate(instance: zeroRect, at: SIMD2(5, 10), clip: clip) == .zero)
    #expect(UberSDF.evaluate(instance: negRect, at: SIMD2(5, 10), clip: clip) == .zero)
    #expect(UberSDF.evaluate(instance: zeroSeg, at: SIMD2(10, 10), clip: clip) == .zero)
    #expect(UberSDF.evaluate(instance: collinearTri, at: SIMD2(10, 10), clip: clip) == .zero)
    #expect(UberSDF.evaluate(instance: divZeroRadial, at: SIMD2(10, 10), clip: clip) == .zero)
    #expect(RGBA8Framebuffer.quantizeByte(.nan) == 0)
    #expect(RGBA8Framebuffer.quantizeByte(.infinity) == 0)
    #expect(RGBA8Framebuffer.quantizeByte(-.infinity) == 0)

    var backend = SerenaRefBackend(width: 24, height: 24, clearColor: Color.black.simd)
    let allBad = [zeroRect, negRect, zeroSeg, collinearTri, divZeroRadial, nanRect]
    backend.submit(globals: GlobalsUniform(viewport: SIMD2(24, 24)), instances: allBad.span)
    let diff = PixelDiff.compare(
      backend.framebuffer, RGBA8Framebuffer(width: 24, height: 24, clear: .black)
    )
    #expect(diff.maxChannelDelta == 0)
  }

  @Test("analyticShadow handles sigma <= 0, non-finite sigma, negative radii, and empty half")
  func analyticShadowEdgeCases() {
    let half = SIMD2<Float>(20, 20)
    let radii = SIMD4<Float>(repeating: 6)

    // Non-finite sigma returns 0 cleanly.
    #expect(UberSDF.analyticShadow(point: .zero, half: half, sigma: .nan, radii: radii) == 0.0)
    #expect(UberSDF.analyticShadow(point: .zero, half: half, sigma: .infinity, radii: radii) == 0.0)
    #expect(UberSDF.analyticShadow(point: .zero, half: SIMD2(0, 10), sigma: 4, radii: radii) == 0.0)

    // sigma <= 0 returns exact sharp rounded-box coverage.
    let insideZero = UberSDF.analyticShadow(point: .zero, half: half, sigma: 0.0, radii: radii)
    let insideNeg = UberSDF.analyticShadow(point: .zero, half: half, sigma: -2.0, radii: radii)
    let outsideZero = UberSDF.analyticShadow(
      point: SIMD2(25, 0), half: half, sigma: 0.0, radii: radii
    )
    let cornerZero = UberSDF.analyticShadow(
      point: SIMD2(19.5, 19.5), half: half, sigma: 0.0, radii: radii
    )
    #expect(insideZero == 1.0)
    #expect(insideNeg == 1.0)
    #expect(outsideZero == 0.0)
    #expect(cornerZero == 0.0)

    // Negative/oversized radii are sanitized without NaN.
    let negRadVal = UberSDF.analyticShadow(
      point: SIMD2(10, 10), half: half, sigma: 3.0, radii: SIMD4(repeating: -50)
    )
    #expect(negRadVal.isFinite && negRadVal > 0.0 && negRadVal <= 1.0)
  }

  // MARK: - Per-Side Border Overflow & Correlated AA Coverage

  @Test("Per-side border >= rect covers fill completely and opaque border AA edge never bleeds")
  func borderOverflowAndCorrelatedAA() {
    let red = Color(red: 1, green: 0, blue: 0, alpha: 1)
    let blue = Color(red: 0, green: 0, blue: 1, alpha: 1)

    // Per-side border widths summing >= rect width: inner fill must be completely covered.
    let fullPerSide = GPUInstance(
      rect: SIMD4(4, 4, 20, 20),
      fill: red.simd,
      border: blue.simd,
      params: SIMD4(12, PrimitiveKind.rect.shaderValue, 0, 1.0),
      uv: SIMD4(0, 12, 0, 12)
    )
    var backend = SerenaRefBackend(width: 32, height: 32)
    backend.submit(globals: GlobalsUniform(viewport: SIMD2(32, 32)), instances: [fullPerSide].span)
    for y in 6..<22 {
      for x in 6..<22 {
        #expect(backend.framebuffer.pixel(x: x, y: y) == RGBA8Pixel(r: 0, g: 0, b: 255, a: 255))
      }
    }

    // Opaque border over contrasting fill at a fractional outer AA edge: zero fill bleed!
    let aaRect = GPUInstance.roundedRect(
      rect: SIMD4(10.5, 10.5, 20, 20),
      radius: 0,
      fill: red,
      border: blue,
      borderWidth: 3
    )
    let clip = ClipEvaluator(clip: GPUInstance.noClip, fade: .zero)
    let edgeSample = UberSDF.evaluate(instance: aaRect, at: SIMD2(10.5, 20.5), clip: clip)
    #expect(edgeSample.x == 0.0)  // Zero red fill bleed at outer AA edge!
    #expect(abs(edgeSample.z - 0.5) < 1e-4)
    #expect(abs(edgeSample.w - 0.5) < 1e-4)
  }

  // MARK: - Unrotated Glyph Bounds & Atlas Bleed Guard

  @Test(
    "Unrotated glyph respects rect bounds, filtered glyph clamps UV subrect, outline guards gamma")
  func glyphBoundsAndAtlasBleed() {
    // 8x8 glyph page filled with 255 everywhere except 4x4 subrect [0..4, 0..4] filled with 64.
    var bytes = [UInt8](repeating: 255, count: 64)
    for y in 0..<4 {
      for x in 0..<4 {
        bytes[y * 8 + x] = 64
      }
    }
    let page = GlyphPage(width: 8, height: 8, bytes: bytes)
    let resources = AtlasResources(glyphPages: [page])
    let clip = ClipEvaluator(clip: GPUInstance.noClip, fade: .zero)

    // Unrotated glyph at rect [10, 10, 4, 4]: pixels outside [10, 14) must return .zero!
    let unrot = GPUInstance(
      rect: SIMD4(10, 10, 4, 4),
      fill: Color.white.simd,
      params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0),
      uv: SIMD4(0, 0, 0, 0)
    )
    #expect(
      UberSDF.evaluate(instance: unrot, at: SIMD2(9.5, 11.5), clip: clip, resources: resources)
        == .zero)
    #expect(
      UberSDF.evaluate(instance: unrot, at: SIMD2(14.5, 11.5), clip: clip, resources: resources)
        == .zero)
    #expect(
      UberSDF.evaluate(instance: unrot, at: SIMD2(11.5, 11.5), clip: clip, resources: resources).w
        > 0.2)

    // Filtered glyph scaled from UV subrect [0, 0, 4, 4]: edge sample must NOT bleed 255 neighbors!
    let filtered = GPUInstance(
      rect: SIMD4(0, 0, 8, 8),
      fill: Color.white.simd,
      params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0),
      uv: SIMD4(0, 0, 4, 4)
    )
    let edgeVal = UberSDF.evaluate(
      instance: filtered, at: SIMD2(7.5, 3.5), clip: clip, resources: resources
    )
    #expect(abs(edgeVal.w - (64.0 / 255.0)) < 1e-3)

    // Outline glyph with negative gamma returns .zero safely.
    var store = WindfoilOutlineStore()
    let rec = store.register([
      QuadraticOutlinePiece(p0: SIMD2(0, 0), p1: SIMD2(5, 0), p2: SIMD2(10, 0)),
      QuadraticOutlinePiece(p0: SIMD2(10, 0), p1: SIMD2(10, 5), p2: SIMD2(10, 10)),
      QuadraticOutlinePiece(p0: SIMD2(10, 10), p1: SIMD2(5, 10), p2: SIMD2(0, 10)),
      QuadraticOutlinePiece(p0: SIMD2(0, 10), p1: SIMD2(0, 5), p2: SIMD2(0, 0)),
    ])
    let outlineRes = AtlasResources(outlineStore: store)
    let badGammaOutline = GPUInstance(
      rect: SIMD4(0, 0, 20, 20),
      radii: SIMD4(0, 10, 1, 1),
      fill: Color.white.simd,
      border: SIMD4(Float(rec), 0, 0, 0),
      params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, -1.0)
    )
    #expect(
      UberSDF.evaluate(
        instance: badGammaOutline, at: SIMD2(5, 5), clip: clip, resources: outlineRes)
        == .zero
    )
  }

  // MARK: - Nested Blurred/Rotated Layers Across Tile Boundaries & Stray Layer Records

  @Test("Nested blurred/rotated layers respect outer bounds & opacity across 64x32 tile boundaries")
  func nestedLayersAcrossTileBoundaries() async {
    let width = 128
    let height = 64
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    // Outer local layer has zero rect (must infer bounds from nested blurred+rotated child!)
    // and clips to [0, 0, 80, 48] at 0.5 opacity, crossing both x = 64 and y = 32 tile edges!
    let outerClip = SIMD4<Float>(0, 0, 80, 48)
    let instances = [
      GPUInstance(
        rect: .zero,
        fill: SIMD4(0, 0, 0, 0.5),
        params: SIMD4(0, PrimitiveKind.layer.shaderValue, 0, 0),
        clip: outerClip
      ),
      GPUInstance(
        rect: SIMD4(52, 20, 40, 24),
        fill: SIMD4(0, 0, 0, 1.0),
        border: SIMD4(0, 0.25, 72, 32),
        params: SIMD4(0, PrimitiveKind.layer.shaderValue, 3.0, 0)
      ),
      GPUInstance.roundedRect(rect: SIMD4(52, 20, 40, 24), fill: .white),
      GPUInstance(rect: .zero, params: SIMD4(0, PrimitiveKind.layerEnd.shaderValue, 0, 0)),
      GPUInstance(rect: .zero, params: SIMD4(0, PrimitiveKind.layerEnd.shaderValue, 0, 0)),
    ]

    var syncBackend = SerenaRefBackend(width: width, height: height, clearColor: Color.black.simd)
    syncBackend.submit(globals: globals, instances: instances.span)
    var parBackend = SerenaRefBackend(width: width, height: height, clearColor: Color.black.simd)
    await parBackend.submitParallel(globals: globals, instances: instances)

    // Bit-exact sync vs parallel parity.
    #expect(PixelDiff.compare(syncBackend.framebuffer, parBackend.framebuffer).maxChannelDelta == 0)

    let fb = syncBackend.framebuffer
    // Visible across x = 64 tile boundary inside outerClip, attenuated by outer 0.5 opacity.
    let insideRightTile = fb.pixel(x: 70, y: 34)
    #expect(insideRightTile.r > 120 && insideRightTile.r < 200)  // 0.5 linear ≈ 188 sRGB, < 255!
    // Must NEVER escape outer clip at x >= 82 or y >= 50 even in adjacent tile!
    #expect(fb.pixel(x: 84, y: 34) == .black)
    #expect(fb.pixel(x: 70, y: 52) == .black)
  }

  @Test("Stray LayerEnd and unclosed Layer execute cleanly without crashing")
  func strayAndUnclosedLayers() {
    let instances = [
      GPUInstance(rect: .zero, params: SIMD4(0, PrimitiveKind.layerEnd.shaderValue, 0, 0)),
      GPUInstance(
        rect: SIMD4(4, 4, 20, 20),
        fill: SIMD4(0, 0, 0, 0.5),
        params: SIMD4(0, PrimitiveKind.layer.shaderValue, 0, 0)
      ),
      GPUInstance.roundedRect(rect: SIMD4(4, 4, 20, 20), fill: .white),
    ]
    var backend = SerenaRefBackend(width: 32, height: 32, clearColor: Color.black.simd)
    backend.submit(globals: GlobalsUniform(viewport: SIMD2(32, 32)), instances: instances.span)
    let center = backend.framebuffer.pixel(x: 14, y: 14)
    #expect(center.r > 180 && center.r < 195)  // 0.5 linear -> 188 sRGB
  }

  // MARK: - Large PNG, RFC Checksums, & Malformed Header Rejection

  @Test("Large PNG (> 65,535 bytes), RFC CRC-32/Adler-32 vectors, and overflow IHDR rejection")
  func largePNGAndMalformedHeaders() throws {
    // Standard RFC checksum test vectors.
    #expect(PNGCodec.crc32(Array("123456789".utf8)) == 0xCBF4_3926)
    #expect(PNGCodec.adler32(Array("Wikipedia".utf8)) == 0x11E6_0398)

    // 160x120 image -> 120 * (640 + 1) = 76,920 raw scanline bytes (> 65,535 multi-block stored!).
    var fb = RGBA8Framebuffer(width: 160, height: 120)
    for y in 0..<120 {
      for x in 0..<160 {
        fb.setPixel(
          x: x, y: y,
          RGBA8Pixel(
            r: UInt8((x * 3) & 0xFF),
            g: UInt8((y * 5) & 0xFF),
            b: UInt8(((x + y) * 7) & 0xFF),
            a: 255
          )
        )
      }
    }
    let storedPNG = PNGCodec.encode(fb, compression: .stored)
    let huffmanPNG = PNGCodec.encode(fb, compression: .fixedHuffman)
    #expect(try PNGCodec.decode(storedPNG) == fb)
    #expect(try PNGCodec.decode(huffmanPNG) == fb)

    // Helper to build a valid CRC chunk for negative parser tests.
    func makeChunk(_ type: [UInt8], _ data: [UInt8]) -> [UInt8] {
      var out: [UInt8] = []
      let len = UInt32(data.count)
      out.append(contentsOf: [
        UInt8((len >> 24) & 0xFF), UInt8((len >> 16) & 0xFF),
        UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF),
      ])
      out.append(contentsOf: type)
      out.append(contentsOf: data)
      let crc = PNGCodec.crc32(type + data)
      out.append(contentsOf: [
        UInt8((crc >> 24) & 0xFF), UInt8((crc >> 16) & 0xFF),
        UInt8((crc >> 8) & 0xFF), UInt8(crc & 0xFF),
      ])
      return out
    }

    // 1) IHDR width > 0x7FFF_FFFF rejected.
    var badDimPNG = PNGCodec.signature
    badDimPNG.append(
      contentsOf: makeChunk(
        Array("IHDR".utf8),
        [0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 8, 6, 0, 0, 0]
      )
    )
    badDimPNG.append(
      contentsOf: makeChunk(Array("IDAT".utf8), [0x78, 0x01, 0x01, 0, 0, 0xFF, 0xFF, 0, 0, 0, 1]))
    badDimPNG.append(contentsOf: makeChunk(Array("IEND".utf8), []))
    #expect(throws: PNGError.invalidIHDR) { _ = try PNGCodec.validate(badDimPNG) }

    // 2) IHDR dimension overflow (0x7FFF_FFFF x 0x7FFF_FFFF) rejected cleanly without trapping.
    var overflowPNG = PNGCodec.signature
    overflowPNG.append(
      contentsOf: makeChunk(
        Array("IHDR".utf8),
        [0x7F, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF, 0xFF, 0xFF, 8, 6, 0, 0, 0]
      )
    )
    overflowPNG.append(
      contentsOf: makeChunk(Array("IDAT".utf8), [0x78, 0x01, 0x01, 0, 0, 0xFF, 0xFF, 0, 0, 0, 1]))
    overflowPNG.append(contentsOf: makeChunk(Array("IEND".utf8), []))
    #expect(throws: PNGError.invalidIHDR) { _ = try PNGCodec.validate(overflowPNG) }

    // 3) IHDR not first chunk rejected.
    var wrongOrderPNG = PNGCodec.signature
    wrongOrderPNG.append(contentsOf: makeChunk(Array("tEXt".utf8), Array("k\0v".utf8)))
    wrongOrderPNG.append(
      contentsOf: makeChunk(Array("IHDR".utf8), [0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0])
    )
    wrongOrderPNG.append(contentsOf: makeChunk(Array("IEND".utf8), []))
    #expect(throws: PNGError.invalidIHDR) { _ = try PNGCodec.validate(wrongOrderPNG) }

    // 4) Non-zero length IEND rejected.
    var badIEND = PNGCodec.signature
    badIEND.append(
      contentsOf: makeChunk(Array("IHDR".utf8), [0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0])
    )
    badIEND.append(
      contentsOf: makeChunk(Array("IDAT".utf8), [0x78, 0x01, 0x01, 0, 0, 0xFF, 0xFF, 0, 0, 0, 1]))
    badIEND.append(contentsOf: makeChunk(Array("IEND".utf8), [0x00]))
    #expect(throws: PNGError.invalidIEND) { _ = try PNGCodec.validate(badIEND) }
  }
}
