import SerenaText

/// Binary SFNT / OpenType fixtures targeting Phase 39B reviewer blockers B9–B13.
enum Phase39RegressionFixtures {
  /// B9: GPOS Cursive (`Int16.max` / `Int16.min`) and Mark-to-Base (`Int16.max` / `Int16.min`).
  static func buildExtremeAnchorGPOSTTF() -> [UInt8] {
    var b = SFNTTestBuilder()
    b.familyName = "SerenaExtremeGPOS"
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),  // 0
      .init(scalar: 0x41, advanceWidth: 500, lsb: 0, spec: .empty),  // 1 'A'
      .init(scalar: 0x42, advanceWidth: 500, lsb: 0, spec: .empty),  // 2 'B'
      .init(scalar: 0x43, advanceWidth: 0, lsb: 0, spec: .empty),  // 3 'C' (mark)
    ]
    // Cursive subtable: cov=[1, 2]; gid 1 has exit=(0, Int16.max), gid 2 has entry=(0, Int16.min).
    var curs: [UInt8] = []
    u16(1, &curs)  // format 1
    u16(14, &curs)  // covOff = 6 + 2*4
    u16(2, &curs)  // entryExitCount = 2
    u16(0, &curs)  // gid 1 entry = nil
    u16(22, &curs)  // gid 1 exit off = 14 + 8
    u16(28, &curs)  // gid 2 entry off = 22 + 6
    u16(0, &curs)  // gid 2 exit = nil
    curs.append(contentsOf: cov1([1, 2]))  // 8 bytes at +14
    anchor(0, Int16.max, &curs)  // 6 bytes at +22
    anchor(0, Int16.min, &curs)  // 6 bytes at +28

    // Mark-to-Base subtable: mark gid 3 (Int16.min, Int16.max), base gid 1 (Int16.max, Int16.min).
    var m2b: [UInt8] = []
    u16(1, &m2b)
    u16(12, &m2b)  // mCovOff (6 bytes)
    u16(18, &m2b)  // bCovOff (6 bytes)
    u16(1, &m2b)  // markClassCount = 1
    u16(24, &m2b)  // mArrOff (12 bytes)
    u16(36, &m2b)  // bArrOff (10 bytes)
    m2b.append(contentsOf: cov1([3]))
    m2b.append(contentsOf: cov1([1]))
    u16(1, &m2b)  // markCount = 1
    u16(0, &m2b)  // class 0
    u16(6, &m2b)  // anchor off from mArr start
    anchor(Int16.min, Int16.max, &m2b)
    u16(1, &m2b)  // baseCount = 1
    u16(4, &m2b)  // anchor off from bArr start
    anchor(Int16.max, Int16.min, &m2b)

    let gpos = buildTable(
      script: "latn", reqFeat: 0xFFFF, features: [("curs", [0]), ("mark", [1])],
      lookups: [(3, 0, [curs]), (4, 0, [m2b])]
    )
    b.extraTables = [("GPOS", gpos)]
    return b.build()
  }

  /// B10: GSUB Type 2 Multiple deleting gid 1 ('a') and gid 2 ('b') via empty sequences.
  static func buildEmptyMultipleDeleteTTF() -> [UInt8] {
    var b = SFNTTestBuilder()
    b.familyName = "SerenaEmptyMult"
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 0x61, advanceWidth: 400, lsb: 0, spec: .empty),  // 1 'a'
      .init(scalar: 0x62, advanceWidth: 400, lsb: 0, spec: .empty),  // 2 'b'
      .init(scalar: 0x63, advanceWidth: 500, lsb: 0, spec: .empty),  // 3 'c'
    ]
    var sub: [UInt8] = []
    u16(1, &sub)  // format 1
    u16(10, &sub)  // covOff = 6 + 2*2
    u16(2, &sub)  // seqCount = 2
    u16(18, &sub)  // seq[0] off = 10 + 8
    u16(20, &sub)  // seq[1] off = 18 + 2
    sub.append(contentsOf: cov1([1, 2]))  // 8 bytes
    u16(0, &sub)  // empty sequence for gid 1
    u16(0, &sub)  // empty sequence for gid 2
    let gsub = buildTable(
      script: "latn", reqFeat: 0xFFFF, features: [("ccmp", [0])], lookups: [(2, 0, [sub])]
    )
    b.extraTables = [("GSUB", gsub)]
    return b.build()
  }

  /// B11: Arabic font with `requiredFeatureIndex = 0` (`SingleFormat1` delta `+1`) + `rlig`.
  static func buildArabicRequiredFeatureTTF() -> [UInt8] {
    var b = SFNTTestBuilder()
    b.familyName = "SerenaArabReq"
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 0x0628, advanceWidth: 600, lsb: 0, spec: .empty),  // 1 beh
      .init(scalar: nil, advanceWidth: 600, lsb: 0, spec: .empty),  // 2 beh + 1 (once!)
      .init(scalar: nil, advanceWidth: 600, lsb: 0, spec: .empty),  // 3 beh + 2 (bug if twice!)
    ]
    // SingleFormat1 delta +1 covering both gid 1 and gid 2 so a double application yields gid 3!
    var single: [UInt8] = []
    u16(1, &single)  // format 1
    u16(6, &single)  // covOff
    i16(1, &single)  // delta = +1
    single.append(contentsOf: cov1([1, 2]))
    let gsub = buildTable(
      script: "arab", reqFeat: 0, features: [("rclt", [0]), ("rlig", [])],
      lookups: [(1, 0, [single])]
    )
    b.extraTables = [("GSUB", gsub)]
    return b.build()
  }

  /// B12: Tiny (`<= 64 B`) truncated payloads with `0xFFFF` array counts across GSUB & GPOS.
  static func buildTruncatedHugeCountPayloads() -> (gsub: [[UInt8]], gpos: [[UInt8]]) {
    let tinyCov = cov1([1])  // 6 bytes
    var mult: [UInt8] = []
    u16(1, &mult)
    u16(6, &mult)
    u16(0xFFFF, &mult)
    mult.append(contentsOf: tinyCov)

    var pair1: [UInt8] = []
    u16(1, &pair1)
    u16(10, &pair1)
    u16(0x0004, &pair1)
    u16(0, &pair1)
    u16(0xFFFF, &pair1)
    pair1.append(contentsOf: tinyCov)

    var mArrHuge: [UInt8] = []
    u16(1, &mArrHuge)
    u16(12, &mArrHuge)
    u16(12, &mArrHuge)
    u16(1, &mArrHuge)
    u16(18, &mArrHuge)
    u16(20, &mArrHuge)
    mArrHuge.append(contentsOf: tinyCov)
    u16(0xFFFF, &mArrHuge)
    u16(0, &mArrHuge)

    var bArrHuge: [UInt8] = []
    u16(1, &bArrHuge)
    u16(12, &bArrHuge)
    u16(12, &bArrHuge)
    u16(1, &bArrHuge)
    u16(18, &bArrHuge)
    u16(20, &bArrHuge)
    bArrHuge.append(contentsOf: tinyCov)
    u16(0, &bArrHuge)
    u16(0xFFFF, &bArrHuge)

    let gsubs = [
      buildMinimalLookupTable(type: 2, subtable: mult),
      buildMinimalLookupTable(type: 4, subtable: mult),
      buildMinimalLookupTable(type: 5, subtable: mult),
      buildMinimalLookupTable(type: 6, subtable: mult),
    ]
    let gposs = [
      buildMinimalLookupTable(type: 2, subtable: pair1),
      buildMinimalLookupTable(type: 3, subtable: mult),
      buildMinimalLookupTable(type: 4, subtable: mArrHuge),
      buildMinimalLookupTable(type: 4, subtable: bArrHuge),
    ]
    return (gsubs, gposs)
  }

  private static func buildMinimalLookupTable(type: UInt16, subtable: [UInt8]) -> [UInt8] {
    // 10-byte header + 2-byte empty ScriptList + 2-byte empty FeatureList + 12-byte LookupList.
    var out: [UInt8] = []
    u16(1, &out)
    u16(0, &out)
    u16(10, &out)  // scriptListOffset
    u16(12, &out)  // featureListOffset
    u16(14, &out)  // lookupListOffset
    u16(0, &out)  // scriptCount = 0
    u16(0, &out)  // featureCount = 0
    u16(1, &out)  // lookupCount = 1
    u16(4, &out)  // lookupOffset[0]
    u16(type, &out)
    u16(0, &out)  // lookupFlag
    u16(1, &out)  // subtableCount = 1
    u16(8, &out)  // subtableOffset[0]
    out.append(contentsOf: subtable)
    return out
  }

  /// B13: Contextual GSUB shrinking nested lookup + nested lookup with `IgnoreMarks`.
  static func buildContextualNestedShrinkAndFlagTTF() -> [UInt8] {
    var b = SFNTTestBuilder()
    b.familyName = "SerenaCtxNested"
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),  // 0
      .init(scalar: 0x61, advanceWidth: 500, lsb: 0, spec: .empty),  // 1 'a' (base)
      .init(scalar: 0x62, advanceWidth: 500, lsb: 0, spec: .empty),  // 2 'b' (base)
      .init(scalar: 0x63, advanceWidth: 500, lsb: 0, spec: .empty),  // 3 'c' (base)
      .init(scalar: 0x0301, advanceWidth: 0, lsb: 0, spec: .empty),  // 4 combining acute (mark)
      .init(scalar: nil, advanceWidth: 700, lsb: 0, spec: .empty),  // 5 ab.liga (ligature)
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),  // 6 c.sub
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),  // 7 bad mark sub
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),  // 8 bad lig sub
    ]
    var gdef: [UInt8] = []
    for v: UInt16 in [1, 0, 12, 0, 0, 0, 1, 1, 5, 1, 1, 1, 3, 2] { u16(v, &gdef) }
    b.extraTables = [("GDEF", gdef), ("GSUB", buildContextualNestedGSUB())]
    return b.build()
  }

  private static func buildContextualNestedGSUB() -> [UInt8] {
    var ctxShrink: [UInt8] = []
    for v: UInt16 in [3, 3, 3, 24, 30, 36, 0, 1, 1, 2, 2, 3] { u16(v, &ctxShrink) }
    ctxShrink.append(contentsOf: cov1([1]))
    ctxShrink.append(contentsOf: cov1([2]))
    ctxShrink.append(contentsOf: cov1([3]))

    var lig12: [UInt8] = []
    for v: UInt16 in [1, 8, 1, 14] { u16(v, &lig12) }
    lig12.append(contentsOf: cov1([1]))
    for v: UInt16 in [1, 4, 5, 2, 2] { u16(v, &lig12) }

    var badMut: [UInt8] = []
    for v: UInt16 in [2, 10, 2, 8, 8] { u16(v, &badMut) }
    badMut.append(contentsOf: cov1([2, 5]))

    var sub3: [UInt8] = []
    for v: UInt16 in [2, 8, 1, 6] { u16(v, &sub3) }
    sub3.append(contentsOf: cov1([3]))

    var ctxMark: [UInt8] = []
    for v: UInt16 in [3, 2, 1, 14, 20, 1, 5] { u16(v, &ctxMark) }
    ctxMark.append(contentsOf: cov1([1]))
    ctxMark.append(contentsOf: cov1([4]))

    var markSub: [UInt8] = []
    for v: UInt16 in [2, 8, 1, 7] { u16(v, &markSub) }
    markSub.append(contentsOf: cov1([4]))

    return buildTable(
      script: "latn", reqFeat: 0xFFFF, features: [("calt", [0, 4])],
      lookups: [
        (5, 0, [ctxShrink]), (4, 0, [lig12]), (1, 0, [badMut]),
        (1, 0, [sub3]), (5, 0, [ctxMark]), (1, 0x0008, [markSub]),
      ]
    )
  }
}

extension Phase39RegressionFixtures {
  private static func cov1(_ glyphs: [UInt16]) -> [UInt8] {
    var d: [UInt8] = []
    u16(1, &d)
    u16(UInt16(glyphs.count), &d)
    for g in glyphs { u16(g, &d) }
    return d
  }

  private static func anchor(_ x: Int16, _ y: Int16, _ out: inout [UInt8]) {
    u16(1, &out)
    i16(x, &out)
    i16(y, &out)
  }

  private static func buildTable(
    script: String,
    reqFeat: UInt16,
    features: [(String, [UInt16])],
    lookups: [(UInt16, UInt16, [[UInt8]])]
  ) -> [UInt8] {
    var sList: [UInt8] = []
    u16(1, &sList)
    for b in script.utf8.prefix(4) { sList.append(b) }
    u16(8, &sList)
    u16(4, &sList)
    u16(0, &sList)
    u16(0, &sList)
    u16(reqFeat, &sList)
    u16(UInt16(features.count), &sList)
    for i in 0..<features.count { u16(UInt16(i), &sList) }

    var fList: [UInt8] = []
    u16(UInt16(features.count), &fList)
    var fPayloads: [[UInt8]] = []
    for (_, lIdxs) in features {
      var fp: [UInt8] = []
      u16(0, &fp)
      u16(UInt16(lIdxs.count), &fp)
      for li in lIdxs { u16(li, &fp) }
      fPayloads.append(fp)
    }
    var fOff = 2 + features.count * 6
    for (i, (t, _)) in features.enumerated() {
      for b in t.utf8.prefix(4) { fList.append(b) }
      u16(UInt16(fOff), &fList)
      fOff += fPayloads[i].count
    }
    for fp in fPayloads { fList.append(contentsOf: fp) }

    var lList: [UInt8] = []
    u16(UInt16(lookups.count), &lList)
    var lPayloads: [[UInt8]] = []
    for (lt, lf, subs) in lookups {
      var lp: [UInt8] = []
      u16(lt, &lp)
      u16(lf, &lp)
      u16(UInt16(subs.count), &lp)
      var subOff = 6 + subs.count * 2
      for st in subs {
        u16(UInt16(subOff), &lp)
        subOff += st.count
      }
      for st in subs { lp.append(contentsOf: st) }
      lPayloads.append(lp)
    }
    var lOff = 2 + lookups.count * 2
    for lp in lPayloads {
      u16(UInt16(lOff), &lList)
      lOff += lp.count
    }
    for lp in lPayloads { lList.append(contentsOf: lp) }

    var out: [UInt8] = []
    u16(1, &out)
    u16(0, &out)
    u16(10, &out)
    u16(UInt16(10 + sList.count), &out)
    u16(UInt16(10 + sList.count + fList.count), &out)
    out.append(contentsOf: sList)
    out.append(contentsOf: fList)
    out.append(contentsOf: lList)
    return out
  }

  private static func u16(_ v: UInt16, _ out: inout [UInt8]) {
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
  }

  private static func i16(_ v: Int16, _ out: inout [UInt8]) {
    u16(UInt16(bitPattern: v), &out)
  }
}
