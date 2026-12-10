import SerenaText

/// Binary `GDEF`/`GSUB`/`GPOS` table builders for deterministic Phase 39 shaping and fuzz tests.
enum Phase39OpenTypeFixtures {
  // MARK: - Synthetic Latin Font: liga (fi, fl), Extension Type 7, Multiple, Alternate

  static func buildLatinLigatureAndExtensionTTF() -> [UInt8] {
    var builder = SFNTTestBuilder()
    builder.familyName = "SerenaLatinOT"
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),  // 0: .notdef
      .init(scalar: 0x66, advanceWidth: 400, lsb: 0, spec: .empty),  // 1: 'f'
      .init(scalar: 0x69, advanceWidth: 300, lsb: 0, spec: .empty),  // 2: 'i'
      .init(scalar: 0x6C, advanceWidth: 300, lsb: 0, spec: .empty),  // 3: 'l'
      .init(scalar: 0x6F, advanceWidth: 500, lsb: 0, spec: .empty),  // 4: 'o'
      .init(scalar: 0x20, advanceWidth: 250, lsb: 0, spec: .empty),  // 5: ' '
      .init(scalar: nil, advanceWidth: 620, lsb: 0, spec: .empty),  // 6: fi ligature
      .init(scalar: nil, advanceWidth: 620, lsb: 0, spec: .empty),  // 7: fl ligature
      .init(scalar: 0x78, advanceWidth: 500, lsb: 0, spec: .empty),  // 8: 'x' -> multiple [4, 4]
      .init(scalar: 0x79, advanceWidth: 500, lsb: 0, spec: .empty),  // 9: 'y' -> alternate [10]
      .init(scalar: nil, advanceWidth: 550, lsb: 0, spec: .empty),  // 10: 'y.alt'
    ]
    let ligSub = makeLigatureSubtable(
      firstGlyph: 1,
      ligatures: [(ligGlyph: 6, components: [2]), (ligGlyph: 7, components: [3])]
    )
    let extLig = makeExtensionSubtable(extLookupType: 4, inner: ligSub)
    let multSub = makeMultipleSubtable(glyph: 8, sequence: [4, 4])
    let altSub = makeAlternateSubtable(glyph: 9, alternates: [10])
    let gsub = makeLayoutTable(
      scriptTag: "latn",
      features: [("liga", [0]), ("ccmp", [1]), ("calt", [2])],
      lookups: [
        (type: 7, flag: 0, subtables: [extLig]),
        (type: 2, flag: 0, subtables: [multSub]),
        (type: 3, flag: 0, subtables: [altSub]),
      ]
    )
    builder.extraTables = [("GSUB", gsub)]
    return builder.build()
  }

  // MARK: - Synthetic Arabic Font: GDEF + isol/init/medi/fina + rlig Lam-Alef + GPOS mark/mkmk

  /// Glyph IDs for the synthetic Arabic test font.
  enum ArabicGID {
    static let beh: UInt16 = 1  // U+0628
    static let lam: UInt16 = 2  // U+0644
    static let alef: UInt16 = 3  // U+0627
    static let fatha: UInt16 = 4  // U+064E (mark)
    static let shadda: UInt16 = 5  // U+0651 (mark)
    static let zwnj: UInt16 = 6  // U+200C
    static let behIsol: UInt16 = 7
    static let behInit: UInt16 = 8
    static let behMedi: UInt16 = 9
    static let behFina: UInt16 = 10
    static let lamInit: UInt16 = 11
    static let lamMedi: UInt16 = 12
    static let alefFina: UInt16 = 13
    static let lamAlefIsol: UInt16 = 14
    static let lamAlefFina: UInt16 = 15
  }

  static func buildArabicShapingTTF() -> [UInt8] {
    var builder = SFNTTestBuilder()
    builder.familyName = "SerenaArabicOT"
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),  // 0
      .init(scalar: 0x0628, advanceWidth: 600, lsb: 0, spec: .empty),  // 1 beh
      .init(scalar: 0x0644, advanceWidth: 500, lsb: 0, spec: .empty),  // 2 lam
      .init(scalar: 0x0627, advanceWidth: 400, lsb: 0, spec: .empty),  // 3 alef
      .init(scalar: 0x064E, advanceWidth: 0, lsb: 0, spec: .empty),  // 4 fatha (mark)
      .init(scalar: 0x0651, advanceWidth: 0, lsb: 0, spec: .empty),  // 5 shadda (mark)
      .init(scalar: 0x200C, advanceWidth: 0, lsb: 0, spec: .empty),  // 6 zwnj
      .init(scalar: nil, advanceWidth: 600, lsb: 0, spec: .empty),  // 7 beh.isol
      .init(scalar: nil, advanceWidth: 550, lsb: 0, spec: .empty),  // 8 beh.init
      .init(scalar: nil, advanceWidth: 520, lsb: 0, spec: .empty),  // 9 beh.medi
      .init(scalar: nil, advanceWidth: 580, lsb: 0, spec: .empty),  // 10 beh.fina
      .init(scalar: nil, advanceWidth: 480, lsb: 0, spec: .empty),  // 11 lam.init
      .init(scalar: nil, advanceWidth: 460, lsb: 0, spec: .empty),  // 12 lam.medi
      .init(scalar: nil, advanceWidth: 380, lsb: 0, spec: .empty),  // 13 alef.fina
      .init(scalar: nil, advanceWidth: 720, lsb: 0, spec: .empty),  // 14 lamAlef.isol
      .init(scalar: nil, advanceWidth: 700, lsb: 0, spec: .empty),  // 15 lamAlef.fina
    ]
    let gdef = makeGDEF(classes: [
      (ArabicGID.beh, 1), (ArabicGID.lam, 1), (ArabicGID.alef, 1),
      (ArabicGID.fatha, 3), (ArabicGID.shadda, 3),
      (ArabicGID.behIsol, 1), (ArabicGID.behInit, 1),
      (ArabicGID.behMedi, 1), (ArabicGID.behFina, 1),
      (ArabicGID.lamInit, 1), (ArabicGID.lamMedi, 1), (ArabicGID.alefFina, 1),
      (ArabicGID.lamAlefIsol, 2), (ArabicGID.lamAlefFina, 2),
    ])
    builder.extraTables = [
      ("GDEF", gdef), ("GSUB", buildArabicGSUB()), ("GPOS", buildArabicGPOS()),
    ]
    return builder.build()
  }

  private static func buildArabicGSUB() -> [UInt8] {
    let isolSub = makeSingleFormat2Subtable(pairs: [(ArabicGID.beh, ArabicGID.behIsol)])
    let initSub = makeSingleFormat2Subtable(pairs: [
      (ArabicGID.beh, ArabicGID.behInit), (ArabicGID.lam, ArabicGID.lamInit),
    ])
    let mediSub = makeSingleFormat2Subtable(pairs: [
      (ArabicGID.beh, ArabicGID.behMedi), (ArabicGID.lam, ArabicGID.lamMedi),
    ])
    let finaSub = makeSingleFormat2Subtable(pairs: [
      (ArabicGID.beh, ArabicGID.behFina), (ArabicGID.alef, ArabicGID.alefFina),
    ])
    let rligInit = makeLigatureSubtable(
      firstGlyph: ArabicGID.lamInit,
      ligatures: [(ArabicGID.lamAlefIsol, [ArabicGID.alefFina])]
    )
    let rligMedi = makeLigatureSubtable(
      firstGlyph: ArabicGID.lamMedi,
      ligatures: [(ArabicGID.lamAlefFina, [ArabicGID.alefFina])]
    )
    return makeLayoutTable(
      scriptTag: "arab",
      features: [
        ("isol", [0]), ("init", [1]), ("medi", [2]), ("fina", [3]), ("rlig", [4]),
      ],
      lookups: [
        (type: 1, flag: 0, subtables: [isolSub]),
        (type: 1, flag: 0, subtables: [initSub]),
        (type: 1, flag: 0, subtables: [mediSub]),
        (type: 1, flag: 0, subtables: [finaSub]),
        // lookupFlag 0x0008 = IgnoreMarks so Lam + Fatha + Alef still ligates!
        (type: 4, flag: 0x0008, subtables: [rligInit, rligMedi]),
      ]
    )
  }

  private static func buildArabicGPOS() -> [UInt8] {
    let markBaseSub = makeMarkToBaseSubtable(
      marks: [(ArabicGID.fatha, 0, (50, 500)), (ArabicGID.shadda, 0, (40, 520))],
      bases: [
        (ArabicGID.behIsol, (300, 700)),
        (ArabicGID.behInit, (280, 700)),
        (ArabicGID.lamAlefIsol, (360, 760)),
      ]
    )
    let markToMarkSub = makeMarkToBaseSubtable(
      marks: [(ArabicGID.fatha, 0, (50, 500))],
      bases: [(ArabicGID.shadda, (40, 680))]
    )
    return makeLayoutTable(
      scriptTag: "arab",
      features: [("mark", [0]), ("mkmk", [1])],
      lookups: [
        (type: 4, flag: 0, subtables: [markBaseSub]),
        (type: 6, flag: 0, subtables: [markToMarkSub]),
      ]
    )
  }

  // MARK: - Adversarial / Corrupt Tables for Fuzz Safety Tests

  static func buildSelfCyclicContextualGSUB() -> [UInt8] {
    // Lookup 0 is Type 5 Format 3 matching gid 1 and invoking lookupListIndex 0 recursively!
    var sub: [UInt8] = []
    u16(3, &sub)  // format 3
    u16(1, &sub)  // glyphCount = 1
    u16(1, &sub)  // seqLookupCount = 1
    u16(12, &sub)  // cov offset
    u16(0, &sub)  // seqIndex = 0
    u16(0, &sub)  // lookupListIndex = 0 (self cycle!)
    sub.append(contentsOf: makeCoverageFormat1([1]))
    return makeLayoutTable(
      scriptTag: "DFLT",
      features: [("calt", [0])],
      lookups: [(type: 5, flag: 0, subtables: [sub])]
    )
  }

  static func buildSelfRecursiveExtensionGSUB() -> [UInt8] {
    var ext: [UInt8] = []
    u16(1, &ext)  // format 1
    u16(7, &ext)  // illegal nested extension type 7
    u32(0, &ext)  // points back to itself!
    return makeLayoutTable(
      scriptTag: "DFLT",
      features: [("liga", [0])],
      lookups: [(type: 7, flag: 0, subtables: [ext])]
    )
  }

  static func buildRunawayMultipleGSUB() -> [UInt8] {
    let sub = makeMultipleSubtable(glyph: 1, sequence: [UInt16](repeating: 1, count: 16))
    return makeLayoutTable(
      scriptTag: "DFLT",
      features: [("ccmp", [0, 1, 2, 3, 4, 5])],
      lookups: [
        (type: 2, flag: 0, subtables: [sub]),
        (type: 2, flag: 0, subtables: [sub]),
        (type: 2, flag: 0, subtables: [sub]),
        (type: 2, flag: 0, subtables: [sub]),
        (type: 2, flag: 0, subtables: [sub]),
        (type: 2, flag: 0, subtables: [sub]),
      ]
    )
  }

  // MARK: - Low-Level Binary Table Encoders
}

extension Phase39OpenTypeFixtures {
  private static func makeGDEF(classes: [(UInt16, UInt16)]) -> [UInt8] {
    let sorted = classes.sorted { $0.0 < $1.0 }
    var clsDef: [UInt8] = []
    u16(2, &clsDef)
    u16(UInt16(sorted.count), &clsDef)
    for (g, c) in sorted {
      u16(g, &clsDef)
      u16(g, &clsDef)
      u16(c, &clsDef)
    }
    var gdef: [UInt8] = []
    u16(1, &gdef)
    u16(0, &gdef)
    u16(12, &gdef)  // glyphClassDefOffset
    u16(0, &gdef)
    u16(0, &gdef)
    u16(0, &gdef)
    gdef.append(contentsOf: clsDef)
    return gdef
  }

  private static func makeCoverageFormat1(_ glyphs: [UInt16]) -> [UInt8] {
    var d: [UInt8] = []
    u16(1, &d)
    u16(UInt16(glyphs.count), &d)
    for g in glyphs { u16(g, &d) }
    return d
  }

  private static func makeSingleFormat2Subtable(pairs: [(UInt16, UInt16)]) -> [UInt8] {
    let sorted = pairs.sorted { $0.0 < $1.0 }
    let covOff = 6 + sorted.count * 2
    var d: [UInt8] = []
    u16(2, &d)
    u16(UInt16(covOff), &d)
    u16(UInt16(sorted.count), &d)
    for (_, sub) in sorted { u16(sub, &d) }
    d.append(contentsOf: makeCoverageFormat1(sorted.map(\.0)))
    return d
  }

  private static func makeMultipleSubtable(glyph: UInt16, sequence: [UInt16]) -> [UInt8] {
    let covOff = 8
    let cov = makeCoverageFormat1([glyph])
    let seqOff = covOff + cov.count
    var d: [UInt8] = []
    u16(1, &d)
    u16(UInt16(covOff), &d)
    u16(1, &d)
    u16(UInt16(seqOff), &d)
    d.append(contentsOf: cov)
    u16(UInt16(sequence.count), &d)
    for g in sequence { u16(g, &d) }
    return d
  }

  private static func makeAlternateSubtable(glyph: UInt16, alternates: [UInt16]) -> [UInt8] {
    makeMultipleSubtable(glyph: glyph, sequence: alternates)
  }

  private static func makeLigatureSubtable(
    firstGlyph: UInt16,
    ligatures: [(ligGlyph: UInt16, components: [UInt16])]
  ) -> [UInt8] {
    let cov = makeCoverageFormat1([firstGlyph])
    let covOff = 8
    let setOff = covOff + cov.count
    var ligSet: [UInt8] = []
    u16(UInt16(ligatures.count), &ligSet)
    var ligPayloads: [[UInt8]] = []
    for lig in ligatures {
      var lp: [UInt8] = []
      u16(lig.ligGlyph, &lp)
      u16(UInt16(lig.components.count + 1), &lp)
      for c in lig.components { u16(c, &lp) }
      ligPayloads.append(lp)
    }
    var curOff = 2 + ligatures.count * 2
    for lp in ligPayloads {
      u16(UInt16(curOff), &ligSet)
      curOff += lp.count
    }
    for lp in ligPayloads { ligSet.append(contentsOf: lp) }

    var d: [UInt8] = []
    u16(1, &d)
    u16(UInt16(covOff), &d)
    u16(1, &d)
    u16(UInt16(setOff), &d)
    d.append(contentsOf: cov)
    d.append(contentsOf: ligSet)
    return d
  }

  private static func makeExtensionSubtable(extLookupType: UInt16, inner: [UInt8]) -> [UInt8] {
    var d: [UInt8] = []
    u16(1, &d)
    u16(extLookupType, &d)
    u32(8, &d)
    d.append(contentsOf: inner)
    return d
  }

  private static func makeMarkToBaseSubtable(
    marks: [(gid: UInt16, cls: UInt16, anchor: (Int16, Int16))],
    bases: [(gid: UInt16, anchor: (Int16, Int16))]
  ) -> [UInt8] {
    let sMarks = marks.sorted { $0.gid < $1.gid }
    let sBases = bases.sorted { $0.gid < $1.gid }
    let mCov = makeCoverageFormat1(sMarks.map(\.gid))
    let bCov = makeCoverageFormat1(sBases.map(\.gid))

    var mArr: [UInt8] = []
    u16(UInt16(sMarks.count), &mArr)
    var mAnchOff = 2 + sMarks.count * 4
    for m in sMarks {
      u16(m.cls, &mArr)
      u16(UInt16(mAnchOff), &mArr)
      mAnchOff += 6
    }
    for m in sMarks {
      u16(1, &mArr)
      i16(m.anchor.0, &mArr)
      i16(m.anchor.1, &mArr)
    }

    var bArr: [UInt8] = []
    u16(UInt16(sBases.count), &bArr)
    var bAnchOff = 2 + sBases.count * 2
    for _ in sBases {
      u16(UInt16(bAnchOff), &bArr)
      bAnchOff += 6
    }
    for b in sBases {
      u16(1, &bArr)
      i16(b.anchor.0, &bArr)
      i16(b.anchor.1, &bArr)
    }

    let mCovOff = 12
    let bCovOff = mCovOff + mCov.count
    let mArrOff = bCovOff + bCov.count
    let bArrOff = mArrOff + mArr.count
    var d: [UInt8] = []
    u16(1, &d)
    u16(UInt16(mCovOff), &d)
    u16(UInt16(bCovOff), &d)
    u16(1, &d)  // markClassCount = 1
    u16(UInt16(mArrOff), &d)
    u16(UInt16(bArrOff), &d)
    d.append(contentsOf: mCov)
    d.append(contentsOf: bCov)
    d.append(contentsOf: mArr)
    d.append(contentsOf: bArr)
    return d
  }

  private static func makeLayoutTable(
    scriptTag: String,
    features: [(tag: String, lookups: [UInt16])],
    lookups: [(type: UInt16, flag: UInt16, subtables: [[UInt8]])]
  ) -> [UInt8] {
    var scriptList: [UInt8] = []
    u16(1, &scriptList)
    tag(scriptTag, &scriptList)
    u16(8, &scriptList)
    u16(4, &scriptList)  // defaultLangSysOffset from ScriptTable
    u16(0, &scriptList)  // langSysCount
    u16(0, &scriptList)  // lookupOrder
    u16(0xFFFF, &scriptList)  // requiredFeatureIndex
    u16(UInt16(features.count), &scriptList)
    for i in 0..<features.count { u16(UInt16(i), &scriptList) }

    var featList: [UInt8] = []
    u16(UInt16(features.count), &featList)
    var fPayloads: [[UInt8]] = []
    for f in features {
      var fp: [UInt8] = []
      u16(0, &fp)
      u16(UInt16(f.lookups.count), &fp)
      for li in f.lookups { u16(li, &fp) }
      fPayloads.append(fp)
    }
    var fOff = 2 + features.count * 6
    for (i, f) in features.enumerated() {
      tag(f.tag, &featList)
      u16(UInt16(fOff), &featList)
      fOff += fPayloads[i].count
    }
    for fp in fPayloads { featList.append(contentsOf: fp) }

    var lookupList: [UInt8] = []
    u16(UInt16(lookups.count), &lookupList)
    var lPayloads: [[UInt8]] = []
    for lk in lookups {
      var lp: [UInt8] = []
      u16(lk.type, &lp)
      u16(lk.flag, &lp)
      u16(UInt16(lk.subtables.count), &lp)
      var subOff = 6 + lk.subtables.count * 2
      for st in lk.subtables {
        u16(UInt16(subOff), &lp)
        subOff += st.count
      }
      for st in lk.subtables { lp.append(contentsOf: st) }
      lPayloads.append(lp)
    }
    var lOff = 2 + lookups.count * 2
    for lp in lPayloads {
      u16(UInt16(lOff), &lookupList)
      lOff += lp.count
    }
    for lp in lPayloads { lookupList.append(contentsOf: lp) }

    let sOff = 10
    let featOff = sOff + scriptList.count
    let lkOff = featOff + featList.count
    var out: [UInt8] = []
    u16(1, &out)
    u16(0, &out)
    u16(UInt16(sOff), &out)
    u16(UInt16(featOff), &out)
    u16(UInt16(lkOff), &out)
    out.append(contentsOf: scriptList)
    out.append(contentsOf: featList)
    out.append(contentsOf: lookupList)
    return out
  }

  private static func u16(_ v: UInt16, _ out: inout [UInt8]) {
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
  }

  private static func i16(_ v: Int16, _ out: inout [UInt8]) {
    u16(UInt16(bitPattern: v), &out)
  }

  private static func u32(_ v: UInt32, _ out: inout [UInt8]) {
    out.append(UInt8((v >> 24) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
  }

  private static func tag(_ s: String, _ out: inout [UInt8]) {
    for b in s.utf8.prefix(4) { out.append(b) }
  }
}
