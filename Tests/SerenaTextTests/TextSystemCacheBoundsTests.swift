import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaText

@Suite("TextSystem Cache Bounds: Resolved Variable Fonts & Compiled Outlines")
struct TextSystemCacheBoundsTests {
  private static func buildVariableFont(family: String = "BoundVar") -> [UInt8] {
    var builder = SFNTTestBuilder()
    builder.familyName = family
    builder.styleName = "Regular"
    let rectPts: [SFNTTestBuilder.ContourPoint] = [
      .init(x: 0, y: 0, onCurve: true),
      .init(x: 400, y: 0, onCurve: true),
      .init(x: 400, y: 600, onCurve: true),
      .init(x: 0, y: 600, onCurve: true),
    ]
    var glyphs: [SFNTTestBuilder.GlyphEntry] = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty)
    ]
    for code in UInt32(0x41)...UInt32(0x5A) {
      glyphs.append(
        .init(scalar: code, advanceWidth: 500, lsb: 0, spec: .simple(contours: [rectPts]))
      )
    }
    builder.glyphs = glyphs

    var fvar: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &fvar)
    SFNTFormatTestFixtures.appendU16(0, to: &fvar)
    SFNTFormatTestFixtures.appendU16(16, to: &fvar)
    SFNTFormatTestFixtures.appendU16(2, to: &fvar)
    SFNTFormatTestFixtures.appendU16(1, to: &fvar)
    SFNTFormatTestFixtures.appendU16(20, to: &fvar)
    SFNTFormatTestFixtures.appendU16(0, to: &fvar)
    SFNTFormatTestFixtures.appendU16(8, to: &fvar)
    SFNTFormatTestFixtures.appendTag("wght", to: &fvar)
    SFNTFormatTestFixtures.appendFixed(100, to: &fvar)
    SFNTFormatTestFixtures.appendFixed(400, to: &fvar)
    SFNTFormatTestFixtures.appendFixed(900, to: &fvar)
    SFNTFormatTestFixtures.appendU16(0, to: &fvar)
    SFNTFormatTestFixtures.appendU16(256, to: &fvar)

    builder.extraTables = [("fvar", fvar)]
    return builder.build()
  }

  private static func buildVariableFontWithHVAR(family: String = "BoundVarHVAR") -> [UInt8] {
    var builder = SFNTTestBuilder()
    builder.familyName = family
    builder.styleName = "Regular"
    let rectPts: [SFNTTestBuilder.ContourPoint] = [
      .init(x: 0, y: 0, onCurve: true),
      .init(x: 400, y: 0, onCurve: true),
      .init(x: 400, y: 600, onCurve: true),
      .init(x: 0, y: 600, onCurve: true),
    ]
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 0x41, advanceWidth: 500, lsb: 0, spec: .simple(contours: [rectPts])),
    ]

    var fvar: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &fvar)
    SFNTFormatTestFixtures.appendU16(0, to: &fvar)
    SFNTFormatTestFixtures.appendU16(16, to: &fvar)
    SFNTFormatTestFixtures.appendU16(2, to: &fvar)
    SFNTFormatTestFixtures.appendU16(1, to: &fvar)
    SFNTFormatTestFixtures.appendU16(20, to: &fvar)
    SFNTFormatTestFixtures.appendU16(0, to: &fvar)
    SFNTFormatTestFixtures.appendU16(8, to: &fvar)
    SFNTFormatTestFixtures.appendTag("wght", to: &fvar)
    SFNTFormatTestFixtures.appendFixed(100, to: &fvar)
    SFNTFormatTestFixtures.appendFixed(400, to: &fvar)
    SFNTFormatTestFixtures.appendFixed(900, to: &fvar)
    SFNTFormatTestFixtures.appendU16(0, to: &fvar)
    SFNTFormatTestFixtures.appendU16(256, to: &fvar)

    var ivs: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &ivs)
    SFNTFormatTestFixtures.appendU32(12, to: &ivs)
    SFNTFormatTestFixtures.appendU16(1, to: &ivs)
    SFNTFormatTestFixtures.appendU32(22, to: &ivs)
    // Region list at +12 (10 bytes): axisCount=1, regionCount=1, wght=(0, 1, 1)
    SFNTFormatTestFixtures.appendU16(1, to: &ivs)
    SFNTFormatTestFixtures.appendU16(1, to: &ivs)
    SFNTFormatTestFixtures.appendF2Dot14(0.0, to: &ivs)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &ivs)
    SFNTFormatTestFixtures.appendF2Dot14(1.0, to: &ivs)
    // ItemVariationData at +22: 2 items (gid0=0, gid1=+160)
    SFNTFormatTestFixtures.appendU16(2, to: &ivs)
    SFNTFormatTestFixtures.appendU16(1, to: &ivs)
    SFNTFormatTestFixtures.appendU16(1, to: &ivs)
    SFNTFormatTestFixtures.appendU16(0, to: &ivs)
    SFNTFormatTestFixtures.appendI16(0, to: &ivs)
    SFNTFormatTestFixtures.appendI16(160, to: &ivs)

    let map: [UInt8] = [0, 0x03, 0, 2, 0, 1]
    let storeOff = 20
    let mapOff = storeOff + ivs.count
    var hvar: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &hvar)
    SFNTFormatTestFixtures.appendU16(0, to: &hvar)
    SFNTFormatTestFixtures.appendU32(UInt32(storeOff), to: &hvar)
    SFNTFormatTestFixtures.appendU32(UInt32(mapOff), to: &hvar)
    SFNTFormatTestFixtures.appendU32(0, to: &hvar)
    SFNTFormatTestFixtures.appendU32(0, to: &hvar)
    hvar.append(contentsOf: ivs)
    hvar.append(contentsOf: map)

    builder.extraTables = [("fvar", fvar), ("HVAR", hvar)]
    return builder.build()
  }

  private struct ColorAndOutlineFace: FontFace {
    let faceID: UInt64 = 0x5E4E_C010_0001
    let familyName: String = "ColorMixFace"
    let styleName: String = "Regular"
    let weight: FontWeight = .regular
    let fontStyle: FontStyle = .normal
    let glyphCount: Int = 28
    let metrics = FontMetrics(
      unitsPerEm: 1_000, ascender: 800, descender: -200, lineGap: 0,
      xHeight: 500, capHeight: 700, underlinePosition: -100, underlineThickness: 50
    )
    var hasColorGlyphs: Bool { true }

    func glyphID(for scalar: Unicode.Scalar) -> UInt32 {
      if scalar == "!" { return 1 }
      if scalar.value >= 0x41 && scalar.value <= 0x5A { return scalar.value - 0x41 + 2 }
      return 0
    }

    func advanceWidth(for glyphID: UInt32) -> Float { glyphID == 0 ? 0 : 500 }
    func leftSideBearing(for glyphID: UInt32) -> Float { 0 }
    func kerning(left: UInt32, right: UInt32) -> Float { 0 }

    func outline(for glyphID: UInt32) -> GlyphOutline? {
      guard glyphID >= 2 else { return nil }
      let p0 = SIMD2<Float>(0, 0)
      let p1 = SIMD2<Float>(400, 0)
      let p2 = SIMD2<Float>(400, 600)
      let p3 = SIMD2<Float>(0, 600)
      let segs: [QuadraticSegment] = [
        QuadraticSegment(p0: p0, p1: (p0 + p1) * 0.5, p2: p1),
        QuadraticSegment(p0: p1, p1: (p1 + p2) * 0.5, p2: p2),
        QuadraticSegment(p0: p2, p1: (p2 + p3) * 0.5, p2: p3),
        QuadraticSegment(p0: p3, p1: (p3 + p0) * 0.5, p2: p0),
      ]
      return GlyphOutline(
        glyphID: glyphID,
        contours: [segs],
        advanceWidth: 500,
        leftSideBearing: 0,
        bounds: OutlineBounds(minX: 0, minY: 0, maxX: 400, maxY: 600)
      )
    }

    func colorGlyph(
      for glyphID: UInt32,
      pixelSize: Float,
      foregroundColor: Color
    ) -> ColorGlyphBitmap? {
      guard glyphID == 1 else { return nil }
      return ColorGlyphBitmap(
        framebuffer: RGBA8Framebuffer(
          width: 2, height: 2, bytes: [UInt8](repeating: 255, count: 16)
        ),
        bearingX: 0,
        bearingY: pixelSize * 0.8,
        displayWidth: pixelSize * 0.6,
        displayHeight: pixelSize * 0.8,
        cacheKey: 1
      )
    }
  }

  @Test("Sweeping 500 variable-font sizes and axis coords bounds resolvedFontsCache and facesByID")
  func variableFontSweepStaysStrictlyBounded() throws {
    let baseFace = try SFNTParser.parse(Self.buildVariableFont())
    let fallbackFace = try SFNTParser.parse(Self.buildVariableFont(family: "BoundFallback"))
    let budget = TextCacheBudget(maxResolvedFontEntries: 64)
    var system = TextSystem(useBundledFonts: false, cacheBudget: budget)
    system.registerFont(baseFace)
    system.registerFallbackFont(fallbackFace)

    let registeredCount = system.registeredFaceIDs.count
    let registeredIDs = system.registeredFaceIDs
    #expect(registeredIDs.contains(baseFace.faceID))
    #expect(registeredIDs.contains(fallbackFace.faceID))

    var distinctResolvedIDs: Set<UInt64> = []
    for step in 0..<500 {
      let weightValue = Float(101 + step)
      let fontSize = Float(10.0 + Float(step) * 0.25)
      let style = TextStyle(
        fontFamily: "BoundVar",
        fontSize: fontSize,
        variationCoords: [FontVariationCoord(tag: .weight, value: weightValue)]
      )
      let face = system.resolveFontCached(for: style)
      distinctResolvedIDs.insert(face.faceID)
      _ = system.shape(text: "A", style: style)

      #expect(system.resolvedFontCacheCount <= budget.maxResolvedFontEntries)
      #expect(system.facesByID.count <= registeredCount + budget.maxResolvedFontEntries)
    }

    #expect(distinctResolvedIDs.count >= 400)
    #expect(system.resolvedFontCacheCount == budget.maxResolvedFontEntries)
    #expect(system.facesByID.count <= registeredCount + budget.maxResolvedFontEntries)

    // Base registered faces (embedded, primary variable face, and fallback) are never evicted.
    for id in registeredIDs {
      #expect(system.fontFace(forID: id) != nil)
    }

    // Re-resolving and emitting a previously evicted coordinate succeeds cleanly.
    let earlyStyle = TextStyle(
      fontFamily: "BoundVar",
      fontSize: 10.0,
      variationCoords: [FontVariationCoord(tag: .weight, value: 101)]
    )
    let emitted = system.emitInstances(text: "AB", style: earlyStyle, mode: .windfoilOutline)
    #expect(emitted.count == 2)
  }

  @Test("Compiling outlines beyond maxCompiledOutlines resets stores cleanly and bumps generation")
  func compiledOutlinesResetAndBumpGeneration() throws {
    let baseFace = try SFNTParser.parse(Self.buildVariableFont())
    let budget = TextCacheBudget(maxCompiledOutlines: 8)
    var system = TextSystem(useBundledFonts: false, cacheBudget: budget)
    system.registerFont(baseFace)

    #expect(system.outlineStoreGeneration == 0)
    let style = TextStyle(fontFamily: "BoundVar", fontSize: 20)

    // Emit 26 distinct glyphs ('A'...'Z') one at a time -> exceeds cap (8) multiple times.
    var lastInstances: [GPUInstance] = []
    for scalarValue in UInt32(0x41)...UInt32(0x5A) {
      let ch = String(UnicodeScalar(scalarValue)!)
      lastInstances = system.emitInstances(
        text: ch,
        style: style,
        mode: .windfoilOutline,
        outlineIndexMode: .referenceStoreIndex
      )
      #expect(lastInstances.count == 1)
      #expect(system.compiledOutlineCount <= budget.maxCompiledOutlines)
      #expect(system.outlineStore.records.count <= budget.maxCompiledOutlines)
      let recIdx = Int(lastInstances[0].border.x)
      #expect(recIdx >= 0 && recIdx < system.outlineStore.records.count)
    }

    #expect(system.outlineStoreGeneration >= 3)

    // Mid-layout reset: emitting a 6-glyph word when 5 entries are cached must retry cleanly
    // so every emitted instance references a valid in-bounds record in the post-reset store.
    let beforeGen = system.outlineStoreGeneration
    let word = "ABCDEF"
    let packedInstances = system.emitInstances(
      text: word,
      style: style,
      mode: .windfoilOutline,
      outlineIndexMode: .packedTexelOffset
    )
    #expect(packedInstances.count == word.count)
    #expect(system.outlineStoreGeneration >= beforeGen)
    #expect(system.compiledOutlineCount <= budget.maxCompiledOutlines)
    #expect(system.outlineStore.records.count <= budget.maxCompiledOutlines)
    let evaluator = system.makePackedOutlineEvaluator()
    for inst in packedInstances {
      let offset = UInt32(inst.border.x)
      #expect(Int(offset) < system.packedOutlineStore.texels.count)
      let center = SIMD2(inst.rect.x + inst.rect.z * 0.5, inst.rect.y + inst.rect.w * 0.5)
      let cov = evaluator(inst, center)
      #expect(cov.isFinite)
    }
  }

  @Test("Single layout exceeding maxCompiledOutlines resets once and invokes colorGlyphSink once")
  func singleLayoutOverflowAndSingleColorSinkInvocation() {
    let budget = TextCacheBudget(maxCompiledOutlines: 6)
    var system = TextSystem(useBundledFonts: false, cacheBudget: budget)
    system.registerFont(ColorAndOutlineFace())

    let style = TextStyle(fontFamily: "ColorMixFace", fontSize: 20)
    // Prime 4 entries so the upcoming single layout triggers a mid-layout reset.
    _ = system.emitInstances(text: "WXYZ", style: style, mode: .windfoilOutline)
    let genBefore = system.outlineStoreGeneration

    var colorSinkCalls = 0
    let text = "!ABCDEFGHIJ"
    let instances = system.emitInstances(
      text: text,
      style: style,
      mode: .windfoilOutline,
      outlineIndexMode: .referenceStoreIndex,
      colorGlyphSink: { placement in
        colorSinkCalls += 1
        return GPUInstance.roundedRect(rect: placement.rect, fill: .red)
      }
    )

    // Exactly one reset during the single layout (never a second reset mixing generations).
    #expect(system.outlineStoreGeneration == genBefore + 1)
    #expect(colorSinkCalls == 1)
    #expect(instances.count == 11)

    let outlineInstances = instances.dropFirst()
    var seenRecordIDs: Set<Int> = []
    for inst in outlineInstances {
      let recIdx = Int(inst.border.x)
      #expect(recIdx >= 0 && recIdx < system.outlineStore.records.count)
      seenRecordIDs.insert(recIdx)
    }
    #expect(seenRecordIDs.count == 10)

    // Subsequent layout compacts back within budget on the next generation.
    let nextInstances = system.emitInstances(text: "K", style: style, mode: .windfoilOutline)
    #expect(nextInstances.count == 1)
    #expect(system.outlineStoreGeneration == genBefore + 2)
    #expect(system.outlineStore.records.count == 1)
  }

  @Test("Transient face eviction invalidates shape/layout caches so multi-span faces stay exact")
  func transientFaceEvictionInvalidatesShapeAndLayoutCaches() throws {
    let varFace = try SFNTParser.parse(Self.buildVariableFontWithHVAR())
    let budget = TextCacheBudget(maxResolvedFontEntries: 8)
    var system = TextSystem(useBundledFonts: false, cacheBudget: budget)
    system.registerFont(varFace)

    let regStyle = TextStyle(fontFamily: "BoundVarHVAR", fontSize: 20, weight: .regular)
    let span = TextSpan(range: 1..<2, weight: .black)

    let initialLayout = system.layout(text: "AA", spans: [span], style: regStyle)
    let initialGlyphs = initialLayout.lines[0].glyphs
    #expect(initialGlyphs.count == 2)
    let blackFaceID = initialGlyphs[1].faceID
    #expect(blackFaceID != initialGlyphs[0].faceID)
    #expect(initialGlyphs[1].advance > initialGlyphs[0].advance)
    #expect(system.fontFace(forID: blackFaceID) != nil)

    // Sweep > maxResolvedFontEntries intervening variable-font coordinates to evict blackFaceID.
    for step in 0..<24 {
      let style = TextStyle(
        fontFamily: "BoundVarHVAR",
        fontSize: 20,
        variationCoords: [FontVariationCoord(tag: .weight, value: Float(120 + step * 10))]
      )
      _ = system.resolveFontCached(for: style)
    }
    #expect(system.fontFace(forID: blackFaceID) == nil)
    #expect(system.stats.shapeEntries == 0)
    #expect(system.stats.layoutEntries == 0)

    // Re-laying out & emitting must re-instantiate the exact .black face, not fall back to regular.
    let refreshedLayout = system.layout(text: "AA", spans: [span], style: regStyle)
    let refreshedGlyphs = refreshedLayout.lines[0].glyphs
    #expect(refreshedGlyphs.count == 2)
    #expect(refreshedGlyphs[1].faceID == blackFaceID)
    #expect(system.fontFace(forID: blackFaceID) != nil)
    #expect(refreshedGlyphs[1].advance == initialGlyphs[1].advance)
    #expect(refreshedGlyphs[1].advance > refreshedGlyphs[0].advance)

    let emitted = system.emitInstances(
      for: refreshedLayout, style: regStyle, mode: .windfoilOutline
    )
    #expect(emitted.count == 2)
    #expect(emitted[1].rect.x > emitted[0].rect.x)
  }
}
