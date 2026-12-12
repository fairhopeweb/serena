import SerenaCore
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@Suite("SerenaText Review Regression Tests (Blockers 1-8)")
struct SerenaTextRegressionTests {
  // MARK: - Blocker 1: Closed SFNT Contours, Compound Budget, & Weight Inference

  @Test("Blocker 1: SFNT on-curve triangle & diamond contours stay closed with exact Windfoil fill")
  func sfntClosedOnCurveContoursAndCoverage() throws {
    var builder = SFNTTestBuilder()
    builder.familyName = "GeometryTTF"
    builder.styleName = "SemiBold"
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      // GID 1: 3-vertex triangle (all on-curve)
      .init(
        scalar: 0x54,  // 'T'
        advanceWidth: 600,
        lsb: 0,
        spec: .simple(contours: [
          [
            .init(x: 100, y: 100, onCurve: true),
            .init(x: 500, y: 100, onCurve: true),
            .init(x: 300, y: 600, onCurve: true),
          ]
        ])
      ),
      // GID 2: 4-vertex diamond (all on-curve)
      .init(
        scalar: 0x44,  // 'D'
        advanceWidth: 600,
        lsb: 0,
        spec: .simple(contours: [
          [
            .init(x: 300, y: 50, onCurve: true),
            .init(x: 550, y: 350, onCurve: true),
            .init(x: 300, y: 650, onCurve: true),
            .init(x: 50, y: 350, onCurve: true),
          ]
        ])
      ),
    ]
    let face = try SFNTParser.parse(builder.build())
    #expect(face.weight == .semiBold)

    let tri = try #require(face.outline(for: 1))
    #expect(tri.contours.count == 1 && tri.contours[0].count == 3)
    assertContourClosed(tri.contours[0])

    let dia = try #require(face.outline(for: 2))
    #expect(dia.contours.count == 1 && dia.contours[0].count == 4)
    assertContourClosed(dia.contours[0])

    var store = WindfoilOutlineStore()
    let compiledTri = OutlineCompiler.compileAndRegister(tri, into: &store)
    let compiledDia = OutlineCompiler.compileAndRegister(dia, into: &store)
    let scale: Float = 0.1
    #expect(
      store.coverage(
        recordIndex: compiledTri.recordIndex, local: SIMD2(30, 25), scale: scale, hw: 0.5, hx: 0.5
      ) > 0.99
    )
    #expect(
      store.coverage(
        recordIndex: compiledTri.recordIndex, local: SIMD2(5, 50), scale: scale, hw: 0.5, hx: 0.5
      ) < 0.01
    )
    #expect(
      store.coverage(
        recordIndex: compiledDia.recordIndex, local: SIMD2(30, 35), scale: scale, hw: 0.5, hx: 0.5
      ) > 0.99
    )
  }

  @Test("Blocker 1 polish: inferWeight matches ExtraBold/SemiBold/ExtraLight & compound DAG capped")
  func sfntWeightOrderingAndCompoundBudget() throws {
    for (styleName, expected): (String, FontWeight) in [
      ("SemiBold", .semiBold), ("ExtraBold", .extraBold), ("ExtraLight", .extraLight),
      ("Bold", .bold), ("Light", .light),
    ] {
      var b = SFNTTestBuilder()
      b.styleName = styleName
      b.glyphs = [.init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty)]
      let face = try SFNTParser.parse(b.build())
      #expect(face.weight == expected)
    }

    // Exponential 2-way DAG of depth 10 => 2^10 - 1 = 1023 components > 256 cap -> rejected safely!
    var dag = SFNTTestBuilder()
    dag.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(
        scalar: 0x41,
        advanceWidth: 500,
        lsb: 0,
        spec: .simple(contours: [
          [
            .init(x: 0, y: 0, onCurve: true),
            .init(x: 100, y: 0, onCurve: true),
            .init(x: 50, y: 100, onCurve: true),
          ]
        ])
      ),
    ]
    for level in 2...11 {
      let prev = UInt16(level - 1)
      dag.glyphs.append(
        .init(
          scalar: nil, advanceWidth: 500, lsb: 0,
          spec: .compound(components: [(prev, 0, 0, nil), (prev, 10, 0, nil)])
        )
      )
    }
    let dagFace = try SFNTParser.parse(dag.build())
    #expect(dagFace.outline(for: 11) == nil)
  }

  // MARK: - Blocker 2 & 3: NaN / Inf / Overflow Safety & Oversized Atlas Fallback

  @Test("Blocker 2 & 3: NaN/Inf coords, skew, scale, and oversized atlas glyphs never trap")
  func nanInfSafetyAndOversizedFallback() {
    let badOutline = GlyphOutline(
      glyphID: 1,
      contours: [
        [
          QuadraticSegment(p0: SIMD2(.nan, 0), p1: SIMD2(10, .infinity), p2: SIMD2(20, 30)),
          QuadraticSegment(p0: SIMD2(20, 30), p1: SIMD2(0, 10), p2: SIMD2(.nan, 0)),
        ]
      ],
      advanceWidth: 500
    )
    #expect(OutlineCompiler.compile(badOutline).isEmpty)
    let inter = BundledFonts.interRegular
    if let good = inter.outline(for: inter.glyphID(for: "A")) {
      #expect(OutlineCompiler.compile(good, skew: .nan).isEmpty)
      #expect(OutlineCompiler.compile(good, skew: .infinity).isEmpty)
    }

    var packed = WindfoilPackedStore()
    if let good = inter.outline(for: inter.glyphID(for: "O")) {
      let offset = packed.append(OutlineCompiler.compile(good))
      #expect(
        packed.coverage(recordOffset: offset, local: SIMD2(.nan, 0), scale: 1, hw: 0.5, hx: 0.5)
          == 0)
      #expect(
        packed.coverage(
          recordOffset: offset, local: SIMD2(0, 0), scale: .infinity, hw: 0.5, hx: 0.5) == 0)
      #expect(
        packed.coverage(recordOffset: offset, local: SIMD2(0, 0), scale: 1, hw: 0, hx: 0.5) == 0)
      #expect(
        packed.coverage(recordOffset: 999_999, local: SIMD2(0, 0), scale: 1, hw: 0.5, hx: 0.5) == 0)
    }

    // R8GlyphAtlas rejects non-finite and oversized glyphs safely; TextSystem falls back to Windfoil!
    var system = TextSystem(atlasPageSize: 64, atlasByteBudget: 2 * 64 * 64)
    let nanInstances = system.emitInstances(
      text: "A", style: TextStyle(fontSize: 20), origin: SIMD2(.nan, 0)
    )
    #expect(nanInstances.isEmpty)

    let hugeStyle = TextStyle(fontSize: 240, color: .white)
    let hugeInstances = system.emitInstances(text: "H", style: hugeStyle, mode: .atlasR8)
    #expect(hugeInstances.count == 1)
    #expect(hugeInstances[0].radii.w > 0.0)  // Fell back cleanly to Windfoil GPU outline!
  }

  // MARK: - Blocker 4: HarfBuzz Lifetime & Empty Text Safety

  @Test(
    "Blocker 4: HarfBuzzDynamicLoader handles empty text and valid TTF safely without aliasing UB")
  func harfBuzzEmptyAndValidTTF() {
    let loader = HarfBuzzDynamicLoader()
    var b = SFNTTestBuilder()
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 0x41, advanceWidth: 600, lsb: 0, spec: .empty),
    ]
    let ttf = b.build()
    if loader.isAvailable {
      #expect(loader.shape(text: "", fontBytes: ttf) == [])
      let shaped = loader.shape(text: "A", fontBytes: ttf)
      #expect(shaped != nil && shaped?.count == 1)
    } else {
      #expect(loader.shape(text: "", fontBytes: ttf) == nil)
    }
  }

  // MARK: - Blocker 5: CRLF Coalescing & Per-Line Wrapped RTL Reordering

  @Test("Blocker 5: CRLF coalesces to one break and RTL reverses per wrapped line (UAX #9 L2)")
  func crlfAndWrappedRTLOrdering() {
    var system = TextSystem()
    let crlfLayout = system.layout(text: "Line1\r\nLine2", style: TextStyle(fontSize: 16))
    #expect(crlfLayout.lines.count == 2)

    let doubleCRLF = system.layout(text: "A\r\n\r\nB", style: TextStyle(fontSize: 16))
    #expect(doubleCRLF.lines.count == 3)
    #expect(doubleCRLF.lines[1].glyphs.isEmpty)

    // Wrapped 2-line RTL: word 1 ("\u{05D0}\u{05D1}", bytes 0..4) stays on line 0 reversed [2, 0];
    // word 2 ("\u{05D2}\u{05D3}", bytes 5..9) stays on line 1 reversed [7, 5]!
    let rtlTwoWords = "\u{05D0}\u{05D1} \u{05D2}\u{05D3}"
    let monoStyle = TextStyle(fontFamily: "SerenaMono", fontSize: 20)
    // Each SerenaMono glyph at 20pt is 12px -> 2 glyphs = 24px, so maxWidth 30 wraps between words!
    let wrappedRTL = system.layout(text: rtlTwoWords, style: monoStyle, maxWidth: 30)
    #expect(wrappedRTL.baseDirection == .rtl)
    #expect(wrappedRTL.lines.count == 2)
    #expect(wrappedRTL.lines[0].glyphs.map(\.cluster) == [2, 0])
    #expect(wrappedRTL.lines[1].glyphs.map(\.cluster) == [7, 5])

    // Mixed RTL paragraph: logical [RTL("\u{05D0}\u{05D1}"), LTR("AB"), RTL("\u{05D2}\u{05D3}")]
    // visually puts logically-last RTL on left, "AB" L-to-R in center, logically-first RTL on right.
    let mixed = "\u{05D0}\u{05D1}AB\u{05D2}\u{05D3}"
    let mixedLayout = system.layout(text: mixed, style: monoStyle)
    #expect(mixedLayout.lines.count == 1)
    #expect(mixedLayout.lines[0].glyphs.map(\.cluster) == [8, 6, 4, 5, 2, 0])
  }

  // MARK: - Blocker 6 & 7: registerFont Invalidation, maxLines == 0, & Multi-Byte UTF-8 byteRange

  @Test(
    "Blocker 6 & 7: registerFont invalidates cache, maxLines == 0 truncates, UTF-8 byteRange exact")
  func cacheInvalidationMaxLinesZeroAndUTF8Range() throws {
    var system = TextSystem()
    let style = TextStyle(fontFamily: "SerenaSans", fontSize: 20)
    let before = system.measure(text: "A", style: style)

    // Register a custom font with same family name "SerenaSans" and much wider 'A' (950 vs 580).
    var custom = SFNTTestBuilder()
    custom.familyName = "SerenaSans"
    custom.styleName = "Regular"
    custom.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 0x41, advanceWidth: 950, lsb: 0, spec: .empty),
    ]
    system.registerFont(try SFNTParser.parse(custom.build()))
    let after = system.measure(text: "A", style: style)
    #expect(after.x > before.x + 5.0)
    #expect(abs(after.x - 19.0) < 0.01)

    // maxLines == 0 vs maxLines == nil never collide in WrapCacheKey!
    let unlimited = system.layout(text: "Hello", style: TextStyle(fontSize: 16, maxLines: nil))
    let zeroLines = system.layout(text: "Hello", style: TextStyle(fontSize: 16, maxLines: 0))
    let zeroEmpty = system.layout(text: "", style: TextStyle(fontSize: 16, maxLines: 0))
    #expect(unlimited.lines.count == 1 && !unlimited.wasTruncated)
    #expect(zeroLines.lines.isEmpty && zeroLines.wasTruncated && zeroLines.height == 0)
    #expect(zeroEmpty.lines.isEmpty && !zeroEmpty.wasTruncated)

    // Multi-byte UTF-8 byteRange covers full codepoint width (Hebrew 4×2=8 bytes; emoji 4+1=5 bytes).
    let hebrew = "\u{05E9}\u{05DC}\u{05D5}\u{05DD}"
    let hebrewLayout = system.layout(text: hebrew, style: TextStyle(fontSize: 16))
    #expect(hebrewLayout.lines[0].byteRange == 0..<hebrew.utf8.count)

    let emojiText = "\u{1F600}A"
    let emojiLayout = system.layout(text: emojiText, style: TextStyle(fontSize: 16))
    #expect(emojiLayout.lines[0].byteRange == 0..<emojiText.utf8.count)
  }

  // MARK: - Blocker 8: OutlineIndexMode Parity & FontMetrics/Justifier Finiteness

  @Test(
    "Blocker 8: OutlineIndexMode supports both SerenaRef and packed WGSL offsets with pixel parity")
  func outlineIndexModeAndMetricsFiniteness() {
    var system = TextSystem()
    let style = TextStyle(fontSize: 28, color: .white)
    let refInsts = system.emitInstances(
      text: "OK", style: style, origin: SIMD2(8, 8), mode: .windfoilOutline,
      outlineIndexMode: .referenceStoreIndex
    )
    let wgslInsts = system.emitInstances(
      text: "OK", style: style, origin: SIMD2(8, 8), mode: .windfoilOutline,
      outlineIndexMode: .packedTexelOffset
    )
    #expect(refInsts.count == 2 && wgslInsts.count == 2)
    #expect(refInsts[0].border.x == 0.0)  // 0-based WindfoilOutlineStore record index
    #expect(wgslInsts[0].border.x >= 1.0)  // 1-based packed texel offset (texel 0 = sentinel)

    let globals = GlobalsUniform(viewport: SIMD2(96, 64))
    var refBackend = SerenaRefBackend(width: 96, height: 64, clearColor: Color.black.simd)
    system.installResources(into: &refBackend)
    refBackend.submit(globals: globals, instances: refInsts.span)

    var packedBackend = SerenaRefBackend(width: 96, height: 64, clearColor: Color.black.simd)
    packedBackend.outlineEvaluator = system.makePackedOutlineEvaluator()
    packedBackend.submit(globals: globals, instances: wgslInsts.span)

    var maxDelta = 0
    for y in 0..<64 {
      for x in 0..<96 {
        let a = Int(refBackend.framebuffer.pixel(x: x, y: y).r)
        let b = Int(packedBackend.framebuffer.pixel(x: x, y: y).r)
        maxDelta = max(maxDelta, abs(a - b))
      }
    }
    #expect(maxDelta <= 1)

    // Non-finite FontMetrics and Justifier inputs stay finite.
    let safeMetrics = FontMetrics(unitsPerEm: 1_000, ascender: .nan, descender: .infinity)
    #expect(safeMetrics.lineHeight(forFontSize: .nan, multiple: .infinity) == 0.0)
    let nanWords = [JustifyWord(width: .nan, spaceAfter: .infinity)]
    let res = KnuthPlassJustifier.solve(
      words: nanWords, lineWidth: .nan, options: JustifyOptions(stretchRatio: .nan)
    )
    #expect(!res.lines.isEmpty && res.totalDemerits.isFinite)
  }

  private func assertContourClosed(_ contour: [QuadraticSegment]) {
    #expect(!contour.isEmpty)
    for i in 0..<contour.count {
      let next = contour[(i + 1) % contour.count]
      #expect(contour[i].p2 == next.p0)
    }
  }
}
