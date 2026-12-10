import SerenaCore
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@Suite("SerenaText Pipeline: HarfBuzz, BiDi, Knuth-Plass, Cache & End-to-End Render")
struct SerenaTextPipelineTests {
  // MARK: - HarfBuzz Dynamic Prober

  @Test("HarfBuzzDynamicLoader probes cleanly without link-time failure and falls back gracefully")
  func harfBuzzDynamicProbing() {
    let missingLoader = HarfBuzzDynamicLoader(candidatePaths: ["/nonexistent/libharfbuzz.so.999"])
    #expect(!missingLoader.isAvailable)
    #expect(missingLoader.probeResult.loadedPath == nil)
    #expect(missingLoader.shape(text: "Hello", fontBytes: [1, 2, 3]) == nil)

    // System probe never crashes regardless of whether libharfbuzz is installed on the host.
    let systemLoader = HarfBuzzDynamicLoader()
    if systemLoader.isAvailable {
      #expect(systemLoader.probeResult.loadedPath != nil)
      #expect(systemLoader.probeResult.version != nil)
    } else {
      #expect(systemLoader.probeResult.loadedPath == nil)
    }
  }

  // MARK: - BiDi Direction, RTL Reversal, & UAX #14 Line Breaks

  @Test("TextShaper detects UAX #9 BiDi direction, reverses RTL runs, and finds UAX #14 breaks")
  func shaperBiDiAndLineBreaks() {
    // First-strong LTR vs RTL (ignoring leading neutrals/digits and directional isolates).
    #expect(TextShaper.detectBaseDirection("123 Hello") == .ltr)
    #expect(TextShaper.detectBaseDirection("123 \u{05E9}\u{05DC}\u{05D5}\u{05DD}") == .rtl)
    #expect(TextShaper.detectBaseDirection("\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}") == .rtl)
    // U+2066 (LRI) ... U+2069 (PDI) isolates LTR prefix so strong RTL outside isolate wins!
    let isolated = "\u{2066}Hello\u{2069} \u{05D0}\u{05D1}"
    #expect(TextShaper.detectBaseDirection(isolated) == .rtl)

    // ShapedRun preserves logical order; per-line visual RTL reversal runs during layout wrapping!
    let hebrew = "\u{05D0}\u{05D1}\u{05D2}"
    let shapedRTL = TextShaper.shape(
      text: hebrew, style: TextStyle(fontSize: 16), face: EmbeddedVectorFont.sansRegular
    )
    #expect(shapedRTL.baseDirection == .rtl)
    #expect(shapedRTL.runs.count == 1)
    #expect(shapedRTL.runs[0].direction == .rtl)
    #expect(shapedRTL.runs[0].glyphs.map(\.cluster) == [0, 2, 4])

    var layoutSystem = TextSystem()
    let laidOutRTL = layoutSystem.layout(text: hebrew, style: TextStyle(fontSize: 16))
    #expect(laidOutRTL.lines.count == 1)
    #expect(laidOutRTL.lines[0].glyphs.map(\.cluster) == [4, 2, 0])

    // Embedded strong LTR Latin inside an RTL paragraph stays LTR within its own run.
    let mixed = "\u{05D0} ABC"
    let shapedMixed = TextShaper.shape(
      text: mixed, style: TextStyle(fontSize: 16), face: EmbeddedVectorFont.sansRegular
    )
    #expect(shapedMixed.baseDirection == .rtl)
    #expect(shapedMixed.runs.count == 2)
    #expect(shapedMixed.runs[0].direction == .rtl)
    #expect(shapedMixed.runs[1].direction == .ltr)

    // UAX #14 line-break opportunities: spaces, hyphens, mandatory newlines, NBSP glue, CJK.
    let sample = "alpha-beta gamma\u{00A0}delta\nnext"
    let breaks = TextShaper.findBreakOpportunities(in: sample)
    let offsets = breaks.map(\.byteOffset)
    #expect(offsets.contains(6))  // after "alpha-"
    #expect(offsets.contains(11))  // after "beta "
    // NBSP between "gamma" and "delta" MUST NOT produce a break opportunity!
    #expect(!offsets.contains(16) && !offsets.contains(18))
    #expect(breaks.contains { $0.mandatory })
  }

  // MARK: - Knuth-Plass Optimal Paragraph Breaking

  @Test("KnuthPlassJustifier minimizes raggedness compared to greedy and supports flush justify")
  func knuthPlassBeatsGreedyAndJustifies() {
    // Classic unbalanced paragraph ("aaa bb cc ddddd eeeee" at measure 90):
    // Greedy packs line 1 (90) and leaves line 2 stranded at 50 (raggedness 1600),
    // while Knuth-Plass balances 60 / 80 / 50 (raggedness 1000 < 1600).
    let wordWidths: [Double] = [30, 20, 20, 50, 50]
    let space: Double = 10.0
    let words = wordWidths.enumerated().map { idx, w in
      JustifyWord(width: w, spaceAfter: idx + 1 < wordWidths.count ? space : 0.0)
    }
    let lineWidth = 90.0

    let greedy = KnuthPlassJustifier.greedySolve(words: words, lineWidth: lineWidth)
    let optimalRagged = KnuthPlassJustifier.solve(
      words: words, lineWidth: lineWidth, options: JustifyOptions(justify: false)
    )
    #expect(!optimalRagged.usedFallback)
    let greedyRaggedness = KnuthPlassJustifier.raggednessScore(
      lines: greedy.lines, lineWidth: lineWidth
    )
    let optimalRaggedness = KnuthPlassJustifier.raggednessScore(
      lines: optimalRagged.lines, lineWidth: lineWidth
    )
    #expect(optimalRaggedness < greedyRaggedness)

    // Flush justification: every non-last multi-word line hits exact target width.
    let flushWords = [45.0, 50.0, 40.0, 55.0, 48.0, 42.0, 52.0, 38.0].enumerated().map { i, w in
      JustifyWord(width: w, spaceAfter: i < 7 ? 10.0 : 0.0)
    }
    let justified = KnuthPlassJustifier.solve(
      words: flushWords, lineWidth: 160.0, options: JustifyOptions(justify: true)
    )
    #expect(!justified.usedFallback)
    #expect(justified.lines.count >= 2)
    for line in justified.lines where !line.isLastLine && line.gapCount > 0 {
      #expect(abs(line.renderedWidth - 160.0) < 1e-4)
    }

    // Degenerate invalid measure falls back gracefully without NaN/crash.
    let fallback = KnuthPlassJustifier.solve(words: words, lineWidth: 0.0)
    #expect(fallback.usedFallback && !fallback.lines.isEmpty)
  }

  // MARK: - TextSystem Two-Tier Cache, Eviction, Elision, & LeafMeasure

  @Test("TextSystem two-tier cache re-wraps on width resize without re-shaping and enforces budget")
  func twoTierCacheAndEviction() {
    var system = TextSystem(
      cacheBudget: TextCacheBudget(
        maxShapeEntries: 4, maxShapeBytes: 64_000, maxLayoutEntries: 6, maxLayoutBytes: 64_000
      )
    )
    let paragraph = "Serena renders crisp resolution-independent text with zero legacy frameworks."
    let style = TextStyle(fontSize: 16, alignment: .leading)

    // First layout at width 320 -> 1 shape miss, 1 layout miss.
    let wide = system.layout(text: paragraph, style: style, maxWidth: 320)
    #expect(system.stats.shapeMisses == 1 && system.stats.shapeHits == 0)
    #expect(system.stats.layoutMisses == 1 && system.stats.layoutHits == 0)

    // Exact repeat at width 320 -> tier-2 layout hit (no shape lookup needed!).
    let wideAgain = system.layout(text: paragraph, style: style, maxWidth: 320)
    #expect(wideAgain == wide)
    #expect(system.stats.layoutHits == 1 && system.stats.shapeMisses == 1)

    // Resize window to width 180 -> tier-2 layout miss, BUT tier-1 SHAPE CACHE HIT (zero re-shape)!
    let narrow = system.layout(text: paragraph, style: style, maxWidth: 180)
    #expect(narrow.lines.count > wide.lines.count)
    #expect(system.stats.shapeMisses == 1 && system.stats.shapeHits == 1)
    #expect(system.stats.layoutMisses == 2)

    // Resize again to width 140 -> another tier-1 shape cache hit!
    let narrower = system.layout(text: paragraph, style: style, maxWidth: 140)
    #expect(narrower.lines.count >= narrow.lines.count)
    #expect(system.stats.shapeMisses == 1 && system.stats.shapeHits == 2)

    // Push past maxShapeEntries / maxLayoutEntries to verify bounded LRU eviction.
    for idx in 0..<12 {
      _ = system.layout(text: "Distinct cache entry number \(idx)", style: style, maxWidth: 200)
    }
    #expect(system.stats.shapeEntries <= 4)
    #expect(system.stats.layoutEntries <= 6)
    #expect(system.stats.evictions > 0)
  }

  @Test("TextSystem maxLines ellipsis truncation, rich spans, and LeafMeasure-compatible measure")
  func elisionRichSpansAndLeafMeasure() {
    var system = TextSystem()
    let text = "The quick brown fox jumps over the lazy dog near the quiet river."
    let style = TextStyle(fontSize: 16, maxLines: 2)

    let full = system.layout(text: text, style: TextStyle(fontSize: 16), maxWidth: 160)
    let elided = system.layout(text: text, style: style, maxWidth: 160)
    #expect(full.lines.count > 2)
    #expect(elided.lines.count == 2)
    #expect(elided.wasTruncated)
    #expect(elided.lines[1].wasTruncated)

    // Last glyph on truncated line is U+2026 "…" and line fits within maxWidth.
    let ellipsisGID = system.resolveFont(for: style).glyphID(for: "\u{2026}")
    #expect(ellipsisGID != 0)
    #expect(elided.lines[1].glyphs.last?.glyphID == ellipsisGID)
    #expect(elided.lines[1].width <= 160.1)

    // LeafMeasure-style closure signature: (UInt32, Float?, Float?) -> SIMD2<Float>.
    let measureClosure: (UInt32, Float?, Float?) -> SIMD2<Float> = { _, availW, _ in
      system.measure(text: text, style: TextStyle(fontSize: 16), maxWidth: availW)
    }
    let unconstrained = measureClosure(0, nil, nil)
    let constrained = measureClosure(0, 180, nil)
    #expect(unconstrained.x > constrained.x)
    #expect(constrained.y > unconstrained.y)
    #expect(constrained.x <= 180.1)
  }

  // MARK: - End-to-End Text Rendering via SerenaRefBackend to PNG

  @Test("End-to-end text renders cleanly in R8 atlas and Windfoil outline modes to valid PNG")
  func endToEndRenderToPNG() throws {
    var system = TextSystem()
    let text = "Hello Serena!\nPhase 2 Text"
    let accent = Color.srgb(red: 0.2, green: 0.6, blue: 1.0, alpha: 1.0)
    let spans = [
      TextSpan(range: 6..<12, color: accent, underline: true),
      TextSpan(range: 14..<21, strikethrough: true),
    ]
    let style = TextStyle(fontSize: 22, color: .white, alignment: .leading)

    // 1. Render via R8 Glyph Atlas mode.
    let r8Instances = system.emitInstances(
      text: text, spans: spans, style: style, origin: SIMD2(12, 12), maxWidth: 220, mode: .atlasR8
    )
    #expect(!r8Instances.isEmpty)

    var r8Backend = SerenaRefBackend(width: 240, height: 96, clearColor: Color.black.simd)
    system.installResources(into: &r8Backend)
    let globals = GlobalsUniform(viewport: SIMD2(240, 96))
    r8Backend.submit(globals: globals, instances: r8Instances.span)

    // 2. Render identical text via Windfoil GPU Outline mode.
    let outlineInstances = system.emitInstances(
      text: text, spans: spans, style: style, origin: SIMD2(12, 12), maxWidth: 220,
      mode: .windfoilOutline
    )
    #expect(!outlineInstances.isEmpty)

    var outlineBackend = SerenaRefBackend(width: 240, height: 96, clearColor: Color.black.simd)
    system.installResources(into: &outlineBackend)
    outlineBackend.submit(globals: globals, instances: outlineInstances.span)

    // Both modes produce rich non-black legible text pixels and accent-colored span pixels!
    var r8Lit = 0
    var outlineLit = 0
    var accentLit = 0
    for y in 0..<96 {
      for x in 0..<240 {
        let p1 = r8Backend.framebuffer.pixel(x: x, y: y)
        let p2 = outlineBackend.framebuffer.pixel(x: x, y: y)
        if p1.r > 20 || p1.g > 20 || p1.b > 20 { r8Lit += 1 }
        if p2.r > 20 || p2.g > 20 || p2.b > 20 { outlineLit += 1 }
        if p1.b > 180 && p1.r < 120 { accentLit += 1 }
      }
    }
    #expect(r8Lit > 250)
    #expect(outlineLit > 250)
    #expect(accentLit > 40)

    // Encode both framebuffers to PNG and validate CRC, IHDR, zlib/DEFLATE, Adler32, and decode!
    let r8PNG = PNGCodec.encode(r8Backend.framebuffer)
    let r8Meta = try PNGCodec.validate(r8PNG)
    #expect(r8Meta.width == 240 && r8Meta.height == 96)
    let decodedR8 = try PNGCodec.decode(r8PNG)
    #expect(decodedR8 == r8Backend.framebuffer)

    let outlinePNG = PNGCodec.encode(outlineBackend.framebuffer)
    let outlineMeta = try PNGCodec.validate(outlinePNG)
    #expect(outlineMeta.width == 240 && outlineMeta.height == 96)
  }

  @Test("R8 atlas and Windfoil outline modes match pixel-for-pixel at integer pen coordinates")
  func r8AtlasMatchesWindfoilOutlineParity() {
    var system = TextSystem(fontSmoothingMode: .none)
    let style = TextStyle(fontFamily: "SerenaMono", fontSize: 28, color: .white)
    let r8 = system.emitInstances(text: "A", style: style, origin: SIMD2(10, 10), mode: .atlasR8)
    let wf = system.emitInstances(
      text: "A", style: style, origin: SIMD2(10, 10), mode: .windfoilOutline
    )

    let globals = GlobalsUniform(viewport: SIMD2(64, 64))
    var r8Backend = SerenaRefBackend(width: 64, height: 64, clearColor: Color.black.simd)
    system.installResources(into: &r8Backend)
    r8Backend.submit(globals: globals, instances: r8.span)

    var wfBackend = SerenaRefBackend(width: 64, height: 64, clearColor: Color.black.simd)
    system.installResources(into: &wfBackend)
    wfBackend.submit(globals: globals, instances: wf.span)

    var maxAlphaDelta = 0
    var maxSRGBDelta = 0
    for y in 0..<64 {
      for x in 0..<64 {
        let p1 = r8Backend.framebuffer.pixel(x: x, y: y)
        let p2 = wfBackend.framebuffer.pixel(x: x, y: y)
        // Linear coverage channel (alpha) matches within 1 LSB of 8-bit R8 quantization.
        maxAlphaDelta = max(maxAlphaDelta, abs(Int(p1.a) - Int(p2.a)))
        // sRGB dark slope is 12.92x, so 0.5/255 linear maps to <= 7 sRGB codes.
        maxSRGBDelta = max(maxSRGBDelta, abs(Int(p1.r) - Int(p2.r)))
      }
    }
    #expect(maxAlphaDelta <= 1)
    #expect(maxSRGBDelta <= 7)
  }

  @Test("Parsed binary SFNTFontFace registers in TextSystem and renders through SerenaRefBackend")
  func sfntFontEndToEndRender() throws {
    var builder = SFNTTestBuilder()
    builder.familyName = "CustomBinaryTTF"
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(
        scalar: 0x48,  // 'H'
        advanceWidth: 700,
        lsb: 60,
        spec: .simple(contours: [
          [
            .init(x: 60, y: 0, onCurve: true),
            .init(x: 640, y: 0, onCurve: true),
            .init(x: 640, y: 700, onCurve: true),
            .init(x: 60, y: 700, onCurve: true),
          ]
        ])
      ),
    ]
    let face = try SFNTParser.parse(builder.build())

    var system = TextSystem()
    system.registerFont(face)
    let style = TextStyle(fontFamily: "CustomBinaryTTF", fontSize: 32, color: .white)
    let instances = system.emitInstances(
      text: "H", style: style, origin: SIMD2(12, 8), mode: .windfoilOutline
    )
    #expect(instances.count == 1)

    var backend = SerenaRefBackend(width: 64, height: 64, clearColor: Color.black.simd)
    system.installResources(into: &backend)
    backend.submit(globals: GlobalsUniform(viewport: SIMD2(64, 64)), instances: instances.span)

    var lit = 0
    for y in 0..<64 {
      for x in 0..<64 where backend.framebuffer.pixel(x: x, y: y).r > 200 {
        lit += 1
      }
    }
    #expect(lit > 200)
  }
}
