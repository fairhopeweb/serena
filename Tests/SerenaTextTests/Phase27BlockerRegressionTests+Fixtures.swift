import SerenaCore
import SerenaRender
import SerenaText

/// Binary SFNT fixture builders for `Phase27BlockerRegressionTests`.
enum BlockerFixtures {
  private static func u16(_ v: UInt16, _ o: inout [UInt8]) {
    SFNTFormatTestFixtures.appendU16(v, to: &o)
  }
  private static func i16(_ v: Int16, _ o: inout [UInt8]) {
    SFNTFormatTestFixtures.appendI16(v, to: &o)
  }
  private static func u24(_ v: UInt32, _ o: inout [UInt8]) {
    SFNTFormatTestFixtures.appendU24(v, to: &o)
  }
  private static func u32(_ v: UInt32, _ o: inout [UInt8]) {
    SFNTFormatTestFixtures.appendU32(v, to: &o)
  }
  private static func fixed(_ v: Float, _ o: inout [UInt8]) {
    SFNTFormatTestFixtures.appendFixed(v, to: &o)
  }
  private static func f214(_ v: Float, _ o: inout [UInt8]) {
    SFNTFormatTestFixtures.appendF2Dot14(v, to: &o)
  }

  static func buildRawTopDictCFF(topDict: [UInt8]) -> [UInt8] {
    let cff =
      [UInt8]([1, 0, 4, 2])
      + SFNTFormatTestFixtures.cffIndex([Array("BadCFF".utf8)])
      + SFNTFormatTestFixtures.cffIndex([topDict])
      + SFNTFormatTestFixtures.cffIndex([])
      + SFNTFormatTestFixtures.cffIndex([])
    return wrapCFF(cff)
  }

  static func buildCFFWithRawPrivateDict(privDict: [UInt8]) -> [UInt8] {
    func i32(_ v: Int) -> [UInt8] {
      let b = UInt32(bitPattern: Int32(v))
      return [29, UInt8(b >> 24), UInt8((b >> 16) & 0xFF), UInt8((b >> 8) & 0xFF), UInt8(b & 0xFF)]
    }
    let hdr: [UInt8] = [1, 0, 4, 2]
    let nm = SFNTFormatTestFixtures.cffIndex([Array("BadPriv".utf8)])
    let st = SFNTFormatTestFixtures.cffIndex([])
    let gs = SFNTFormatTestFixtures.cffIndex([])
    let cs = SFNTFormatTestFixtures.cffIndex([[14], [14]])
    let ph = i32(0) + [17] + i32(privDict.count) + i32(0) + [18]
    let base =
      hdr.count + nm.count + SFNTFormatTestFixtures.cffIndex([ph]).count + st.count + gs.count
    let top = i32(base) + [17] + i32(privDict.count) + i32(base + cs.count) + [18]
    return wrapCFF(hdr + nm + SFNTFormatTestFixtures.cffIndex([top]) + st + gs + cs + privDict)
  }

  private static func wrapCFF(_ cff: [UInt8]) -> [UInt8] {
    SFNTFormatTestFixtures.buildSFNT(
      signature: 0x4F54_544F,
      tables: [
        ("CFF ", cff),
        ("cmap", SFNTFormatTestFixtures.buildCmapFormat12(mappings: [(0x41, 1)])),
        ("head", SFNTFormatTestFixtures.buildHeadTable()),
        ("hhea", SFNTFormatTestFixtures.buildHheaTable(numGlyphs: 2)),
        ("hmtx", SFNTFormatTestFixtures.buildHmtxTable(advances: [600, 600])),
        ("maxp", SFNTFormatTestFixtures.buildMaxpTable(numGlyphs: 2, cffVersion: true)),
      ]
    )
  }

  static func buildWideInt16LinearGradientFont() throws -> SFNTFontFace {
    var b = SFNTTestBuilder()
    b.familyName = "WideGrad"
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 800, lsb: 0, spec: .empty),
      .init(
        scalar: 0x41, advanceWidth: 800, lsb: 0,
        spec: .simple(contours: SFNTColorTestHelper.rectPts(0, 0, 800, 800))
      ),
    ]
    let cpal = SFNTColorTestHelper.buildCPAL(colorsBGRA: [(0, 0, 255, 255), (255, 0, 0, 255)])
    var p: [UInt8] = [10]
    u24(6, &p)
    u16(1, &p)
    p.append(4)  // PaintLinearGradient with x0=-20_000, x1=+20_000 (diff = 40_000 > Int16.max!)
    u24(16, &p)
    for v: Int16 in [-20_000, -20_000, 20_000, 20_000, -20_000, 20_000] { i16(v, &p) }
    p.append(0)
    u16(2, &p)
    f214(0.0, &p)
    u16(0, &p)
    f214(1.0, &p)
    f214(1.0, &p)
    u16(1, &p)
    f214(1.0, &p)

    let colr = assembleCOLRv1(basePaints: [(1, p)], layerPaints: [])
    b.extraTables = [("COLR", colr), ("CPAL", cpal)]
    return try SFNTParser.parse(b.build())
  }

  static func buildExtremeSkewTransformFont() throws -> SFNTFontFace {
    var b = SFNTTestBuilder()
    b.familyName = "SkewExtreme"
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 800, lsb: 0, spec: .empty),
      .init(
        scalar: 0x41, advanceWidth: 800, lsb: 0,
        spec: .simple(contours: SFNTColorTestHelper.rectPts(0, 0, 800, 800))
      ),
    ]
    let cpal = SFNTColorTestHelper.buildCPAL(colorsBGRA: [(0, 0, 255, 255)])
    // PaintSkew(ax = 0.5, ay = 0.5) -> PaintGlyph(1) -> PaintSolid(0)
    var p: [UInt8] = [28]
    u24(8, &p)
    f214(0.5, &p)
    f214(0.5, &p)
    p.append(10)
    u24(6, &p)
    u16(1, &p)
    p.append(2)
    u16(0, &p)
    f214(1.0, &p)
    b.extraTables = [
      ("COLR", assembleCOLRv1(basePaints: [(1, p)], layerPaints: [])), ("CPAL", cpal),
    ]
    return try SFNTParser.parse(b.build())
  }

  static func buildCyclicAndDiamondCOLRV1Font() throws -> SFNTFontFace {
    var b = SFNTTestBuilder()
    b.familyName = "CyclicDiamond"
    let box = SFNTColorTestHelper.rectPts(0, 0, 400, 400)
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 600, lsb: 0, spec: .empty),
      .init(scalar: 0x41, advanceWidth: 600, lsb: 0, spec: .simple(contours: box)),
      .init(scalar: 0x42, advanceWidth: 600, lsb: 0, spec: .simple(contours: box)),
      .init(scalar: 0x43, advanceWidth: 600, lsb: 0, spec: .simple(contours: box)),
    ]
    let cpal = SFNTColorTestHelper.buildCPAL(colorsBGRA: [(0, 200, 0, 255)])

    // Paint 1: self-referential PaintComposite (srcRel=0, dstRel=0)
    var p1: [UInt8] = [32]
    u24(0, &p1)
    p1.append(3)
    u24(0, &p1)

    // Paint 2: PaintColrLayers(1, first=0) where layer 0 is a PaintColrGlyph(2) cycle!
    var p2: [UInt8] = [1, 1]
    u32(0, &p2)
    var layerCycle: [UInt8] = [11]
    u16(2, &layerCycle)

    // Paint 3: 32-level diamond DAG of PaintComposite(srcRel=8, dstRel=8) -> leaf PaintGlyph(3)
    var p3: [UInt8] = []
    for _ in 0..<30 {
      p3.append(32)
      u24(8, &p3)
      p3.append(3)
      u24(8, &p3)
    }
    p3.append(10)
    u24(6, &p3)
    u16(3, &p3)
    p3.append(2)
    u16(0, &p3)
    f214(1.0, &p3)

    let colr = assembleCOLRv1(basePaints: [(1, p1), (2, p2), (3, p3)], layerPaints: [layerCycle])
    b.extraTables = [("COLR", colr), ("CPAL", cpal)]
    return try SFNTParser.parse(b.build())
  }
}

extension BlockerFixtures {
  static func buildBlocker4COLRV1Font() throws -> SFNTFontFace {
    var b = SFNTTestBuilder()
    b.familyName = "Blocker4COLR"
    let box = SFNTColorTestHelper.rectPts(0, 0, 800, 800)
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 800, lsb: 0, spec: .empty),
      .init(scalar: 0x41, advanceWidth: 800, lsb: 0, spec: .simple(contours: box)),
      .init(scalar: 0x42, advanceWidth: 800, lsb: 0, spec: .simple(contours: box)),
      .init(scalar: 0x43, advanceWidth: 800, lsb: 0, spec: .simple(contours: box)),
      .init(scalar: 0x44, advanceWidth: 800, lsb: 0, spec: .simple(contours: box)),
    ]
    // 0=red, 1=green, 2=blue (BGRA)
    let cpal = SFNTColorTestHelper.buildCPAL(colorsBGRA: [
      (0, 0, 255, 255), (0, 255, 0, 255), (255, 0, 0, 255),
    ])

    let pMul = buildCompositeGlyphPair(gid: 1, mode: 23)
    let pHard = buildCompositeGlyphPair(gid: 2, mode: 19)
    let pVarLin = buildVarLinearGradientGlyph(gid: 3)
    let pXformChild = buildGlyphTranslateLinearGradient(gid: 4)

    let colr = assembleCOLRv1(
      basePaints: [(1, pMul), (2, pHard), (3, pVarLin), (4, pXformChild)],
      layerPaints: []
    )
    b.extraTables = [("COLR", colr), ("CPAL", cpal)]
    return try SFNTParser.parse(b.build())
  }

  private static func buildCompositeGlyphPair(gid: UInt16, mode: UInt8) -> [UInt8] {
    // src = PaintGlyph(gid) -> PaintSolid(0 = red), dst = PaintGlyph(gid) -> PaintSolid(1 = green)
    var src: [UInt8] = [10]
    u24(6, &src)
    u16(gid, &src)
    src.append(2)
    u16(0, &src)
    f214(1.0, &src)
    var dst: [UInt8] = [10]
    u24(6, &dst)
    u16(gid, &dst)
    dst.append(2)
    u16(1, &dst)
    f214(1.0, &dst)
    var comp: [UInt8] = [32]
    u24(8, &comp)
    comp.append(mode)
    u24(UInt32(8 + src.count), &comp)
    return comp + src + dst
  }

  private static func buildVarLinearGradientGlyph(gid: UInt16) -> [UInt8] {
    var p: [UInt8] = [10]
    u24(6, &p)
    u16(gid, &p)
    // PaintVarLinearGradient (format 5): 1 + 3 + 12 + 4 (varIndexBase) = 20 bytes
    p.append(5)
    u24(20, &p)
    for v: Int16 in [0, 0, 800, 0, 0, 800] { i16(v, &p) }
    u32(0, &p)  // varIndexBase
    // VarColorLine: extend(1) + numStops(2) + 3 x 10-byte VarColorStop!
    p.append(0)
    u16(3, &p)
    for (off, pal): (Float, UInt16) in [(0.0, 0), (0.5, 1), (1.0, 2)] {
      f214(off, &p)
      u16(pal, &p)
      f214(1.0, &p)
      u32(0xDEAD_BEEF, &p)  // 4-byte varIndexBase padding tested by stride!
    }
    return p
  }

  private static func buildGlyphTranslateLinearGradient(gid: UInt16) -> [UInt8] {
    // PaintGlyph(gid) -> PaintTranslate(400, 0) -> PaintLinearGradient((0,0)->(400,0), red->blue)
    var p: [UInt8] = [10]
    u24(6, &p)
    u16(gid, &p)
    p.append(14)  // PaintTranslate (8 bytes)
    u24(8, &p)
    i16(400, &p)
    i16(0, &p)
    p.append(4)  // PaintLinearGradient (16 bytes)
    u24(16, &p)
    for v: Int16 in [0, 0, 400, 0, 0, 400] { i16(v, &p) }
    p.append(0)
    u16(2, &p)
    f214(0.0, &p)
    u16(0, &p)
    f214(1.0, &p)
    f214(1.0, &p)
    u16(2, &p)
    f214(1.0, &p)
    return p
  }

  private static func assembleCOLRv1(
    basePaints: [(UInt16, [UInt8])],
    layerPaints: [[UInt8]]
  ) -> [UInt8] {
    let baseListOff = 34
    let baseListHeader = 4 + basePaints.count * 6
    var baseBody: [UInt8] = []
    var baseRels: [UInt32] = []
    for (_, data) in basePaints {
      baseRels.append(UInt32(baseListHeader + baseBody.count))
      baseBody.append(contentsOf: data)
    }
    let layerListOff = layerPaints.isEmpty ? 0 : (baseListOff + baseListHeader + baseBody.count)

    var colr: [UInt8] = []
    u16(1, &colr)
    u16(0, &colr)
    u32(0, &colr)
    u32(0, &colr)
    u16(0, &colr)
    u32(UInt32(baseListOff), &colr)
    u32(UInt32(layerListOff), &colr)
    for _ in 0..<3 { u32(0, &colr) }
    u32(UInt32(basePaints.count), &colr)
    for (idx, (gid, _)) in basePaints.enumerated() {
      u16(gid, &colr)
      u32(baseRels[idx], &colr)
    }
    colr.append(contentsOf: baseBody)
    if !layerPaints.isEmpty {
      let layerHeader = 4 + layerPaints.count * 4
      var layerBody: [UInt8] = []
      var layerRels: [UInt32] = []
      for data in layerPaints {
        layerRels.append(UInt32(layerHeader + layerBody.count))
        layerBody.append(contentsOf: data)
      }
      u32(UInt32(layerPaints.count), &colr)
      for rel in layerRels { u32(rel, &colr) }
      colr.append(contentsOf: layerBody)
    }
    return colr
  }

  static func buildPhantomOriginShiftVarTTF() -> [UInt8] {
    var b = SFNTTestBuilder()
    b.familyName = "PhantomShiftVar"
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 600, lsb: 0, spec: .empty),
      .init(
        scalar: 0x41, advanceWidth: 600, lsb: 100,
        spec: .simple(contours: SFNTColorTestHelper.rectPts(100, 0, 400, 600))
      ),
    ]
    var fvar: [UInt8] = []
    for v: UInt16 in [1, 0, 16, 2, 1, 20, 0, 8] { u16(v, &fvar) }
    SFNTFormatTestFixtures.appendTag("wght", to: &fvar)
    for v: Float in [400, 400, 900] { fixed(v, &fvar) }
    u16(0, &fvar)
    u16(256, &fvar)

    // gvar: 1 shared tuple (+1.0); glyph 1 has 4 outline + 4 phantom pts.
    // All 8 pts: outline dx = 0, phantom pt 0 (idx 4) dx = +50!
    let ser: [UInt8] = [0, 7, 0, 0, 0, 0, 50, 0, 0, 0, 0x87]
    var g1: [UInt8] = []
    for v: UInt16 in [1, 8, UInt16(ser.count), 0x2000] { u16(v, &g1) }
    g1.append(contentsOf: ser)
    SFNTFormatTestFixtures.pad4(&g1)
    var gvar: [UInt8] = []
    for v: UInt16 in [1, 0, 1, 1] { u16(v, &gvar) }
    u32(32, &gvar)
    u16(2, &gvar)
    u16(1, &gvar)
    u32(34, &gvar)
    u32(0, &gvar)
    u32(0, &gvar)
    u32(UInt32(g1.count), &gvar)
    f214(1.0, &gvar)
    gvar.append(contentsOf: g1)

    b.extraTables = [("fvar", fvar), ("gvar", gvar)]
    return b.build()
  }
}
