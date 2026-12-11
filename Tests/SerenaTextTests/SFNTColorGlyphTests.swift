import SerenaCore
import SerenaRender
import SerenaText
import Testing

@Suite("Phase 27 Color Emoji & Layered Color Glyphs: sbix, CBLC/CBDT, COLR v0/v1 + CPAL")
struct SFNTColorGlyphTests {
  // MARK: - sbix

  @Test("sbix selects best strike, decodes PNG, follows dupe indirection, and guards dupe cycles")
  func sbixStrikeSelectionDupeAndCycleGuard() throws {
    let fontBytes = buildSbixTestFont()
    let meta = try SFNTParser.inspectMetadata(fontBytes)
    #expect(meta.hasColorTables == true && meta.hasOutlines == false)

    let face = try SFNTParser.parse(fontBytes)
    #expect(face.hasColorGlyphs == true)

    let bmSmall = try #require(face.colorGlyph(for: 1, pixelSize: 24, foregroundColor: .white))
    #expect(bmSmall.framebuffer.width == 16 && bmSmall.framebuffer.height == 16)
    #expect(bmSmall.framebuffer.pixel(x: 8, y: 8) == RGBA8Pixel(r: 255, g: 180, b: 0, a: 255))

    let bmLarge = try #require(face.colorGlyph(for: 1, pixelSize: 64, foregroundColor: .white))
    #expect(bmLarge.framebuffer.width == 32 && bmLarge.framebuffer.height == 32)
    #expect(bmLarge.framebuffer.pixel(x: 8, y: 8) == RGBA8Pixel(r: 0, g: 200, b: 255, a: 255))
    #expect(bmSmall.cacheKey != bmLarge.cacheKey)

    let bmDupe = try #require(face.colorGlyph(for: 2, pixelSize: 24, foregroundColor: .white))
    #expect(bmDupe.framebuffer == bmSmall.framebuffer)
    #expect(face.colorGlyph(for: 3, pixelSize: 24, foregroundColor: .white) == nil)
  }

  private func buildSbixTestFont() -> [UInt8] {
    let png32 = SFNTFormatTestFixtures.solidPNG(
      width: 16, height: 16, pixel: RGBA8Pixel(r: 255, g: 180, b: 0, a: 255)
    )
    let png128 = SFNTFormatTestFixtures.solidPNG(
      width: 32, height: 32, pixel: RGBA8Pixel(r: 0, g: 200, b: 255, a: 255)
    )
    let strike32 = buildSbixStrike(ppem: 32, png: png32)
    let strike128 = buildSbixStrike(ppem: 128, png: png128)
    var sbix: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &sbix)
    SFNTFormatTestFixtures.appendU16(1, to: &sbix)
    SFNTFormatTestFixtures.appendU32(2, to: &sbix)
    SFNTFormatTestFixtures.appendU32(16, to: &sbix)
    SFNTFormatTestFixtures.appendU32(UInt32(16 + strike32.count), to: &sbix)
    sbix.append(contentsOf: strike32 + strike128)

    return SFNTFormatTestFixtures.buildSFNT(
      tables: [
        (
          "cmap",
          SFNTFormatTestFixtures.buildCmapFormat12(mappings: [
            (0x1F600, 1), (0x1F601, 2), (0x1F602, 3),
          ])
        ),
        ("head", SFNTFormatTestFixtures.buildHeadTable(indexToLocFormat: 7)),
        ("hhea", SFNTFormatTestFixtures.buildHheaTable(numGlyphs: 5)),
        ("hmtx", SFNTFormatTestFixtures.buildHmtxTable(advances: [1000, 1000, 1000, 1000, 1000])),
        ("maxp", SFNTFormatTestFixtures.buildMaxpTable(numGlyphs: 5)),
        (
          "name", SFNTFormatTestFixtures.buildNameTable(records: [(1, "TestSbix"), (2, "Regular")])
        ),
        ("sbix", sbix),
      ]
    )
  }

  private func buildSbixStrike(ppem: UInt16, png: [UInt8]) -> [UInt8] {
    var rec1: [UInt8] = []
    SFNTFormatTestFixtures.appendI16(2, to: &rec1)
    SFNTFormatTestFixtures.appendI16(-4, to: &rec1)
    SFNTFormatTestFixtures.appendTag("png ", to: &rec1)
    rec1.append(contentsOf: png)

    func dupeRec(_ target: UInt16) -> [UInt8] {
      var r: [UInt8] = [0, 0, 0, 0]
      SFNTFormatTestFixtures.appendTag("dupe", to: &r)
      SFNTFormatTestFixtures.appendU16(target, to: &r)
      return r
    }
    let rec2 = dupeRec(1)
    let rec3 = dupeRec(4)
    let rec4 = dupeRec(3)
    let base = 4 + 6 * 4
    var s: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(ppem, to: &s)
    SFNTFormatTestFixtures.appendU16(72, to: &s)
    let offs = [
      base, base, base + rec1.count, base + rec1.count + rec2.count,
      base + rec1.count + rec2.count + rec3.count,
      base + rec1.count + rec2.count + rec3.count + rec4.count,
    ]
    for o in offs { SFNTFormatTestFixtures.appendU32(UInt32(o), to: &s) }
    s.append(contentsOf: rec1 + rec2 + rec3 + rec4)
    return s
  }

  // MARK: - CBLC / CBDT

  @Test("CBLC/CBDT decodes format-17, format-18, and format-19 PNG color emoji across subtables")
  func cblcCbdtFormats17_18_19() throws {
    let fontBytes = SFNTColorTestHelper.buildCBDTMultiFormatFont()
    let face = try SFNTParser.parse(fontBytes)
    let bm1 = try #require(face.colorGlyph(for: 1, pixelSize: 16, foregroundColor: .white))
    let bm2 = try #require(face.colorGlyph(for: 2, pixelSize: 16, foregroundColor: .white))
    let bm3 = try #require(face.colorGlyph(for: 3, pixelSize: 16, foregroundColor: .white))
    #expect(bm1.framebuffer.pixel(x: 6, y: 6) == RGBA8Pixel(r: 230, g: 40, b: 50, a: 255))
    #expect(bm2.framebuffer.pixel(x: 6, y: 6) == RGBA8Pixel(r: 40, g: 210, b: 70, a: 255))
    #expect(bm3.framebuffer.pixel(x: 6, y: 6) == RGBA8Pixel(r: 30, g: 90, b: 240, a: 255))
  }

  // MARK: - COLR v0 & v1 + CPAL

  @Test("COLR v0 + CPAL composites layers and respects 0xFFFF foreground sentinel")
  func colrV0AndForegroundSentinel() throws {
    let face = try SFNTColorTestHelper.buildCOLRV0Font()
    #expect(face.hasColorGlyphs == true)

    let bmCyanFG = try #require(
      face.colorGlyph(for: 1, pixelSize: 32, foregroundColor: Color.srgb(red: 0, green: 1, blue: 1))
    )
    let bmMagentaFG = try #require(
      face.colorGlyph(for: 1, pixelSize: 32, foregroundColor: Color.srgb(red: 1, green: 0, blue: 1))
    )
    #expect(bmCyanFG.cacheKey != bmMagentaFG.cacheKey)
    let cx = bmCyanFG.framebuffer.width / 2
    let cy = bmCyanFG.framebuffer.height / 2
    let edgePx = bmCyanFG.framebuffer.pixel(x: 3, y: 3)
    #expect(edgePx.r > 200 && edgePx.g < 40 && edgePx.b < 40 && edgePx.a > 200)
    let centerCyan = bmCyanFG.framebuffer.pixel(x: cx, y: cy)
    let centerMag = bmMagentaFG.framebuffer.pixel(x: cx, y: cy)
    #expect(centerCyan.r < 40 && centerCyan.g > 200 && centerCyan.b > 200)
    #expect(centerMag.r > 200 && centerMag.g < 40 && centerMag.b > 200)
  }

  @Test("COLR v1 evaluates linear/radial gradients, transforms, composite, and guards cycles")
  func colrV1GradientsTransformsCompositeAndCycleGuard() throws {
    let face = try SFNTColorTestHelper.buildCOLRV1Font()
    #expect(face.hasColorGlyphs == true)

    let bmLin = try #require(face.colorGlyph(for: 1, pixelSize: 32, foregroundColor: .white))
    let midY = bmLin.framebuffer.height / 2
    let leftPx = bmLin.framebuffer.pixel(x: 2, y: midY)
    let midPx = bmLin.framebuffer.pixel(x: bmLin.framebuffer.width / 2, y: midY)
    let rightPx = bmLin.framebuffer.pixel(x: bmLin.framebuffer.width - 3, y: midY)
    #expect(leftPx.r > 220 && leftPx.b < 90 && leftPx.r > leftPx.b * 2)
    #expect(rightPx.b > 220 && rightPx.r < 90 && rightPx.b > rightPx.r * 2)
    #expect(abs(Int(midPx.r) - Int(midPx.b)) <= 20 && midPx.r > 150)

    let bmRad = try #require(face.colorGlyph(for: 2, pixelSize: 32, foregroundColor: .white))
    let rcx = bmRad.framebuffer.width / 2
    let rcy = bmRad.framebuffer.height / 2
    let centerPx = bmRad.framebuffer.pixel(x: rcx, y: rcy)
    let outerPx = bmRad.framebuffer.pixel(x: 3, y: 3)
    #expect(centerPx.r > 180 && centerPx.g > 180 && centerPx.b < 60)
    #expect(outerPx.g > 160 && outerPx.r < 80)

    let bmCycle = face.colorGlyph(for: 3, pixelSize: 32, foregroundColor: .white)
    #expect(bmCycle == nil)

    var system = TextSystem(useBundledFonts: false)
    system.registerFont(face)
    let style = TextStyle(fontFamily: "TestCOLRv1", fontSize: 24, color: .white)
    let res = system.emitInstancesWithColorGlyphs(text: "AB", style: style)
    #expect(res.colorGlyphs.count == 2)
    #expect(res.instances.isEmpty)
  }

  @Test(
    "COLR v1 PaintColrLayers, PaintScale, PaintRotate, PaintSkew, PaintTransform, PaintComposite"
  )
  func colrV1LayersTransformsAndComposite() throws {
    let face = try SFNTColorTestHelper.buildCOLRV1CompositeFont()
    let bm = try #require(face.colorGlyph(for: 1, pixelSize: 32, foregroundColor: .white))
    #expect(bm.framebuffer.width > 16 && bm.framebuffer.height > 16)
    var redCount = 0
    var blueCount = 0
    for y in 0..<bm.framebuffer.height {
      for x in 0..<bm.framebuffer.width {
        let px = bm.framebuffer.pixel(x: x, y: y)
        if px.a > 128 && px.r > 180 && px.b < 60 { redCount += 1 }
        if px.a > 128 && px.b > 180 && px.r < 60 { blueCount += 1 }
      }
    }
    #expect(redCount > 20 && blueCount > 20)
  }
}
