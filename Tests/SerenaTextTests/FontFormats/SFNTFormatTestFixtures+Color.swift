import SerenaCore
import SerenaRender
import SerenaText

/// Shared COLR v0/v1 and CBLC/CBDT binary fixture builders for `SFNTColorGlyphTests`.
enum SFNTColorTestHelper {
  static func rectPts(_ x0: Int16, _ y0: Int16, _ x1: Int16, _ y1: Int16)
    -> [[SFNTTestBuilder.ContourPoint]]
  {
    [
      [
        .init(x: x0, y: y0, onCurve: true), .init(x: x1, y: y0, onCurve: true),
        .init(x: x1, y: y1, onCurve: true), .init(x: x0, y: y1, onCurve: true),
      ]
    ]
  }

  static func buildCPAL(colorsBGRA: [(b: UInt8, g: UInt8, r: UInt8, a: UInt8)]) -> [UInt8] {
    var d: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(0, to: &d)
    SFNTFormatTestFixtures.appendU16(UInt16(colorsBGRA.count), to: &d)
    SFNTFormatTestFixtures.appendU16(1, to: &d)
    SFNTFormatTestFixtures.appendU16(UInt16(colorsBGRA.count), to: &d)
    SFNTFormatTestFixtures.appendU32(14, to: &d)
    SFNTFormatTestFixtures.appendU16(0, to: &d)
    for c in colorsBGRA { d.append(contentsOf: [c.b, c.g, c.r, c.a]) }
    return d
  }

  static func buildCBDTMultiFormatFont() -> [UInt8] {
    let pngRed = SFNTFormatTestFixtures.solidPNG(
      width: 12, height: 12, pixel: RGBA8Pixel(r: 230, g: 40, b: 50, a: 255)
    )
    let pngGreen = SFNTFormatTestFixtures.solidPNG(
      width: 12, height: 12, pixel: RGBA8Pixel(r: 40, g: 210, b: 70, a: 255)
    )
    let pngBlue = SFNTFormatTestFixtures.solidPNG(
      width: 12, height: 12, pixel: RGBA8Pixel(r: 30, g: 90, b: 240, a: 255)
    )
    var cbdt: [UInt8] = [0, 3, 0, 0]
    let off17 = cbdt.count
    cbdt.append(contentsOf: [12, 12, 1, 10, 14])
    SFNTFormatTestFixtures.appendU32(UInt32(pngRed.count), to: &cbdt)
    cbdt.append(contentsOf: pngRed)
    let end17 = cbdt.count

    let off18 = cbdt.count
    cbdt.append(contentsOf: [12, 12, 0, 11, 14, 0, 0, 0])
    SFNTFormatTestFixtures.appendU32(UInt32(pngGreen.count), to: &cbdt)
    cbdt.append(contentsOf: pngGreen)
    let end18 = cbdt.count

    let off19 = cbdt.count
    SFNTFormatTestFixtures.appendU32(UInt32(pngBlue.count), to: &cbdt)
    cbdt.append(contentsOf: pngBlue)
    let len19 = cbdt.count - off19

    let cblc = buildCBLCTable(
      off17: off17, len17: end17 - off17,
      off18: off18, len18: end18 - off18,
      off19: off19, len19: len19
    )
    return SFNTFormatTestFixtures.buildSFNT(
      tables: [
        ("CBDT", cbdt),
        ("CBLC", cblc),
        (
          "cmap",
          SFNTFormatTestFixtures.buildCmapFormat12(mappings: [
            (0x1F525, 1), (0x1F340, 2), (0x1F4A7, 3),
          ])
        ),
        ("head", SFNTFormatTestFixtures.buildHeadTable()),
        ("hhea", SFNTFormatTestFixtures.buildHheaTable(numGlyphs: 4)),
        ("hmtx", SFNTFormatTestFixtures.buildHmtxTable(advances: [1000, 1000, 1000, 1000])),
        ("maxp", SFNTFormatTestFixtures.buildMaxpTable(numGlyphs: 4)),
        (
          "name", SFNTFormatTestFixtures.buildNameTable(records: [(1, "TestCBDT"), (2, "Regular")])
        ),
      ]
    )
  }

  private static func buildCBLCTable(
    off17: Int, len17: Int, off18: Int, len18: Int, off19: Int, len19: Int
  ) -> [UInt8] {
    var sub0: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &sub0)
    SFNTFormatTestFixtures.appendU16(17, to: &sub0)
    SFNTFormatTestFixtures.appendU32(UInt32(off17), to: &sub0)
    SFNTFormatTestFixtures.appendU32(0, to: &sub0)
    SFNTFormatTestFixtures.appendU32(UInt32(len17), to: &sub0)

    var sub1: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(3, to: &sub1)
    SFNTFormatTestFixtures.appendU16(18, to: &sub1)
    SFNTFormatTestFixtures.appendU32(UInt32(off18), to: &sub1)
    SFNTFormatTestFixtures.appendU16(0, to: &sub1)
    SFNTFormatTestFixtures.appendU16(UInt16(len18), to: &sub1)

    var sub2: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(5, to: &sub2)
    SFNTFormatTestFixtures.appendU16(19, to: &sub2)
    SFNTFormatTestFixtures.appendU32(UInt32(off19), to: &sub2)
    SFNTFormatTestFixtures.appendU32(UInt32(len19), to: &sub2)
    sub2.append(contentsOf: [12, 12, 0, 12, 14, 0, 0, 0])
    SFNTFormatTestFixtures.appendU32(1, to: &sub2)
    SFNTFormatTestFixtures.appendU16(3, to: &sub2)

    let sub0Add = 3 * 8
    let sub1Add = sub0Add + sub0.count
    let sub2Add = sub1Add + sub1.count
    var cblc: [UInt8] = [0, 3, 0, 0, 0, 0, 0, 1]
    var bsize = [UInt8](repeating: 0, count: 48)
    bsize[3] = 56
    bsize[11] = 3
    bsize[44] = 16
    bsize[45] = 16
    bsize[46] = 32
    cblc.append(contentsOf: bsize)
    for (g, add) in [(UInt16(1), sub0Add), (UInt16(2), sub1Add), (UInt16(3), sub2Add)] {
      SFNTFormatTestFixtures.appendU16(g, to: &cblc)
      SFNTFormatTestFixtures.appendU16(g, to: &cblc)
      SFNTFormatTestFixtures.appendU32(UInt32(add), to: &cblc)
    }
    cblc.append(contentsOf: sub0 + sub1 + sub2)
    return cblc
  }

  static func buildCOLRV0Font() throws -> SFNTFontFace {
    var b = SFNTTestBuilder()
    b.familyName = "TestCOLRv0"
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 800, lsb: 0, spec: .empty),
      .init(
        scalar: 0x1F3A8, advanceWidth: 800, lsb: 0, spec: .simple(contours: rectPts(0, 0, 800, 800))
      ),
      .init(
        scalar: nil, advanceWidth: 800, lsb: 0, spec: .simple(contours: rectPts(200, 200, 600, 600))
      ),
    ]
    let cpal = buildCPAL(colorsBGRA: [(0, 0, 255, 255)])
    var colr: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(0, to: &colr)
    SFNTFormatTestFixtures.appendU16(1, to: &colr)
    SFNTFormatTestFixtures.appendU32(14, to: &colr)
    SFNTFormatTestFixtures.appendU32(20, to: &colr)
    SFNTFormatTestFixtures.appendU16(2, to: &colr)
    SFNTFormatTestFixtures.appendU16(1, to: &colr)
    SFNTFormatTestFixtures.appendU16(0, to: &colr)
    SFNTFormatTestFixtures.appendU16(2, to: &colr)
    SFNTFormatTestFixtures.appendU16(1, to: &colr)
    SFNTFormatTestFixtures.appendU16(0, to: &colr)
    SFNTFormatTestFixtures.appendU16(2, to: &colr)
    SFNTFormatTestFixtures.appendU16(0xFFFF, to: &colr)
    b.useCmapFormat12 = true
    b.extraTables = [("COLR", colr), ("CPAL", cpal)]
    return try SFNTParser.parse(b.build())
  }
}

extension SFNTColorTestHelper {
  static func buildCOLRV1Font() throws -> SFNTFontFace {
    var b = SFNTTestBuilder()
    b.familyName = "TestCOLRv1"
    let box = rectPts(0, 0, 800, 800)
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 800, lsb: 0, spec: .empty),
      .init(scalar: 0x41, advanceWidth: 800, lsb: 0, spec: .simple(contours: box)),
      .init(scalar: 0x42, advanceWidth: 800, lsb: 0, spec: .simple(contours: box)),
      .init(scalar: 0x43, advanceWidth: 800, lsb: 0, spec: .simple(contours: box)),
    ]
    let cpal = buildCPAL(colorsBGRA: [
      (0, 0, 255, 255), (255, 0, 0, 255), (0, 255, 255, 255), (0, 220, 0, 255),
    ])
    let p1 = buildLinearGradientPaint(gid: 1)
    let p2 = buildRadialGradientPaint(gid: 2)
    let p3: [UInt8] = [11, 0, 3]  // PaintColrGlyph self-cycle

    let baseListHeader = 4 + 3 * 6
    let p1Rel = baseListHeader
    let p2Rel = p1Rel + p1.count
    let p3Rel = p2Rel + p2.count
    var colr: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &colr)
    SFNTFormatTestFixtures.appendU16(0, to: &colr)
    SFNTFormatTestFixtures.appendU32(0, to: &colr)
    SFNTFormatTestFixtures.appendU32(0, to: &colr)
    SFNTFormatTestFixtures.appendU16(0, to: &colr)
    SFNTFormatTestFixtures.appendU32(34, to: &colr)
    for _ in 0..<4 { SFNTFormatTestFixtures.appendU32(0, to: &colr) }
    SFNTFormatTestFixtures.appendU32(3, to: &colr)
    for (g, rel) in [(UInt16(1), p1Rel), (UInt16(2), p2Rel), (UInt16(3), p3Rel)] {
      SFNTFormatTestFixtures.appendU16(g, to: &colr)
      SFNTFormatTestFixtures.appendU32(UInt32(rel), to: &colr)
    }
    colr.append(contentsOf: p1 + p2 + p3)
    b.extraTables = [("COLR", colr), ("CPAL", cpal)]
    return try SFNTParser.parse(b.build())
  }

  private static func buildLinearGradientPaint(gid: UInt16) -> [UInt8] {
    var p: [UInt8] = [10]
    SFNTFormatTestFixtures.appendU24(6, to: &p)
    SFNTFormatTestFixtures.appendU16(gid, to: &p)
    p.append(4)
    SFNTFormatTestFixtures.appendU24(16, to: &p)
    for v: Int16 in [0, 0, 800, 0, 0, 800] { SFNTFormatTestFixtures.appendI16(v, to: &p) }
    p.append(0)
    SFNTFormatTestFixtures.appendU16(2, to: &p)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &p)
    SFNTFormatTestFixtures.appendU16(0, to: &p)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &p)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &p)
    SFNTFormatTestFixtures.appendU16(1, to: &p)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &p)
    return p
  }

  private static func buildRadialGradientPaint(gid: UInt16) -> [UInt8] {
    var p: [UInt8] = [14]
    SFNTFormatTestFixtures.appendU24(8, to: &p)
    SFNTFormatTestFixtures.appendI16(0, to: &p)
    SFNTFormatTestFixtures.appendI16(0, to: &p)
    p.append(10)
    SFNTFormatTestFixtures.appendU24(6, to: &p)
    SFNTFormatTestFixtures.appendU16(gid, to: &p)
    p.append(6)
    SFNTFormatTestFixtures.appendU24(16, to: &p)
    SFNTFormatTestFixtures.appendI16(400, to: &p)
    SFNTFormatTestFixtures.appendI16(400, to: &p)
    SFNTFormatTestFixtures.appendU16(0, to: &p)
    SFNTFormatTestFixtures.appendI16(400, to: &p)
    SFNTFormatTestFixtures.appendI16(400, to: &p)
    SFNTFormatTestFixtures.appendU16(450, to: &p)
    p.append(0)
    SFNTFormatTestFixtures.appendU16(2, to: &p)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &p)
    SFNTFormatTestFixtures.appendU16(2, to: &p)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &p)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &p)
    SFNTFormatTestFixtures.appendU16(3, to: &p)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &p)
    return p
  }

  static func buildCOLRV1CompositeFont() throws -> SFNTFontFace {
    var b = SFNTTestBuilder()
    b.familyName = "TestCOLRv1Comp"
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 800, lsb: 0, spec: .empty),
      .init(
        scalar: 0x41, advanceWidth: 800, lsb: 0, spec: .simple(contours: rectPts(0, 0, 800, 800))
      ),
    ]
    let cpal = buildCPAL(colorsBGRA: [(0, 0, 255, 255), (255, 0, 0, 255)])
    let layer0 = buildScaledSolidLayer(sx: 0.5, sy: 1.0, palIdx: 0)
    let layer1 = buildTransformedSolidLayer(palIdx: 1)
    let root = buildCompositeRootPaint()

    let baseListOff = 34
    let baseListBytes = 10
    let layerListOff = baseListOff + baseListBytes + root.count
    let l0Rel = 12
    let l1Rel = l0Rel + layer0.count
    var colr: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &colr)
    SFNTFormatTestFixtures.appendU16(0, to: &colr)
    SFNTFormatTestFixtures.appendU32(0, to: &colr)
    SFNTFormatTestFixtures.appendU32(0, to: &colr)
    SFNTFormatTestFixtures.appendU16(0, to: &colr)
    SFNTFormatTestFixtures.appendU32(UInt32(baseListOff), to: &colr)
    SFNTFormatTestFixtures.appendU32(UInt32(layerListOff), to: &colr)
    for _ in 0..<3 { SFNTFormatTestFixtures.appendU32(0, to: &colr) }
    SFNTFormatTestFixtures.appendU32(1, to: &colr)
    SFNTFormatTestFixtures.appendU16(1, to: &colr)
    SFNTFormatTestFixtures.appendU32(UInt32(baseListBytes), to: &colr)
    colr.append(contentsOf: root)
    SFNTFormatTestFixtures.appendU32(2, to: &colr)
    SFNTFormatTestFixtures.appendU32(UInt32(l0Rel), to: &colr)
    SFNTFormatTestFixtures.appendU32(UInt32(l1Rel), to: &colr)
    colr.append(contentsOf: layer0 + layer1)

    b.extraTables = [("COLR", colr), ("CPAL", cpal)]
    return try SFNTParser.parse(b.build())
  }

  private static func buildScaledSolidLayer(sx: Float, sy: Float, palIdx: UInt16) -> [UInt8] {
    var d: [UInt8] = [16]
    SFNTFormatTestFixtures.appendU24(8, to: &d)
    SFNTFormatTestFixtures.appendF2Dot14(sx, to: &d)
    SFNTFormatTestFixtures.appendF2Dot14(sy, to: &d)
    d.append(10)
    SFNTFormatTestFixtures.appendU24(6, to: &d)
    SFNTFormatTestFixtures.appendU16(1, to: &d)
    d.append(2)
    SFNTFormatTestFixtures.appendU16(palIdx, to: &d)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &d)
    return d
  }

  private static func buildTransformedSolidLayer(palIdx: UInt16) -> [UInt8] {
    var d: [UInt8] = [14]
    SFNTFormatTestFixtures.appendU24(8, to: &d)
    SFNTFormatTestFixtures.appendI16(400, to: &d)
    SFNTFormatTestFixtures.appendI16(0, to: &d)
    d.append(20)
    SFNTFormatTestFixtures.appendU24(6, to: &d)
    SFNTFormatTestFixtures.appendF2Dot14(0.5, to: &d)
    d.append(24)
    SFNTFormatTestFixtures.appendU24(6, to: &d)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &d)
    d.append(28)
    SFNTFormatTestFixtures.appendU24(8, to: &d)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &d)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &d)
    d.append(10)
    SFNTFormatTestFixtures.appendU24(6, to: &d)
    SFNTFormatTestFixtures.appendU16(1, to: &d)
    d.append(2)
    SFNTFormatTestFixtures.appendU16(palIdx, to: &d)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &d)
    return d
  }

  private static func buildCompositeRootPaint() -> [UInt8] {
    var root: [UInt8] = [32]
    SFNTFormatTestFixtures.appendU24(8, to: &root)
    root.append(3)
    SFNTFormatTestFixtures.appendU24(14, to: &root)
    root.append(1)
    root.append(1)
    SFNTFormatTestFixtures.appendU32(1, to: &root)
    root.append(1)
    root.append(1)
    SFNTFormatTestFixtures.appendU32(0, to: &root)
    return root
  }
}
