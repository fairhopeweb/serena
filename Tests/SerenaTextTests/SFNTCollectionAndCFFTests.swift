import SerenaCore
import SerenaRender
import SerenaText
import Testing

@Suite("Phase 27 SFNT Collections (.ttc/.otc), Metadata Scanner, & CFF/CFF2 Decoder")
struct SFNTCollectionAndCFFTests {
  // MARK: - Collections & Fast Metadata-Only Scanner

  @Test("TTC v1.0 & v2.0 collection parsing, faceCount, parseFace, and metadata parity")
  func ttcParsingAndMetadataParity() throws {
    let (face0Bytes, face1Bytes) = buildCollectionTestFaces()
    for version: UInt32 in [0x0001_0000, 0x0002_0000] {
      let ttc = SFNTFormatTestFixtures.buildTTC(faces: [face0Bytes, face1Bytes], version: version)
      #expect(try SFNTParser.faceCount(in: ttc) == 2)
      #expect(try SFNTParser.faceCount(in: face0Bytes) == 1)

      let defaultFace = try SFNTParser.parse(ttc)
      let faces = try SFNTParser.parseCollection(ttc)
      #expect(faces.count == 2)
      #expect(defaultFace.faceID == faces[0].faceID)
      #expect(faces[0].faceID != faces[1].faceID)
      #expect(faces[0].faceIndex == 0 && faces[1].faceIndex == 1)
      #expect(faces[0].familyName == "CollFace" && faces[0].weight == .regular)
      #expect(faces[1].familyName == "CollFace Typo" && faces[1].weight == .bold)
      #expect(faces[1].fontStyle == .italic)

      let metas = try SFNTParser.inspectCollectionMetadata(ttc)
      #expect(metas.count == 2)
      #expect(metas[0].familyName == faces[0].familyName)
      #expect(metas[0].hasOutlines == true && metas[0].hasColorTables == false)
      #expect(metas[1].familyName == "CollFace Typo")
      #expect(metas[1].typographicFamilyName == "CollFace Typo")
      #expect(metas[1].typographicStyleName == "Bold Italic")
      #expect(metas[1].postScriptName == "CollFace-BoldItalic")
      #expect(metas[1].isMonospace == true)
      #expect(metas[1].hasOutlines == false)
      #expect(try SFNTParser.inspectMetadata(ttc, faceIndex: 1) == metas[1])
    }
  }

  private func buildCollectionTestFaces() -> ([UInt8], [UInt8]) {
    let rect: [[SFNTTestBuilder.ContourPoint]] = [
      [
        .init(x: 50, y: 0, onCurve: true), .init(x: 450, y: 0, onCurve: true),
        .init(x: 450, y: 700, onCurve: true), .init(x: 50, y: 700, onCurve: true),
      ]
    ]
    var b0 = SFNTTestBuilder()
    b0.familyName = "CollFace"
    b0.styleName = "Regular"
    b0.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 0x41, advanceWidth: 600, lsb: 50, spec: .simple(contours: rect)),
    ]
    b0.extraTables = [
      ("OS/2", SFNTFormatTestFixtures.buildOS2Table(weight: 400)),
      ("post", SFNTFormatTestFixtures.buildPostTable(isFixedPitch: false)),
    ]
    let face1Bytes = SFNTFormatTestFixtures.buildSFNT(
      tables: [
        ("cmap", SFNTFormatTestFixtures.buildCmapFormat12(mappings: [(0x41, 1)])),
        ("head", SFNTFormatTestFixtures.buildHeadTable()),
        ("hhea", SFNTFormatTestFixtures.buildHheaTable(numGlyphs: 2)),
        ("hmtx", SFNTFormatTestFixtures.buildHmtxTable(advances: [600, 600])),
        ("maxp", SFNTFormatTestFixtures.buildMaxpTable(numGlyphs: 2)),
        (
          "name",
          SFNTFormatTestFixtures.buildNameTable(records: [
            (1, "CollFace Legacy"), (2, "Bold Italic"),
            (6, "CollFace-BoldItalic"), (16, "CollFace Typo"), (17, "Bold Italic"),
          ])
        ),
        ("OS/2", SFNTFormatTestFixtures.buildOS2Table(weight: 700, fsSelection: 0x0001)),
        ("post", SFNTFormatTestFixtures.buildPostTable(isFixedPitch: true)),
      ]
    )
    return (b0.build(), face1Bytes)
  }

  @Test("Malformed TTC headers, duplicate offsets, >256 faces, and bad faceIndex throw safely")
  func ttcValidationGuards() throws {
    // Invalid collection version.
    var badVer: [UInt8] = Array("ttcf".utf8)
    SFNTFormatTestFixtures.appendU32(0x0003_0000, to: &badVer)
    SFNTFormatTestFixtures.appendU32(1, to: &badVer)
    SFNTFormatTestFixtures.appendU32(16, to: &badVer)
    #expect(throws: SFNTError.invalidCollectionHeader) {
      _ = try SFNTParser.faceCount(in: badVer)
    }

    // Too many faces (>256).
    var tooMany: [UInt8] = Array("ttcf".utf8)
    SFNTFormatTestFixtures.appendU32(0x0001_0000, to: &tooMany)
    SFNTFormatTestFixtures.appendU32(257, to: &tooMany)
    #expect(throws: SFNTError.invalidCollectionHeader) {
      _ = try SFNTParser.faceCount(in: tooMany)
    }

    // Duplicate face offsets.
    var dupOffsets: [UInt8] = Array("ttcf".utf8)
    SFNTFormatTestFixtures.appendU32(0x0001_0000, to: &dupOffsets)
    SFNTFormatTestFixtures.appendU32(2, to: &dupOffsets)
    SFNTFormatTestFixtures.appendU32(20, to: &dupOffsets)
    SFNTFormatTestFixtures.appendU32(20, to: &dupOffsets)
    dupOffsets.append(contentsOf: [UInt8](repeating: 0, count: 32))
    #expect(throws: SFNTError.invalidCollectionHeader) {
      _ = try SFNTParser.faceCount(in: dupOffsets)
    }

    // Out-of-bounds faceIndex.
    var b = SFNTTestBuilder()
    b.glyphs = [.init(scalar: 0x41, advanceWidth: 500, lsb: 0, spec: .empty)]
    let single = b.build()
    #expect(throws: SFNTError.invalidFaceIndex(1)) {
      _ = try SFNTParser.parseFace(single, index: 1)
    }
    #expect(throws: SFNTError.invalidFaceIndex(-1)) {
      _ = try SFNTParser.inspectMetadata(single, faceIndex: -1)
    }
  }

  // MARK: - CFF v1 & CFF2 Outlines

  @Test("CFF v1 .otf decodes lines, curves, hints, width, local/global subrs, and flex operators")
  func cffV1CharStringOperatorsAndSubrs() throws {
    let i = SFNTFormatTestFixtures.cffInt
    // Global subr 0 (called via -107): draws top-right corner line (400, 0) then (0, 600)
    let gsubr0: [UInt8] = i(400) + [6] + i(600) + [7, 11]  // hlineto, vlineto, return
    // Local subr 0 (called via -107): draws left return edge (-400, 0) + return
    let lsubr0: [UInt8] = i(-400) + [6, 11]

    // Glyph 1 ('A'): optional width (500), hstem (0 100), hintmask (1 mask byte), rmoveto (50, 50),
    // callgsubr 0, callsubr 0, endchar
    let csA: [UInt8] =
      i(500) + i(0) + i(100) + [1, 19, 0x80]
      + i(50) + i(50) + [21]
      + i(-107) + [29]
      + i(-107) + [10]
      + [14]

    // Glyph 2 ('B'): curved contour via rrcurveto + hvcurveto + vhcurveto + hhcurveto + vvcurveto
    let csB: [UInt8] =
      i(100) + i(100) + [21]  // rmoveto (100,100)
      + i(100) + i(0) + i(100) + i(100) + i(0) + i(100) + [8]  // rrcurveto -> (300, 300)
      + i(100) + i(50) + i(50) + i(100) + [31]  // hvcurveto -> (450, 450)
      + i(50) + i(-50) + i(50) + i(-100) + [30]  // vhcurveto -> (300, 550)
      + i(-100) + i(-50) + i(-50) + i(-50) + [27]  // hhcurveto -> (100, 500)
      + i(-100) + i(0) + i(-100) + i(-200) + [26]  // vvcurveto -> (100, 100)
      + [14]

    // Glyph 3 ('C'): hflex + rcurveline + rlinecurve
    let csC: [UInt8] =
      i(50) + i(200) + [21]
      + i(50) + i(50) + i(20) + i(50) + i(50) + i(50) + i(50) + [12, 34]  // hflex -> (350, 200)
      + i(0) + i(50) + i(-50) + i(50) + i(-50) + i(0) + i(-100) + i(0) + [24]  // rcurveline
      + i(-50) + i(-50) + i(-50) + i(0) + i(0) + i(-50) + i(0) + i(-50) + [25]  // rlinecurve
      + [14]

    let otf = SFNTFormatTestFixtures.buildCFFv1OTF(
      mappings: [(0x41, 1), (0x42, 2), (0x43, 3)],
      charStrings: [[14], csA, csB, csC],
      globalSubrs: [gsubr0],
      localSubrs: [lsubr0]
    )

    let face = try SFNTParser.parse(otf)
    #expect(face.familyName == "TestCFF")
    #expect(face.glyphCount == 4)

    let outA = try #require(face.outline(for: 1))
    #expect(outA.contours.count == 1)
    #expect(abs(outA.bounds.minX - 50) < 0.5 && abs(outA.bounds.maxX - 450) < 0.5)
    #expect(abs(outA.bounds.minY - 50) < 0.5 && abs(outA.bounds.maxY - 650) < 0.5)

    let outB = try #require(face.outline(for: 2))
    #expect(outB.contours.count == 1 && outB.contours[0].count >= 5)
    #expect(outB.bounds.width > 300 && outB.bounds.height > 400)

    let outC = try #require(face.outline(for: 3))
    #expect(outC.contours.count == 1 && !outC.isEmpty)
  }

  @Test("CID-keyed CFF v1 .otf selects per-glyph FDArray Private DICT local subrs via FDSelect")
  func cidKeyedFDArrayAndFDSelect() throws {
    let i = SFNTFormatTestFixtures.cffInt
    // FD 0 local subr 0: narrow 100x400 box.
    let fd0Subr: [UInt8] = i(100) + [6] + i(400) + [7] + i(-100) + [6, 11]
    // FD 1 local subr 0: wide 500x400 box.
    let fd1Subr: [UInt8] = i(500) + [6] + i(400) + [7] + i(-500) + [6, 11]
    // Both glyphs invoke local subr 0!
    let callLocal0: [UInt8] = i(0) + i(0) + [21] + i(-107) + [10, 14]

    let otf = SFNTFormatTestFixtures.buildCFFv1OTF(
      familyName: "TestCID",
      mappings: [(0x4E00, 1), (0x4E01, 2)],
      charStrings: [[14], callLocal0, callLocal0],
      cidFDLocalSubrs: [[fd0Subr], [fd1Subr]],
      fdSelectFormat3: [(first: 0, fd: 0), (first: 2, fd: 1)]
    )
    let face = try SFNTParser.parse(otf)
    let out1 = try #require(face.outline(for: 1))
    let out2 = try #require(face.outline(for: 2))
    #expect(abs(out1.bounds.width - 100) < 0.5)
    #expect(abs(out2.bounds.width - 500) < 0.5)
  }

  @Test("CFF2 variable .otf applies vsindex + blend variation deltas cleanly")
  func cff2BlendVariation() throws {
    let i = SFNTFormatTestFixtures.cffInt
    // Glyph 1 ('A'): starts at (0,0), right edge dx = 200 + 300 * scalar via blend!
    // Stack for blend(n=1, k=1): [200, 300, 1] -> [200 + 300*s] -> hlineto -> vlineto -> hlineto
    let csA: [UInt8] =
      i(0) + i(0) + [21]
      + i(0) + [15]  // vsindex 0
      + i(200) + i(300) + i(1) + [16]  // blend 1 operand with delta +300
      + [6]  // hlineto
      + i(600) + [7]  // vlineto
      + i(-200) + i(-300) + i(1) + [16]
      + [6]  // hlineto back to x=0
    let otf = SFNTFormatTestFixtures.buildCFF2VariableOTF(charStrings: [[], csA])
    let base = try SFNTParser.parse(otf)
    let bold = base.instantiated(coords: [FontVariationCoord(tag: .weight, value: 900)])
    let mid = base.instantiated(coords: [FontVariationCoord(tag: .weight, value: 650)])

    let outBase = try #require(base.outline(for: 1))
    let outMid = try #require(mid.outline(for: 1))
    let outBold = try #require(bold.outline(for: 1))
    #expect(abs(outBase.bounds.width - 200) < 1.0)
    #expect(abs(outMid.bounds.width - 350) < 1.0)
    #expect(abs(outBold.bounds.width - 500) < 1.0)
  }

  @Test("Adaptive cubic-to-quadratic conversion stays within <= 0.25 font-unit error")
  func cubicToQuadraticAccuracy() throws {
    let p0 = SIMD2<Float>(0, 0)
    let p1 = SIMD2<Float>(0, 400)
    let p2 = SIMD2<Float>(400, -100)
    let p3 = SIMD2<Float>(400, 300)
    var quads: [QuadraticSegment] = []
    // Convert via CFF CharString rrcurveto and verify max chord distance from true cubic!
    let i = SFNTFormatTestFixtures.cffInt
    let cs: [UInt8] =
      i(0) + i(0) + [21]
      + i(0) + i(400) + i(400) + i(-500) + i(0) + i(400) + [8, 14]
    let otf = SFNTFormatTestFixtures.buildCFFv1OTF(
      mappings: [(0x41, 1)], charStrings: [[14], cs]
    )
    let face = try SFNTParser.parse(otf)
    let outline = try #require(face.outline(for: 1))
    // Drop closing line segment from (400, 300) back to (0, 0).
    quads = Array(outline.contours[0].dropLast())
    #expect(quads.count >= 2 && quads.count <= 64)

    // Sample true cubic at 101 points and compare against matching uniform-subdivision quadratic.
    var maxError: Float = 0.0
    let segCount = quads.count
    for step in 0...100 {
      let t = Float(step) / 100.0
      let u = 1.0 - t
      let cPt =
        p0 * (u * u * u) + p1 * (3 * u * u * t) + p2 * (3 * u * t * t) + p3 * (t * t * t)
      let scaled = t * Float(segCount)
      let segIdx = min(Int(scaled.rounded(.down)), segCount - 1)
      let qt = scaled - Float(segIdx)
      let qu = 1.0 - qt
      let q = quads[segIdx]
      let qPt = q.p0 * (qu * qu) + q.p1 * (2 * qu * qt) + q.p2 * (qt * qt)
      let d = ((cPt.x - qPt.x) * (cPt.x - qPt.x) + (cPt.y - qPt.y) * (cPt.y - qPt.y)).squareRoot()
      maxError = max(maxError, d)
    }
    #expect(maxError <= 0.25)
  }

  @Test("CFF self-recursive subr (>16 depth) and truncated CFF fail cleanly without trapping")
  func cffSafetyGuards() throws {
    let i = SFNTFormatTestFixtures.cffInt
    // Local subr 0 calls itself infinitely!
    let infiniteSubr: [UInt8] = i(-107) + [10, 11]
    let csRecurse: [UInt8] = i(0) + i(0) + [21] + i(-107) + [10, 14]
    let otf = SFNTFormatTestFixtures.buildCFFv1OTF(
      mappings: [(0x41, 1)],
      charStrings: [[14], csRecurse],
      localSubrs: [infiniteSubr]
    )
    let face = try SFNTParser.parse(otf)
    #expect(face.outline(for: 1) == nil)

    // Truncated CFF table throws SFNTError cleanly.
    let truncated = SFNTFormatTestFixtures.buildSFNT(
      signature: 0x4F54_544F,
      tables: [
        ("CFF ", [1, 0, 4, 1, 0, 1]),
        ("cmap", SFNTFormatTestFixtures.buildCmapFormat12(mappings: [(0x41, 1)])),
        ("head", SFNTFormatTestFixtures.buildHeadTable()),
        ("hhea", SFNTFormatTestFixtures.buildHheaTable(numGlyphs: 2)),
        ("hmtx", SFNTFormatTestFixtures.buildHmtxTable(advances: [500, 500])),
        ("maxp", SFNTFormatTestFixtures.buildMaxpTable(numGlyphs: 2, cffVersion: true)),
      ]
    )
    #expect(throws: SFNTError.self) {
      _ = try SFNTParser.parse(truncated)
    }
  }
}
