import SerenaCore
import Testing

@testable import SerenaText

@Suite("Phase 39B — Pure-Swift OpenType GSUB/GPOS/GDEF, Arabic, HarfBuzz Vars, & Segmentation")
struct Phase39OpenTypeShapingTests {
  // MARK: - Real Bundled Inter & JetBrains Mono Pure-Swift Shaping (Zero libharfbuzz)

  @Test("Bundled Inter GSUB ligatures and GPOS kerning (AV, To, Wa) work in PureSwiftShaperBackend")
  func bundledInterGSUBAndGPOSKerning() throws {
    let shaper = PureSwiftShaperBackend()
    let inter = BundledFonts.interRegular
    let tables = try #require(inter.openTypeLayout)
    #expect(tables.gdef != nil && tables.gsub != nil && tables.gpos != nil)

    // Inter `calt` Type 4 ligatures merge "->" -> right arrow and "=>" -> double arrow.
    let arrowGlyphs = shaper.shapeRun(ShapingRunRequest(text: "->", fontSize: 24), face: inter)
    #expect(arrowGlyphs.count == 1)
    #expect(arrowGlyphs[0].cluster == 0 && arrowGlyphs[0].byteLength == 2)
    #expect(arrowGlyphs[0].glyphID == inter.glyphID(for: "\u{2192}"))

    let fatArrow = shaper.shapeRun(ShapingRunRequest(text: "=>", fontSize: 24), face: inter)
    #expect(fatArrow.count == 1)
    #expect(fatArrow[0].byteLength == 2)
    #expect(fatArrow[0].glyphID == inter.glyphID(for: "\u{21D2}"))

    // Inter has NO legacy `kern` table; verify measurable advance reduction from GPOS Format 1/2/9!
    let scale = inter.metrics.scale(forFontSize: 24)
    for pair in ["AV", "To", "Wa"] {
      let scalars = Array(pair.unicodeScalars)
      let rawSum =
        (inter.advanceWidth(for: inter.glyphID(for: scalars[0]))
          + inter.advanceWidth(for: inter.glyphID(for: scalars[1]))) * scale
      let shaped = shaper.shapeRun(ShapingRunRequest(text: pair, fontSize: 24), face: inter)
      #expect(shaped.count == 2)
      let kernedSum = shaped[0].xAdvance + shaped[1].xAdvance
      #expect(kernedSum < rawSum - 0.1, "Expected GPOS kerning reduction for '\(pair)'")
    }

    // "AVA" kerns BOTH AV and VA pairs (cursor advances by 1 when valueFormat2 == 0).
    let ava = shaper.shapeRun(ShapingRunRequest(text: "AVA", fontSize: 24), face: inter)
    #expect(ava.count == 3)
    let rawA = inter.advanceWidth(for: inter.glyphID(for: "A")) * scale
    let rawV = inter.advanceWidth(for: inter.glyphID(for: "V")) * scale
    #expect(ava[0].xAdvance < rawA - 0.1)
    #expect(ava[1].xAdvance < rawV - 0.1)
  }

  @Test("Bundled JetBrains Mono GSUB calt programming ligatures (->, !=, ===) shape in pure Swift")
  func bundledJetBrainsMonoProgrammingLigatures() throws {
    let shaper = PureSwiftShaperBackend()
    let mono = BundledFonts.jetBrainsMonoRegular
    #expect(mono.openTypeLayout?.gsub != nil)

    let rawHyphen = mono.glyphID(for: "-")
    let rawGreater = mono.glyphID(for: ">")
    let rawBang = mono.glyphID(for: "!")
    let rawEqual = mono.glyphID(for: "=")

    let arrow = shaper.shapeRun(ShapingRunRequest(text: "->", fontSize: 18), face: mono)
    #expect(arrow.count == 2)
    #expect(arrow.map(\.glyphID) != [rawHyphen, rawGreater])

    let notEq = shaper.shapeRun(ShapingRunRequest(text: "!=", fontSize: 18), face: mono)
    #expect(notEq.count == 2)
    #expect(notEq.map(\.glyphID) != [rawBang, rawEqual])

    let tripleEq = shaper.shapeRun(ShapingRunRequest(text: "===", fontSize: 18), face: mono)
    #expect(tripleEq.count == 3)
    #expect(tripleEq.map(\.glyphID) != [rawEqual, rawEqual, rawEqual])
  }

  @Test(
    "GSUB liga (fi, fl), Extension Type 7, Multiple Type 2, and Alternate Type 3 preserve clusters"
  )
  func syntheticGSUBLigaturesMultipleAlternateAndExtension() throws {
    let face = try SFNTParser.parse(Phase39OpenTypeFixtures.buildLatinLigatureAndExtensionTTF())
    let shaper = PureSwiftShaperBackend()

    let lig = shaper.shapeRun(ShapingRunRequest(text: "fi fl", fontSize: 20), face: face)
    #expect(lig.count == 3)
    #expect(lig[0].glyphID == 6 && lig[0].cluster == 0 && lig[0].byteLength == 2)
    #expect(lig[1].glyphID == 5 && lig[1].cluster == 2 && lig[1].byteLength == 1)
    #expect(lig[2].glyphID == 7 && lig[2].cluster == 3 && lig[2].byteLength == 2)

    // Multiple substitution expands 'x' (gid 8) -> [4, 4] keeping cluster 0 & byteLengths [1, 0].
    let mult = shaper.shapeRun(ShapingRunRequest(text: "x", fontSize: 20), face: face)
    #expect(mult.map(\.glyphID) == [4, 4])
    #expect(mult.map(\.cluster) == [0, 0])
    #expect(mult.map(\.byteLength) == [1, 0])

    // Alternate substitution replaces 'y' (gid 9) -> first alternate gid 10.
    let alt = shaper.shapeRun(ShapingRunRequest(text: "y", fontSize: 20), face: face)
    #expect(alt.map(\.glyphID) == [10])
  }

  // MARK: - Arabic Joining Rules & Synthetic Arabic GSUB + GPOS Mark Attachment

  @Test(
    "ArabicShaping joining engine handles isol/init/medi/fina, ZWNJ, ZWJ, and transparent marks"
  )
  func arabicJoiningRulesAndControlCharacters() {
    // "مرحبا" (Meem[D], Reh[R], Hah[D], Beh[D], Alef[R])
    let marhaba = Array("\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}".unicodeScalars)
    #expect(
      ArabicShaping.computeJoiningForms(for: marhaba)
        == [.initial, .final, .initial, .medial, .final]
    )

    // "سلام" (Seen[D], Lam[D], Alef[R], Meem[D])
    let salam = Array("\u{0633}\u{0644}\u{0627}\u{0645}".unicodeScalars)
    #expect(
      ArabicShaping.computeJoiningForms(for: salam)
        == [.initial, .medial, .final, .isolated]
    )

    // ZWNJ explicitly breaks joining on both sides.
    let zwnjBreak = Array("\u{0628}\u{200C}\u{0628}".unicodeScalars)
    #expect(ArabicShaping.computeJoiningForms(for: zwnjBreak) == [.isolated, .none, .isolated])

    // ZWJ forces medial joining on an otherwise isolated letter.
    let zwjForce = Array("\u{200D}\u{0628}\u{200D}".unicodeScalars)
    #expect(ArabicShaping.computeJoiningForms(for: zwjForce) == [.none, .medial, .none])

    // Transparent diacritic (Fatha U+064E) does not disrupt joining between neighbors.
    let withMark = Array("\u{0628}\u{064E}\u{0628}".unicodeScalars)
    #expect(ArabicShaping.computeJoiningForms(for: withMark) == [.initial, .none, .final])

    // Extended Arabic, Syriac, N'Ko, and Mandaic scripts classify accurately.
    #expect(ArabicShaping.joiningType(of: "\u{0640}") == .joinCausing)
    #expect(ArabicShaping.joiningType(of: "\u{0710}") == .right)  // Syriac Alaph
    #expect(ArabicShaping.joiningType(of: "\u{07CA}") == .dual)  // N'Ko Letter A
    #expect(ArabicShaping.joiningType(of: "\u{0840}") == .right)  // Mandaic Halqa
  }

  @Test("Pure-Swift Arabic GSUB positional + Lam-Alef rlig + GPOS mark-to-base & mark-to-mark")
  func syntheticArabicGSUBAndGPOSMarkAttachment() throws {
    let face = try SFNTParser.parse(Phase39OpenTypeFixtures.buildArabicShapingTTF())
    let shaper = PureSwiftShaperBackend()
    let gid = Phase39OpenTypeFixtures.ArabicGID.self

    // Connected Beh x 3 -> [beh.init, beh.medi, beh.fina]
    let beh3 = shaper.shapeRun(
      ShapingRunRequest(text: "\u{0628}\u{0628}\u{0628}", direction: .rtl, fontSize: 20),
      face: face
    )
    #expect(beh3.map(\.glyphID) == [UInt32(gid.behInit), UInt32(gid.behMedi), UInt32(gid.behFina)])

    // ZWNJ breaks Beh+Beh into [beh.isol, zwnj, beh.isol]
    let broken = shaper.shapeRun(
      ShapingRunRequest(text: "\u{0628}\u{200C}\u{0628}", direction: .rtl, fontSize: 20),
      face: face
    )
    #expect(broken.map(\.glyphID) == [UInt32(gid.behIsol), UInt32(gid.zwnj), UInt32(gid.behIsol)])

    // Mandatory Lam-Alef ligature ("لا") -> single LamAlef.isol glyph spanning 4 UTF-8 bytes!
    let lamAlef = shaper.shapeRun(
      ShapingRunRequest(text: "\u{0644}\u{0627}", direction: .rtl, fontSize: 20),
      face: face
    )
    #expect(lamAlef.count == 1)
    #expect(lamAlef[0].glyphID == UInt32(gid.lamAlefIsol) && lamAlef[0].byteLength == 4)

    // Lam + Fatha + Alef: IgnoreMarks allows Lam-Alef ligature AND GPOS attaches Fatha onto it!
    let lamFathaAlef = shaper.shapeRun(
      ShapingRunRequest(text: "\u{0644}\u{064E}\u{0627}", direction: .rtl, fontSize: 20),
      face: face
    )
    #expect(lamFathaAlef.count == 2)
    #expect(lamFathaAlef[0].glyphID == UInt32(gid.lamAlefIsol))
    #expect(lamFathaAlef[1].glyphID == UInt32(gid.fatha))
    // Scale = 20 / 1000 = 0.02; (360, 760) - (50, 500) = (310, 260) -> (6.2, 5.2).
    #expect(abs(lamFathaAlef[1].xOffset - 6.2) < 0.05)
    #expect(abs(lamFathaAlef[1].yOffset - 5.2) < 0.05)

    // Stacked marks Beh + Shadda + Fatha exercise both mark-to-base AND mark-to-mark!
    let stacked = shaper.shapeRun(
      ShapingRunRequest(text: "\u{0628}\u{0651}\u{064E}", direction: .rtl, fontSize: 20),
      face: face
    )
    #expect(stacked.count == 3)
    #expect(stacked[0].glyphID == UInt32(gid.behIsol))
    // Shadda attaches to Beh.isol: (300-40, 700-520) * 0.02 = (5.2, 3.6)
    #expect(abs(stacked[1].xOffset - 5.2) < 0.05 && abs(stacked[1].yOffset - 3.6) < 0.05)
    // Fatha stacks onto Shadda via mkmk: shaddaOffset + (40-50, 680-500) * 0.02 = (5.0, 7.2)
    #expect(abs(stacked[2].xOffset - 5.0) < 0.05 && abs(stacked[2].yOffset - 7.2) < 0.05)
  }

  // MARK: - HarfBuzz Variable-Font ABI, Variation Cache Keys, & canShape

  @Test(
    "HBVariationC C-ABI layout, FNV-1a variation cache keys, and HarfBuzz canShape variable faces"
  )
  func harfBuzzVariationsABIAndCacheKeys() throws {
    #expect(MemoryLayout<HBVariationC>.size == 8)
    #expect(MemoryLayout<HBVariationC>.stride == 8)
    #expect(MemoryLayout<HBVariationC>.alignment == 4)
    #expect(MemoryLayout<HBVariationC>.offset(of: \.tag) == 0)
    #expect(MemoryLayout<HBVariationC>.offset(of: \.value) == 4)

    let wght = FontVariationAxisTag.weight.rawValue
    let wdth = FontVariationAxisTag.width.rawValue
    let hEmpty = HarfBuzzDynamicLoader.variationHash([])
    let h400 = HarfBuzzDynamicLoader.variationHash([(tag: wght, value: 400)])
    let h700 = HarfBuzzDynamicLoader.variationHash([(tag: wght, value: 700)])
    let hOrderA = HarfBuzzDynamicLoader.variationHash([
      (tag: wght, value: 700), (tag: wdth, value: 90),
    ])
    let hOrderB = HarfBuzzDynamicLoader.variationHash([
      (tag: wdth, value: 90), (tag: wght, value: 700),
    ])
    #expect(hEmpty == 0)
    #expect(h400 != 0 && h700 != 0 && h400 != h700)
    #expect(hOrderA == hOrderB)

    let sampleFont: [UInt8] = [0, 1, 0, 0, 0, 1, 0, 16]
    let k400 = HarfBuzzDynamicLoader.makeCacheKey(
      fontSpan: sampleFont.span, faceIndex: 0, cacheKey: 42,
      variations: [(tag: wght, value: 400)]
    )
    let k700 = HarfBuzzDynamicLoader.makeCacheKey(
      fontSpan: sampleFont.span, faceIndex: 0, cacheKey: 42,
      variations: [(tag: wght, value: 700)]
    )
    #expect(k400 != k700)

    let varBytes = BlockerFixtures.buildPhantomOriginShiftVarTTF()
    let baseFace = try SFNTParser.parse(varBytes)
    let boldFace = baseFace.instantiated(coords: [FontVariationCoord(tag: .weight, value: 700)])
    #expect(boldFace.harfBuzzVariations.contains { $0.tag == wght && abs($0.value - 700) < 0.01 })

    let systemHB = HarfBuzzShaperBackend()
    #expect(systemHB.canShape(face: boldFace) == systemHB.supportsVariations)
    let missingHB = HarfBuzzShaperBackend(
      loader: HarfBuzzDynamicLoader(candidatePaths: ["/nonexistent/libharfbuzz.so.999"])
    )
    #expect(!missingHB.supportsVariations)
    #expect(!missingHB.canShape(face: boldFace))
  }

  // MARK: - Unicode UAX #29 Segmentation & Multi-Script Splitting

  @Test(
    "UnicodeSegmentation preserves ZWJ emoji, flags, combining marks, Hangul, CRLF, and script runs"
  )
  func unicodeGraphemeWordAndScriptSegmentation() {
    let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
    #expect(UnicodeSegmentation.graphemeClusterRanges(in: family) == [0..<family.utf8.count])

    let astronaut = "\u{1F469}\u{1F3FD}\u{200D}\u{1F680}"
    #expect(UnicodeSegmentation.graphemeClusterRanges(in: astronaut) == [0..<astronaut.utf8.count])

    let flags = "\u{1F1FA}\u{1F1F8}\u{1F1EC}\u{1F1E7}"
    #expect(UnicodeSegmentation.graphemeClusterRanges(in: flags) == [0..<8, 8..<16])

    let accented = "e\u{0301}a\u{0308}"
    #expect(UnicodeSegmentation.graphemeClusterRanges(in: accented) == [0..<3, 3..<6])

    let crlf = "a\r\nb"
    #expect(UnicodeSegmentation.graphemeClusterRanges(in: crlf) == [0..<1, 1..<3, 3..<4])

    let hangulJamo = "\u{1100}\u{1161}\u{11A8}"
    #expect(
      UnicodeSegmentation.graphemeClusterRanges(in: hangulJamo) == [0..<hangulJamo.utf8.count]
    )

    let sentence = "don't stop 3.14!"
    let words = UnicodeSegmentation.wordRanges(in: sentence).map { range -> String in
      let u = sentence.utf8
      let s = u.index(u.startIndex, offsetBy: range.lowerBound)
      let e = u.index(u.startIndex, offsetBy: range.upperBound)
      return String(sentence[s..<e])
    }
    #expect(words == ["don't", " ", "stop", " ", "3.14", "!"])

    let multiScript = "Hello \u{0645}\u{0631}\u{062D}\u{0628}\u{0627} 123 \u{65E5}\u{672C}\u{8A9E}"
    let runs = UnicodeSegmentation.splitScriptRuns(in: multiScript)
    #expect(runs.map(\.script) == [.latin, .arabic, .han])
    #expect(runs.first?.byteRange.lowerBound == 0)
    #expect(runs.last?.byteRange.upperBound == multiScript.utf8.count)
  }

  // MARK: - Corrupt & Adversarial OpenType Binary Fuzz Resilience

  @Test("Corrupt, truncated, cyclic, and runaway GDEF/GSUB/GPOS binaries never crash or hang")
  func adversarialOpenTypeFuzzResilience() throws {
    let corruptPayloads: [[UInt8]] = [
      [],
      [0x00, 0x01],
      [0x00, 0x01, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF],
      [UInt8](repeating: 0xFF, count: 64),
      [UInt8](repeating: 0x00, count: 64),
      // Format 2 Coverage/ClassDef with inverted range start > end and bogus counts
      [0, 1, 0, 0, 0, 12, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1, 0, 10, 0, 5, 0, 1],
    ]
    for payload in corruptPayloads {
      _ = OpenTypeLayoutTables.parse(gdef: payload.span, gsub: payload.span, gpos: payload.span)
    }

    // Self-recursive Extension Type 7 -> 7 must safely drop the malformed subtable.
    let badExt = Phase39OpenTypeFixtures.buildSelfRecursiveExtensionGSUB()
    let parsedExt = OpenTypeLayoutTables.parse(gsub: badExt.span)
    #expect(parsedExt?.gsub?.lookups.first?.subtables.isEmpty ?? true)

    // Self-cyclic Contextual Type 5 lookup & runaway Multiple expansion terminate cleanly!
    var cyclicBuilder = SFNTTestBuilder()
    cyclicBuilder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 0x41, advanceWidth: 500, lsb: 0, spec: .empty),
    ]
    cyclicBuilder.extraTables = [("GSUB", Phase39OpenTypeFixtures.buildSelfCyclicContextualGSUB())]
    let cyclicFace = try SFNTParser.parse(cyclicBuilder.build())
    let shaper = PureSwiftShaperBackend()
    let cyclicOut = shaper.shapeRun(ShapingRunRequest(text: "AAA", fontSize: 16), face: cyclicFace)
    #expect(cyclicOut.count == 3)

    var runawayBuilder = SFNTTestBuilder()
    runawayBuilder.glyphs = cyclicBuilder.glyphs
    runawayBuilder.extraTables = [("GSUB", Phase39OpenTypeFixtures.buildRunawayMultipleGSUB())]
    let runawayFace = try SFNTParser.parse(runawayBuilder.build())
    let runawayOut = shaper.shapeRun(
      ShapingRunRequest(text: "AAAA", fontSize: 16), face: runawayFace
    )
    #expect(!runawayOut.isEmpty && runawayOut.count <= 65_536)
  }
}

extension Phase39OpenTypeShapingTests {
  // MARK: - Reviewer Blocker Regressions (B9–B14) & Cleanups

  @Test("B9: Extreme Int16.max / Int16.min GPOS cursive and mark anchors never overflow")
  func extremeInt16GPOSAnchorsNeverOverflow() throws {
    let face = try SFNTParser.parse(Phase39RegressionFixtures.buildExtremeAnchorGPOSTTF())
    let shaper = PureSwiftShaperBackend()

    let cursive = shaper.shapeRun(ShapingRunRequest(text: "AB", fontSize: 20), face: face)
    #expect(cursive.count == 2)
    #expect(
      cursive.allSatisfy { $0.xOffset.isFinite && $0.yOffset.isFinite && $0.xAdvance.isFinite })
    // Scale = 20 / 1000 = 0.02; (32767 - (-32768)) * 0.02 = +1310.7
    #expect(abs(cursive[1].yOffset - 1_310.7) < 0.5)

    let mark = shaper.shapeRun(ShapingRunRequest(text: "AC", fontSize: 20), face: face)
    #expect(mark.count == 2)
    #expect(mark.allSatisfy { $0.xOffset.isFinite && $0.yOffset.isFinite && $0.xAdvance.isFinite })
    // xOffset=(32767-(-32768)-500)*0.02=1300.7; yOffset=(-32768-32767)*0.02=-1310.7
    #expect(abs(mark[1].xOffset - 1_300.7) < 0.5)
    #expect(abs(mark[1].yOffset - (-1_310.7)) < 0.5)
  }

  @Test("B10: Empty GSUB Multiple substitution at index 0 deletes consecutive glyphs & keeps bytes")
  func emptyMultipleSubstitutionConsecutiveAndByteSpan() throws {
    let face = try SFNTParser.parse(Phase39RegressionFixtures.buildEmptyMultipleDeleteTTF())
    let shaper = PureSwiftShaperBackend()

    let out = shaper.shapeRun(ShapingRunRequest(text: "abc", fontSize: 20), face: face)
    #expect(out.count == 1)
    #expect(out[0].glyphID == 3)
    #expect(out[0].cluster == 0 && out[0].byteLength == 3)

    let allDeleted = shaper.shapeRun(ShapingRunRequest(text: "ab", fontSize: 20), face: face)
    #expect(allDeleted.isEmpty)
  }

  @Test("B11: Arabic requiredFeatureIndex applies exactly once across pre/post GSUB stages")
  func arabicRequiredFeatureAppliesOnce() throws {
    let face = try SFNTParser.parse(Phase39RegressionFixtures.buildArabicRequiredFeatureTTF())
    let shaper = PureSwiftShaperBackend()

    let out = shaper.shapeRun(
      ShapingRunRequest(text: "\u{0628}", direction: .rtl, fontSize: 20), face: face
    )
    #expect(out.map(\.glyphID) == [2])
  }

  @Test("B12: Tiny truncated GSUB/GPOS payloads with 0xFFFF counts reject cleanly without OOM")
  func truncatedHugeCountsRejectCleanly() {
    let payloads = Phase39RegressionFixtures.buildTruncatedHugeCountPayloads()
    for gsub in payloads.gsub {
      #expect(gsub.count <= 64)
      let parsed = OpenTypeLayoutTables.parse(gsub: gsub.span)
      #expect(parsed?.gsub?.lookups.first?.subtables.isEmpty ?? true)
    }
    for gpos in payloads.gpos {
      #expect(gpos.count <= 64)
      let parsed = OpenTypeLayoutTables.parse(gpos: gpos.span)
      #expect(parsed?.gpos?.lookups.first?.subtables.isEmpty ?? true)
    }
  }

  @Test(
    "B13: Contextual nested shrinking invalidates consumed indices and honors nested lookupFlag")
  func contextualNestedShrinkAndLookupFlag() throws {
    let face = try SFNTParser.parse(
      Phase39RegressionFixtures.buildContextualNestedShrinkAndFlagTTF()
    )
    let shaper = PureSwiftShaperBackend()

    // L1 ligates [1,2]->5; consumed seqIdx 1 skips L2 on ligature 5; L3 mutates 3->6.
    let shrunk = shaper.shapeRun(ShapingRunRequest(text: "abc", fontSize: 20), face: face)
    #expect(shrunk.map(\.glyphID) == [5, 6])

    // L4 matches [1, 4(mark)], nested L5 has IgnoreMarks so mark 4 must stay 4 (not 7).
    let markPreserved = shaper.shapeRun(
      ShapingRunRequest(text: "a\u{0301}", fontSize: 20), face: face
    )
    #expect(markPreserved.map(\.glyphID) == [1, 4])
  }

  @Test(
    "B14 & Cleanups: UAX #29 GB11 double-ZWJ splits, U+061C transparent, and Tatweel script run")
  func gb11DoubleZWJAndScriptCleanups() {
    let doubleZWJ = "\u{1F469}\u{200D}\u{200D}\u{1F4BB}"
    #expect(UnicodeSegmentation.graphemeClusterRanges(in: doubleZWJ).count == 2)

    let zwjExtendZWJ = "\u{1F469}\u{200D}\u{0301}\u{200D}\u{1F4BB}"
    #expect(UnicodeSegmentation.graphemeClusterRanges(in: zwjExtendZWJ).count == 2)

    let skinToneZWJ = "\u{1F469}\u{1F3FD}\u{200D}\u{1F680}"
    #expect(UnicodeSegmentation.graphemeClusterRanges(in: skinToneZWJ).count == 1)

    let family3 = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
    #expect(UnicodeSegmentation.graphemeClusterRanges(in: family3).count == 1)

    // Cleanup 1: U+061C (Arabic Letter Mark) is transparent to Arabic joining.
    #expect(ArabicShaping.joiningType(of: "\u{061C}") == .transparent)
    let withALM = Array("\u{0628}\u{061C}\u{0628}".unicodeScalars)
    #expect(ArabicShaping.computeJoiningForms(for: withALM) == [.initial, .none, .final])

    // Cleanup 3: Tatweel U+0640 is .common and U+064B...U+0655 are .inherited per UAX #24.
    #expect(UnicodeSegmentation.script(of: "\u{0640}") == .common)
    #expect(UnicodeSegmentation.script(of: "\u{064E}") == .inherited)
    let syriacTatweel = "\u{0710}\u{0640}\u{0712}"
    let syriacRuns = UnicodeSegmentation.splitScriptRuns(in: syriacTatweel)
    #expect(syriacRuns.count == 1 && syriacRuns[0].script == .syriac)
  }
}
