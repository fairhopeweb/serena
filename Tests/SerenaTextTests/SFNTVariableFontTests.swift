import SerenaCore
import SerenaRender
import SerenaText
import Testing

@Suite("Phase 27 Variable Fonts: fvar, avar, gvar (IUP), HVAR, & TextSystem Instantiation")
struct SFNTVariableFontTests {
  // MARK: - Synthetic Variable TTF Builder

  /// Builds a variable TrueType font with:
  /// - `wght` (100...900, default 400) and `wdth` (50...200, default 100)
  /// - Optional `avar` non-linear piecewise map on `wght` (`0.5 -> 0.8`)
  /// - Glyph 1 ('A'): 5-point contour where point 1 sits mid-edge `(200, 0)` between `(0, 0)` and
  ///   `(400, 0)`, left UNTOUCHED in `gvar` to prove TrueType IUP interpolates it to `dx = +100`!
  /// - Glyph 2 ('B'): 4-point contour with an intermediate tuple peaking at `wght = 650` (`0.5`).
  /// - Optional `HVAR` with `DeltaSetIndexMap` format 0 adding `+120` advance at `wght = 900`.
  private func buildVariableTTF(includeAvar: Bool, includeHVAR: Bool) -> [UInt8] {
    var builder = SFNTTestBuilder()
    builder.familyName = "SerenaVar"
    builder.styleName = "Regular"
    // Glyph 1 ('A'): 5-point rect with midpoint on bottom edge:
    // pt 0: (0,0), pt 1: (200,0) [untouched -> IUP!], pt 2: (400,0), pt 3: (400,600), pt 4: (0,600)
    let ptsA: [SFNTTestBuilder.ContourPoint] = [
      .init(x: 0, y: 0, onCurve: true),
      .init(x: 200, y: 0, onCurve: true),
      .init(x: 400, y: 0, onCurve: true),
      .init(x: 400, y: 600, onCurve: true),
      .init(x: 0, y: 600, onCurve: true),
    ]
    let ptsB: [SFNTTestBuilder.ContourPoint] = [
      .init(x: 0, y: 0, onCurve: true),
      .init(x: 300, y: 0, onCurve: true),
      .init(x: 300, y: 500, onCurve: true),
      .init(x: 0, y: 500, onCurve: true),
    ]
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 0x41, advanceWidth: 500, lsb: 0, spec: .simple(contours: [ptsA])),
      .init(scalar: 0x42, advanceWidth: 400, lsb: 0, spec: .simple(contours: [ptsB])),
    ]

    var extra: [(String, [UInt8])] = [
      ("fvar", buildFvar()),
      ("gvar", buildGvar()),
    ]
    if includeAvar {
      extra.append(("avar", buildAvar()))
    }
    if includeHVAR {
      extra.append(("HVAR", buildHVAR()))
    }
    builder.extraTables = extra
    return builder.build()
  }

  private func buildFvar() -> [UInt8] {
    var d: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &d)  // major
    SFNTFormatTestFixtures.appendU16(0, to: &d)  // minor
    SFNTFormatTestFixtures.appendU16(16, to: &d)  // axesArrayOffset
    SFNTFormatTestFixtures.appendU16(2, to: &d)  // reserved
    SFNTFormatTestFixtures.appendU16(2, to: &d)  // axisCount
    SFNTFormatTestFixtures.appendU16(20, to: &d)  // axisSize
    SFNTFormatTestFixtures.appendU16(1, to: &d)  // instanceCount
    SFNTFormatTestFixtures.appendU16(12, to: &d)  // instanceSize = 4 + 2*4
    // Axis 0: wght 100..400..900
    SFNTFormatTestFixtures.appendTag("wght", to: &d)
    SFNTFormatTestFixtures.appendFixed(100, to: &d)
    SFNTFormatTestFixtures.appendFixed(400, to: &d)
    SFNTFormatTestFixtures.appendFixed(900, to: &d)
    SFNTFormatTestFixtures.appendU16(0, to: &d)
    SFNTFormatTestFixtures.appendU16(256, to: &d)
    // Axis 1: wdth 50..100..200
    SFNTFormatTestFixtures.appendTag("wdth", to: &d)
    SFNTFormatTestFixtures.appendFixed(50, to: &d)
    SFNTFormatTestFixtures.appendFixed(100, to: &d)
    SFNTFormatTestFixtures.appendFixed(200, to: &d)
    SFNTFormatTestFixtures.appendU16(0, to: &d)
    SFNTFormatTestFixtures.appendU16(257, to: &d)
    // Named instance 0: Bold (700, 100)
    SFNTFormatTestFixtures.appendU16(258, to: &d)
    SFNTFormatTestFixtures.appendU16(0, to: &d)
    SFNTFormatTestFixtures.appendFixed(700, to: &d)
    SFNTFormatTestFixtures.appendFixed(100, to: &d)
    return d
  }

  private func buildAvar() -> [UInt8] {
    var d: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &d)
    SFNTFormatTestFixtures.appendU16(0, to: &d)
    SFNTFormatTestFixtures.appendU16(0, to: &d)
    SFNTFormatTestFixtures.appendU16(2, to: &d)  // axisCount
    // Axis 0 (wght): (-1->-1, 0->0, 0.5->0.8, 1->1)
    SFNTFormatTestFixtures.appendU16(4, to: &d)
    for (f, t): (Float, Float) in [(-1, -1), (0, 0), (0.5, 0.8), (1, 1)] {
      SFNTFormatTestFixtures.appendF2Dot14(f, to: &d)
      SFNTFormatTestFixtures.appendF2Dot14(t, to: &d)
    }
    // Axis 1 (wdth): identity
    SFNTFormatTestFixtures.appendU16(3, to: &d)
    for (f, t): (Float, Float) in [(-1, -1), (0, 0), (1, 1)] {
      SFNTFormatTestFixtures.appendF2Dot14(f, to: &d)
      SFNTFormatTestFixtures.appendF2Dot14(t, to: &d)
    }
    return d
  }

  private func buildGvar() -> [UInt8] {
    var sharedTuples: [UInt8] = []
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &sharedTuples)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &sharedTuples)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &sharedTuples)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &sharedTuples)
    let g1 = buildGvarGlyph1()
    let g2 = buildGvarGlyph2()

    let sharedOff = 20 + 4 * 4
    let dataArrayOff = sharedOff + sharedTuples.count
    var out: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &out)
    SFNTFormatTestFixtures.appendU16(0, to: &out)
    SFNTFormatTestFixtures.appendU16(2, to: &out)
    SFNTFormatTestFixtures.appendU16(2, to: &out)
    SFNTFormatTestFixtures.appendU32(UInt32(sharedOff), to: &out)
    SFNTFormatTestFixtures.appendU16(3, to: &out)
    SFNTFormatTestFixtures.appendU16(1, to: &out)
    SFNTFormatTestFixtures.appendU32(UInt32(dataArrayOff), to: &out)
    SFNTFormatTestFixtures.appendU32(0, to: &out)
    SFNTFormatTestFixtures.appendU32(0, to: &out)
    SFNTFormatTestFixtures.appendU32(UInt32(g1.count), to: &out)
    SFNTFormatTestFixtures.appendU32(UInt32(g1.count + g2.count), to: &out)
    out.append(contentsOf: sharedTuples)
    out.append(contentsOf: g1)
    out.append(contentsOf: g2)
    return out
  }

  private func buildGvarGlyph1() -> [UInt8] {
    var g1Ser0: [UInt8] = [5, 4, 0, 2, 1, 1, 2, 0x44]
    for v: Int16 in [0, 200, 200, 0, 150] { SFNTFormatTestFixtures.appendI16(v, to: &g1Ser0) }
    g1Ser0.append(contentsOf: [4, 0, 0, 40, 40, 0])
    let g1Ser1: [UInt8] = [0, 8, 0, 50, 100, 100, 0, 0, 100, 0, 0, 0x88]

    var g1: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(2, to: &g1)
    SFNTFormatTestFixtures.appendU16(12, to: &g1)
    SFNTFormatTestFixtures.appendU16(UInt16(g1Ser0.count), to: &g1)
    SFNTFormatTestFixtures.appendU16(0x2000 | 0, to: &g1)
    SFNTFormatTestFixtures.appendU16(UInt16(g1Ser1.count), to: &g1)
    SFNTFormatTestFixtures.appendU16(0x2000 | 1, to: &g1)
    g1.append(contentsOf: g1Ser0)
    g1.append(contentsOf: g1Ser1)
    SFNTFormatTestFixtures.pad4(&g1)
    return g1
  }

  private func buildGvarGlyph2() -> [UInt8] {
    let g2Ser: [UInt8] = [0, 7, 0, 100, 100, 0, 0, 0, 0, 0, 0x87]
    var g2: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &g2)
    SFNTFormatTestFixtures.appendU16(20, to: &g2)
    SFNTFormatTestFixtures.appendU16(UInt16(g2Ser.count), to: &g2)
    SFNTFormatTestFixtures.appendU16(0x8000 | 0x4000 | 0x2000, to: &g2)
    for v: Float in [0.5, 0.0, 0.0, 0.0, 1.0, 0.0] {
      SFNTFormatTestFixtures.appendF2Dot14(v, to: &g2)
    }
    g2.append(contentsOf: g2Ser)
    SFNTFormatTestFixtures.pad4(&g2)
    return g2
  }

  private func buildHVAR() -> [UInt8] {
    // ItemVariationStore at offset 20, DeltaSetIndexMap (format 0) after store.
    var ivs: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &ivs)  // format
    SFNTFormatTestFixtures.appendU32(12, to: &ivs)  // regionListOffset
    SFNTFormatTestFixtures.appendU16(1, to: &ivs)  // dataCount
    SFNTFormatTestFixtures.appendU32(28, to: &ivs)  // dataOffset[0]
    // Region list (16 bytes): axisCount=2, regionCount=1, wght=(0,1,1), wdth=(0,0,0)
    SFNTFormatTestFixtures.appendU16(2, to: &ivs)
    SFNTFormatTestFixtures.appendU16(1, to: &ivs)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &ivs)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &ivs)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &ivs)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &ivs)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &ivs)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &ivs)
    // ItemVariationData at +28: itemCount=2, wordDeltaCount=1 (1x Int16), regionIdxCount=1, idx=0
    SFNTFormatTestFixtures.appendU16(2, to: &ivs)
    SFNTFormatTestFixtures.appendU16(1, to: &ivs)
    SFNTFormatTestFixtures.appendU16(1, to: &ivs)
    SFNTFormatTestFixtures.appendU16(0, to: &ivs)
    SFNTFormatTestFixtures.appendI16(0, to: &ivs)  // item 0 -> +0
    SFNTFormatTestFixtures.appendI16(120, to: &ivs)  // item 1 -> +120

    // DeltaSetIndexMap format 0: entryFormat = 0x03 (1 byte per entry, 4 inner bits)
    // mapCount = 3 -> gid 0 -> (0,0), gid 1 -> (0,1), gid 2 -> (0,1)
    let map: [UInt8] = [0, 0x03, 0, 3, 0, 1, 1]

    let storeOff = 20
    let mapOff = storeOff + ivs.count
    var out: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &out)
    SFNTFormatTestFixtures.appendU16(0, to: &out)
    SFNTFormatTestFixtures.appendU32(UInt32(storeOff), to: &out)
    SFNTFormatTestFixtures.appendU32(UInt32(mapOff), to: &out)
    SFNTFormatTestFixtures.appendU32(0, to: &out)
    SFNTFormatTestFixtures.appendU32(0, to: &out)
    out.append(contentsOf: ivs)
    out.append(contentsOf: map)
    return out
  }

  // MARK: - Tests

  @Test(
    "fvar metadata, gvar TrueType IUP untouched-point interpolation, intermediate region, & HVAR")
  func variableFontFvarGvarIUPAndHVAR() throws {
    let bytes = buildVariableTTF(includeAvar: false, includeHVAR: true)
    let meta = try SFNTParser.inspectMetadata(bytes)
    #expect(meta.isVariable == true)
    #expect(meta.weightAxisRange == 100...900)
    #expect(meta.widthAxisRange == 50...200)

    let base = try SFNTParser.parse(bytes)
    #expect(base.variationAxes.count == 2)
    #expect(base.advanceWidth(for: 1) == 500)

    // Default coordinates reuse base faceID cleanly.
    let defInst = base.instantiated(coords: [
      FontVariationCoord(tag: .weight, value: 400),
      FontVariationCoord(tag: .width, value: 100),
    ])
    #expect(defInst.faceID == base.faceID)

    // Weight 900 -> HVAR adds +120 advance (500 -> 620), gvar widens contour 400 -> 600,
    // and untouched midpoint pt 1 (originally x=200) IUP-interpolates to x=300!
    let heavy = base.instantiated(coords: [FontVariationCoord(tag: .weight, value: 900)])
    #expect(heavy.faceID != base.faceID)
    #expect(heavy.weight == .black)
    #expect(abs(heavy.advanceWidth(for: 1) - 620) < 0.5)

    let outBaseA = try #require(base.outline(for: 1))
    let outHeavyA = try #require(heavy.outline(for: 1))
    #expect(abs(outBaseA.bounds.maxX - 400) < 0.5)
    #expect(abs(outHeavyA.bounds.maxX - 600) < 0.5)
    #expect(abs(outHeavyA.bounds.maxY - 640) < 0.5)
    // Verify pt 1 (end of segment 0 from pt 0 to pt 1) was IUP-interpolated from 200 -> 300!
    let seg0End = outHeavyA.contours[0][0].p2
    #expect(abs(seg0End.x - 300) < 0.5 && abs(seg0End.y - 0) < 0.5)

    // Width 200 combines independently with Weight 900 (+200 + +100 = +300 -> maxX = 700).
    let heavyWide = base.instantiated(coords: [
      FontVariationCoord(tag: .weight, value: 900),
      FontVariationCoord(tag: .width, value: 200),
    ])
    #expect(heavyWide.faceID != heavy.faceID)
    let outHW = try #require(heavyWide.outline(for: 1))
    #expect(abs(outHW.bounds.maxX - 700) < 0.5)

    // Intermediate tuple on glyph 2 ('B'): peaks at wght=650 (+100), drops back to 0 at wght=900!
    let mid = base.instantiated(coords: [FontVariationCoord(tag: .weight, value: 650)])
    let outMidB = try #require(mid.outline(for: 2))
    let outHeavyB = try #require(heavy.outline(for: 2))
    #expect(abs(outMidB.bounds.maxX - 400) < 0.5)
    #expect(abs(outHeavyB.bounds.maxX - 300) < 0.5)
  }

  @Test("avar non-linear segment map and gvar phantom-point advance fallback without HVAR")
  func avarMappingAndPhantomAdvanceFallback() throws {
    let bytes = buildVariableTTF(includeAvar: true, includeHVAR: false)
    let base = try SFNTParser.parse(bytes)

    // At wght=650 (raw norm = 0.5), avar remaps 0.5 -> 0.8!
    // So gvar +200 delta yields 400 + 200*0.8 = 560, and phantom +150 yields 500 + 150*0.8 = 620!
    let mapped = base.instantiated(coords: [FontVariationCoord(tag: .weight, value: 650)])
    let outA = try #require(mapped.outline(for: 1))
    #expect(abs(outA.bounds.maxX - 560) < 1.0)
    #expect(abs(mapped.advanceWidth(for: 1) - 620) < 1.0)
  }

  @Test(
    "TextSystem automatically instantiates variable weights, widths, spans, and isolates caches")
  func textSystemAutomaticVariableInstantiation() throws {
    let bytes = buildVariableTTF(includeAvar: false, includeHVAR: true)
    let varFace = try SFNTParser.parse(bytes)
    var system = TextSystem(useBundledFonts: false)
    system.registerFont(varFace)

    let regStyle = TextStyle(fontFamily: "SerenaVar", fontSize: 20, weight: .regular)
    let boldStyle = TextStyle(fontFamily: "SerenaVar", fontSize: 20, weight: .bold)
    let blackStyle = TextStyle(fontFamily: "SerenaVar", fontSize: 20, weight: .black)
    let wideStyle = TextStyle(
      fontFamily: "SerenaVar", fontSize: 20, weight: .black, fontWidth: 200
    )

    let fReg = system.resolveFont(for: regStyle)
    let fBold = system.resolveFont(for: boldStyle)
    let fBlack = system.resolveFont(for: blackStyle)
    let fWide = system.resolveFont(for: wideStyle)
    #expect(Set([fReg.faceID, fBold.faceID, fBlack.faceID, fWide.faceID]).count == 4)

    let mReg = system.measure(text: "AAA", style: regStyle)
    let mBold = system.measure(text: "AAA", style: boldStyle)
    let mBlack = system.measure(text: "AAA", style: blackStyle)
    #expect(mReg.x < mBold.x && mBold.x < mBlack.x)

    // Rich span with .black weight inside .regular paragraph resolves & caches distinct faceID!
    let span = TextSpan(range: 1..<2, weight: .black)
    let layout = system.layout(text: "AA", spans: [span], style: regStyle)
    let glyphs = layout.lines[0].glyphs
    #expect(glyphs.count == 2)
    #expect(glyphs[0].faceID == fReg.faceID)
    #expect(glyphs[1].faceID == fBlack.faceID)
    #expect(glyphs[1].advance > glyphs[0].advance)
    let emitted = system.emitInstances(for: layout, style: regStyle, mode: .atlasR8)
    #expect(emitted.count == 2)
    #expect(emitted[1].rect.z > emitted[0].rect.z)
  }
}
