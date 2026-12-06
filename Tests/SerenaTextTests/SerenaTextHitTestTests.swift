import SerenaCore
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@Suite("Phase 9 Wave A: SerenaText Hit-Testing, Caret/Selection Geometry, & Rich-Span Audit")
struct SerenaTextHitTestTests {
  // MARK: - TextRect & Empty/Degenerate Safety

  @Test("TextRect sanitizes non-finite and negative dimensions and supports value semantics")
  func textRectSanitizationAndSemantics() {
    let rect = TextRect(x: 10.5, y: 20.0, width: 42.0, height: 18.0)
    #expect(rect.minX == 10.5 && rect.minY == 20.0)
    #expect(rect.maxX == 52.5 && rect.maxY == 38.0)
    #expect(!rect.isEmpty)
    #expect(TextRect.zero.isEmpty)
    #expect(TextRect.zero == TextRect(x: 0, y: 0, width: 0, height: 0))

    let bad = TextRect(x: .nan, y: .infinity, width: -12.0, height: -.infinity)
    #expect(bad == .zero)
    #expect(bad.minX.isFinite && bad.minY.isFinite && bad.maxX.isFinite && bad.maxY.isFinite)

    let set: Set<TextRect> = [rect, rect, .zero]
    #expect(set.count == 2)
  }

  @Test("Empty layouts and non-finite hitTest coordinates return safe defaults")
  func emptyLayoutAndNonFinitePoints() {
    var system = TextSystem()
    let empty = system.layout(text: "", style: TextStyle(fontSize: 16))
    #expect(empty.lines.isEmpty && empty.utf8ByteCount == 0)
    #expect(empty.hitTest(point: .zero) == 0 && empty.hitTest(point: SIMD2(50, 50)) == 0)
    #expect(empty.hitTest(point: SIMD2(.nan, 0)) == 0)
    #expect(empty.hitTest(point: SIMD2(0, .infinity)) == 0)
    #expect(empty.caretRect(forByteOffset: 0) == TextRect(x: 0, y: 0, width: 1.5, height: 16.0))
    #expect(
      empty.caretRect(forByteOffset: 5, caretWidth: .nan, defaultLineHeight: -4.0)
        == TextRect(x: 0, y: 0, width: 1.5, height: 16.0)
    )
    #expect(empty.selectionRects(for: 0..<5).isEmpty && empty.lineRange(atByteOffset: 0) == 0..<0)

    let normal = system.layout(text: "Hello", style: TextStyle(fontSize: 16))
    #expect(
      normal.hitTest(point: SIMD2(.nan, 5)) == 0 && normal.hitTest(point: SIMD2(5, .nan)) == 0)
    #expect(
      normal.hitTest(point: SIMD2(.infinity, 5)) == 0
        && normal.hitTest(point: SIMD2(5, -.infinity)) == 0
    )
    #expect(normal.selectionRects(for: 2..<2).isEmpty)
  }

  // MARK: - LTR Midpoint Snapping & Caret Round-Trip

  @Test("LTR single-line midpoint snapping and caretRect round-trip across every boundary")
  func ltrMidpointSnappingAndCaretRoundTrip() {
    var system = TextSystem()
    let text = "Hello, Serena!"
    let styles = [
      TextStyle(fontFamily: "Inter", fontSize: 18, alignment: .leading),
      TextStyle(fontFamily: "JetBrains Mono", fontSize: 16, alignment: .center),
      TextStyle(fontFamily: "JetBrains Mono", fontSize: 16, alignment: .trailing),
    ]

    for style in styles {
      let layout = system.layout(text: text, style: style, maxWidth: 320)
      #expect(layout.lines.count == 1)
      #expect(layout.utf8ByteCount == text.utf8.count)
      let line = layout.lines[0]
      let midY = line.lineHeight * 0.5

      // Leading and trailing padding outside glyphs clamp to 0 and utf8ByteCount.
      #expect(layout.hitTest(point: SIMD2(line.originX - 25.0, midY)) == 0)
      #expect(
        layout.hitTest(point: SIMD2(line.originX + line.width + 25.0, midY)) == text.utf8.count)

      // Test left half vs right half of every glyph on the line.
      for glyph in line.glyphs {
        let midX = glyph.x + glyph.advance * 0.5
        let leftSample = glyph.x + glyph.advance * 0.2
        let rightSample = glyph.x + glyph.advance * 0.8
        #expect(layout.hitTest(point: SIMD2(leftSample, midY)) == glyph.cluster)
        #expect(
          layout.hitTest(point: SIMD2(rightSample, midY)) == glyph.cluster + Int(glyph.byteLength)
        )
        #expect(layout.hitTest(point: SIMD2(midX - 0.01, midY)) == glyph.cluster)
        #expect(
          layout.hitTest(point: SIMD2(midX + 0.01, midY)) == glyph.cluster + Int(glyph.byteLength)
        )
      }

      // Every byte boundary 0...utf8ByteCount round-trips identically through caretRect -> hitTest.
      var prevCaretX = -Float.greatestFiniteMagnitude
      for offset in 0...text.utf8.count {
        let caret = layout.caretRect(forByteOffset: offset, caretWidth: 2.0)
        #expect(caret.width == 2.0)
        #expect(caret.height == line.lineHeight)
        #expect(caret.y == 0.0)
        #expect(caret.x > prevCaretX)
        prevCaretX = caret.x
        #expect(layout.hitTest(point: SIMD2(caret.x, midY)) == offset)
      }
    }
  }

  // MARK: - Multi-Line, Empty Lines, Trailing Newline, & Clamping

  @Test(
    "Multi-line paragraphs handle empty lines, trailing newline, vertical clamping, & lineRange")
  func multiLineEmptyTrailingNewlineAndClamping() {
    var system = TextSystem()
    let style = TextStyle(fontFamily: "JetBrains Mono", fontSize: 16)

    // "alpha\n\nbeta\n" -> bytes:
    // Line 0: "alpha" (0..<5), '\n' at 5
    // Line 1: ""      (6..<6), '\n' at 6
    // Line 2: "beta"  (7..<11), '\n' at 11
    // Line 3: ""      (12..<12)
    let text = "alpha\n\nbeta\n"
    let layout = system.layout(text: text, style: style)
    #expect(layout.lines.count == 4 && layout.utf8ByteCount == 12)
    #expect(layout.lines.map(\.byteRange) == [0..<5, 6..<6, 7..<11, 12..<12])

    let lineH = layout.lines[0].lineHeight
    // Above line 0 clamps to line 0; below last line clamps to line 3.
    #expect(layout.hitTest(point: SIMD2(0.1, -20.0)) == 0)
    #expect(layout.hitTest(point: SIMD2(200.0, -20.0)) == 5)
    #expect(layout.hitTest(point: SIMD2(10.0, lineH * 1.5)) == 6)
    #expect(layout.hitTest(point: SIMD2(0.1, lineH * 2.5)) == 7)
    #expect(layout.hitTest(point: SIMD2(200.0, lineH * 2.5)) == 11)
    #expect(layout.hitTest(point: SIMD2(10.0, lineH * 3.5)) == 12)
    #expect(layout.hitTest(point: SIMD2(10.0, lineH * 10.0)) == 12)

    // Caret rects distinguish line 0 end, empty line 1, line 2 end, and trailing line 3.
    let c5 = layout.caretRect(forByteOffset: 5)
    let c6 = layout.caretRect(forByteOffset: 6)
    let c11 = layout.caretRect(forByteOffset: 11)
    let c12 = layout.caretRect(forByteOffset: 12)
    #expect(c5.y == 0.0 && c5.x > 0.0)
    #expect(abs(c6.y - lineH) < 1e-3 && c6.x == 0.0)
    #expect(abs(c11.y - lineH * 2.0) < 1e-3 && c11.x > 0.0)
    #expect(abs(c12.y - lineH * 3.0) < 1e-3 && c12.x == 0.0)

    // Triple-click lineRange covers each line cleanly.
    #expect(layout.lineRange(atByteOffset: 0) == 0..<5)
    #expect(layout.lineRange(atByteOffset: 5) == 0..<5)
    #expect(layout.lineRange(atByteOffset: 6) == 6..<6)
    #expect(layout.lineRange(atByteOffset: 9) == 7..<11)
    #expect(layout.lineRange(atByteOffset: 11) == 7..<11)
    #expect(layout.lineRange(atByteOffset: 12) == 12..<12)
    #expect(layout.lineRange(atByteOffset: -10) == 0..<5)
    #expect(layout.lineRange(atByteOffset: 999) == 12..<12)
  }

  @Test("Wrapped paragraph hit-testing, caret placement, and lineRange work across wrapped lines")
  func wrappedParagraphHitTesting() {
    var system = TextSystem()
    let text = "Serena renders interactive wrapped paragraphs cleanly."
    let style = TextStyle(fontFamily: "Inter", fontSize: 16)
    let layout = system.layout(text: text, style: style, maxWidth: 160)
    #expect(layout.lines.count >= 3)

    var topY: Float = 0.0
    for line in layout.lines {
      let midY = topY + line.lineHeight * 0.5
      let startHit = layout.hitTest(point: SIMD2(-10.0, midY))
      let endHit = layout.hitTest(point: SIMD2(500.0, midY))
      #expect(startHit == line.byteRange.lowerBound)
      #expect(endHit == line.byteRange.upperBound)
      #expect(layout.lineRange(atByteOffset: line.byteRange.lowerBound) == line.byteRange)

      let startCaret = layout.caretRect(forByteOffset: line.byteRange.lowerBound)
      #expect(abs(startCaret.y - topY) < 1e-3)
      topY += line.lineHeight
    }
  }
}

extension SerenaTextHitTestTests {
  // MARK: - Multi-Byte UTF-8, Grapheme Clusters, & wordRange

  @Test("Multi-byte UTF-8 (accented Latin, CJK, ZWJ emoji) never lands mid-scalar on hitTest")
  func multiByteUTF8HitTestAndLineRange() {
    var system = TextSystem()
    let text = "caf\u{00E9} \u{65E5}\u{672C}\u{8A9E} \u{1F469}\u{200D}\u{1F4BB}\ne\u{0301}clair"
    let style = TextStyle(fontFamily: "Inter", fontSize: 18)
    let layout = system.layout(text: text, style: style)
    #expect(layout.lines.count == 2)
    #expect(layout.utf8ByteCount == text.utf8.count)

    let validScalarOffsets = Self.scalarByteBoundaries(in: text)
    var topY: Float = 0.0
    for line in layout.lines {
      let midY = topY + line.lineHeight * 0.5
      var x: Float = -10.0
      while x <= line.width + 10.0 {
        let off = layout.hitTest(point: SIMD2(x, midY))
        #expect(off >= 0 && off <= text.utf8.count)
        #expect(validScalarOffsets.contains(off))
        x += 1.5
      }
      let lr = layout.lineRange(atByteOffset: line.byteRange.lowerBound)
      #expect(validScalarOffsets.contains(lr.lowerBound))
      #expect(validScalarOffsets.contains(lr.upperBound))
      topY += line.lineHeight
    }

    // Mid-scalar offset passed to caretRect snaps cleanly to owning cluster edge.
    let accentByteStart = 3  // "caf" = 0..<3, "é" = 3..<5
    #expect(
      layout.caretRect(forByteOffset: accentByteStart)
        == layout.caretRect(forByteOffset: accentByteStart + 1)
    )
  }

  @Test(
    "TextLayout.wordRange classifies words, underscores, punctuation, spaces, and grapheme UTF-8")
  func wordRangeUnicodeAndCodeTokens() {
    #expect(TextLayout.wordRange(atByteOffset: 0, in: "") == 0..<0)

    let code = "let git_2 ===   StudioGitService.load()"
    #expect(Self.slice(code, TextLayout.wordRange(atByteOffset: 0, in: code)) == "let")
    #expect(Self.slice(code, TextLayout.wordRange(atByteOffset: 3, in: code)) == " ")
    #expect(Self.slice(code, TextLayout.wordRange(atByteOffset: 4, in: code)) == "git_2")
    #expect(Self.slice(code, TextLayout.wordRange(atByteOffset: 8, in: code)) == "git_2")
    #expect(Self.slice(code, TextLayout.wordRange(atByteOffset: 10, in: code)) == "===")
    #expect(Self.slice(code, TextLayout.wordRange(atByteOffset: 11, in: code)) == "===")
    #expect(Self.slice(code, TextLayout.wordRange(atByteOffset: 14, in: code)) == "   ")
    #expect(
      Self.slice(code, TextLayout.wordRange(atByteOffset: 20, in: code)) == "StudioGitService"
    )
    #expect(Self.slice(code, TextLayout.wordRange(atByteOffset: 32, in: code)) == ".")
    #expect(Self.slice(code, TextLayout.wordRange(atByteOffset: 37, in: code)) == "()")
    #expect(Self.slice(code, TextLayout.wordRange(atByteOffset: 999, in: code)) == "()")
    #expect(Self.slice(code, TextLayout.wordRange(atByteOffset: -5, in: code)) == "let")

    // Multi-byte UTF-8: accented Latin, CJK, ZWJ emoji, combining marks, and CRLF.
    let accented = "caf\u{00E9} au"
    #expect(
      Self.slice(accented, TextLayout.wordRange(atByteOffset: 4, in: accented)) == "caf\u{00E9}")

    let cjk = "\u{65E5}\u{672C}\u{8A9E} ok"
    #expect(
      Self.slice(cjk, TextLayout.wordRange(atByteOffset: 4, in: cjk)) == "\u{65E5}\u{672C}\u{8A9E}")

    let zwj = "\u{1F469}\u{200D}\u{1F4BB} hi"
    for bytePos in 0..<11 {
      #expect(TextLayout.wordRange(atByteOffset: bytePos, in: zwj) == 0..<11)
    }
    #expect(Self.slice(zwj, TextLayout.wordRange(atByteOffset: 12, in: zwj)) == "hi")

    let decomposed = "e\u{0301}clair!"
    #expect(
      Self.slice(decomposed, TextLayout.wordRange(atByteOffset: 2, in: decomposed))
        == "e\u{0301}clair"
    )

    let crlf = "foo\r\nbar"
    #expect(TextLayout.wordRange(atByteOffset: 3, in: crlf) == 3..<5)
    #expect(TextLayout.wordRange(atByteOffset: 4, in: crlf) == 3..<5)
  }

  // MARK: - RTL & Mixed BiDi Hit-Testing, Caret, & Selection

  @Test("RTL Hebrew/Arabic hitTest, caretRect, and selectionRects follow visual ordering")
  func rtlVisualOrderingHitTestCaretAndSelection() {
    var system = TextSystem()
    // 3 × 2 bytes = 6 bytes; visual order: [ג(4), ב(2), א(0)].
    let hebrew = "\u{05D0}\u{05D1}\u{05D2}"
    let style = TextStyle(fontFamily: "SerenaMono", fontSize: 20, alignment: .leading)
    let layout = system.layout(text: hebrew, style: style, maxWidth: 120)
    #expect(layout.baseDirection == .rtl)
    #expect(layout.lines.count == 1)
    let line = layout.lines[0]
    let midY = line.lineHeight * 0.5
    #expect(line.glyphs.map(\.cluster) == [4, 2, 0])
    #expect(line.glyphs.allSatisfy { $0.direction == .rtl && $0.byteLength == 2 })

    // Left padding -> logical end (6); right padding -> logical start (0).
    #expect(layout.hitTest(point: SIMD2(0.0, midY)) == 6)
    #expect(layout.hitTest(point: SIMD2(200.0, midY)) == 0)

    // Left half of an RTL glyph advances to cluster + byteLength; right half snaps to cluster.
    for g in line.glyphs {
      let leftSample = g.x + g.advance * 0.25
      let rightSample = g.x + g.advance * 0.75
      #expect(layout.hitTest(point: SIMD2(leftSample, midY)) == g.cluster + Int(g.byteLength))
      #expect(layout.hitTest(point: SIMD2(rightSample, midY)) == g.cluster)
    }

    // Caret moves right-to-left as logical byte offset increases (0 -> 2 -> 4 -> 6).
    let c0 = layout.caretRect(forByteOffset: 0)
    let c2 = layout.caretRect(forByteOffset: 2)
    let c4 = layout.caretRect(forByteOffset: 4)
    let c6 = layout.caretRect(forByteOffset: 6)
    #expect(c0.x > c2.x && c2.x > c4.x && c4.x > c6.x)
    #expect(layout.hitTest(point: SIMD2(c0.x, midY)) == 0)
    #expect(layout.hitTest(point: SIMD2(c2.x, midY)) == 2)
    #expect(layout.hitTest(point: SIMD2(c4.x, midY)) == 4)
    #expect(layout.hitTest(point: SIMD2(c6.x, midY)) == 6)

    // Contiguous RTL selection [2..<6] ("בג") merges into 1 visual rect on the left side.
    let sel = layout.selectionRects(for: 2..<6)
    #expect(sel.count == 1)
    #expect(abs(sel[0].minX - c6.x) < 1e-3)
    #expect(abs(sel[0].maxX - c2.x) < 1e-3)

    // Arabic RTL also orders caret right-to-left cleanly.
    let arabic = "\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}"
    let arLayout = system.layout(text: arabic, style: style)
    #expect(arLayout.baseDirection == .rtl)
    #expect(
      arLayout.caretRect(forByteOffset: 0).x
        > arLayout.caretRect(forByteOffset: arabic.utf8.count).x
    )
  }

  @Test("Mixed LTR/RTL selectionRects split cleanly across non-contiguous visual runs")
  func mixedBiDiNonContiguousSelection() {
    var system = TextSystem()
    // Bytes: 0:'A', 1:' ', 2..4:'\u{05D0}', 4..6:'\u{05D1}', 6:' ', 7:'B'.
    // Visual order (LTR base): 'A'(0), ' '(1), ' '(6), '\u{05D1}'(4), '\u{05D0}'(2), 'B'(7).
    let mixed = "A \u{05D0}\u{05D1} B"
    let style = TextStyle(fontFamily: "SerenaMono", fontSize: 20)
    let layout = system.layout(text: mixed, style: style)
    #expect(layout.baseDirection == .ltr)

    // Selecting 0..<4 ("A \u{05D0}") skips visual [2,3] and yields 2 non-contiguous rects.
    let rects = layout.selectionRects(for: 0..<4)
    #expect(rects.count == 2)
    #expect(rects[0].maxX < rects[1].minX)
    #expect(rects[0].y == rects[1].y)
  }
}

extension SerenaTextHitTestTests {
  // MARK: - Multi-Line Selection Rects

  @Test("Multi-line selectionRects cover partial first, full middle, empty line, and partial last")
  func multiLineSelectionWithEmptyLineIndicator() {
    var system = TextSystem()
    // Line 0: "hello world" (0..<11), '\n' at 11
    // Line 1: "middle"      (12..<18), '\n' at 18
    // Line 2: ""            (19..<19), '\n' at 19
    // Line 3: "ending"      (20..<26)
    let text = "hello world\nmiddle\n\nending"
    let style = TextStyle(fontFamily: "JetBrains Mono", fontSize: 16)
    let layout = system.layout(text: text, style: style)
    #expect(layout.lines.count == 4)

    // Select "world\nmiddle\n\nen" -> byte range 6..<22
    let rects = layout.selectionRects(for: 6..<22)
    #expect(rects.count == 4)

    // Partial first line: starts at "world" (> 0) and reaches line 0 right edge.
    let worldX = layout.caretRect(forByteOffset: 6).x
    #expect(worldX > 0.0)
    #expect(abs(rects[0].minX - worldX) < 1e-3)
    #expect(abs(rects[0].maxX - layout.lines[0].width) < 1e-3)

    // Full middle line: spans [0, line1.width].
    #expect(rects[1].minX == 0.0)
    #expect(abs(rects[1].maxX - layout.lines[1].width) < 1e-3)
    #expect(rects[1].y > rects[0].y)

    // Empty line inside selection: visible narrow indicator (~4pt).
    #expect(rects[2].width >= 3.5 && rects[2].width <= 5.0)
    #expect(rects[2].height == layout.lines[2].lineHeight)
    #expect(rects[2].y > rects[1].y)

    // Partial last line: starts at 0 and stops after "en" (< line3.width).
    let enEndX = layout.caretRect(forByteOffset: 22).x
    #expect(rects[3].minX == 0.0)
    #expect(abs(rects[3].maxX - enEndX) < 1e-3)
    #expect(rects[3].maxX < layout.lines[3].width)
    #expect(rects[3].y > rects[2].y)
  }

  // MARK: - Rich Multi-Span Audit & Render

  @Test("Rich multi-span Swift code preserves every space advance and wraps cleanly")
  func richMultiSpanSpaceAdvancesAndWrapping() throws {
    let (line, spans, style, colors) = Self.makeSwiftSyntaxSample()
    let expectedSpaceAdv =
      BundledFonts.jetBrainsMonoRegular.advanceWidth(
        for: BundledFonts.jetBrainsMonoRegular.glyphID(for: " ")
      ) * BundledFonts.jetBrainsMonoRegular.metrics.scale(forFontSize: 18)

    for backend in [PureSwiftShaperBackend() as any TextShaperBackend, HarfBuzzShaperBackend()] {
      var system = TextSystem(shaperBackend: backend)
      let plainLayout = system.layout(text: line, style: style)
      let richLayout = system.layout(text: line, spans: spans, style: style)
      #expect(richLayout.lines.count == 1)
      let glyphs = richLayout.lines[0].glyphs
      #expect(glyphs.count == line.utf8.count)
      #expect(abs(richLayout.width - plainLayout.width) < 0.05)

      for spaceCluster in [3, 7, 9, 15] {
        let g = try #require(glyphs.first { $0.cluster == spaceCluster })
        #expect(abs(g.advance - expectedSpaceAdv) < 0.05)
      }

      let letGlyph = try #require(glyphs.first { $0.cluster == 0 })
      let gitGlyph = try #require(glyphs.first { $0.cluster == 4 })
      let eqGlyph = try #require(glyphs.first { $0.cluster == 8 })
      let awaitGlyph = try #require(glyphs.first { $0.cluster == 10 })
      let typeGlyph = try #require(glyphs.first { $0.cluster == 16 })
      let loadGlyph = try #require(glyphs.first { $0.cluster == 33 })
      #expect(letGlyph.color == colors.keyword && letGlyph.weight == .bold)
      #expect(letGlyph.faceID == BundledFonts.jetBrainsMonoBold.faceID)
      #expect(awaitGlyph.color == colors.keyword && awaitGlyph.weight == .bold)
      #expect(
        gitGlyph.color == colors.ident
          && gitGlyph.faceID == BundledFonts.jetBrainsMonoRegular.faceID
      )
      #expect(eqGlyph.color == colors.op)
      #expect(typeGlyph.color == colors.type)
      #expect(loadGlyph.color == colors.call)

      let wrapped = system.layout(text: line, spans: spans, style: style, maxWidth: 220)
      #expect(wrapped.lines.count >= 2)
      let line0Clusters = Set(wrapped.lines[0].glyphs.map(\.cluster))
      #expect(line0Clusters.contains(3) && line0Clusters.contains(7) && line0Clusters.contains(9))

      let indented = "    let ok = 1 "
      let indentedLayout = system.layout(text: indented, style: style, maxWidth: 320)
      #expect(indentedLayout.lines.count == 1)
      #expect(indentedLayout.lines[0].glyphs.count == indented.utf8.count)
      #expect(indentedLayout.lines[0].byteRange == 0..<indented.utf8.count)

      let kpStyle = TextStyle(fontFamily: "JetBrains Mono", fontSize: 18, useKnuthPlass: true)
      let kpIndented = system.layout(text: indented, style: kpStyle, maxWidth: 320)
      #expect(kpIndented.lines.count == 1)
      #expect(kpIndented.lines[0].glyphs.count == indented.utf8.count)

      let spacesOnly = "    "
      let spacesLayout = system.layout(text: spacesOnly, style: style, maxWidth: 200)
      #expect(spacesLayout.lines.count == 1 && spacesLayout.lines[0].glyphs.count == 4)
      let kpSpaces = system.layout(text: spacesOnly, style: kpStyle, maxWidth: 200)
      #expect(kpSpaces.lines.count == 1 && kpSpaces.lines[0].glyphs.count == 4)
    }
  }

  @Test("Rich multi-span syntax-highlighted Swift line renders distinct span colors to valid PNG")
  func richMultiSpanSyntaxHighlightedRenderPNG() throws {
    let (line, spans, style, _) = Self.makeSwiftSyntaxSample()
    var renderSystem = TextSystem()
    let instances = renderSystem.emitInstances(
      text: line,
      spans: spans,
      style: style,
      origin: SIMD2(10, 12),
      mode: .atlasR8
    )
    #expect(instances.count == line.utf8.count - 4)  // 39 chars minus 4 spaces

    let width = 460
    let height = 48
    var refBackend = SerenaRefBackend(
      width: width,
      height: height,
      clearColor: Color.srgb(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0).simd
    )
    renderSystem.installResources(into: &refBackend)
    refBackend.submit(
      globals: GlobalsUniform(viewport: SIMD2(Float(width), Float(height))),
      instances: instances.span
    )

    var purplePixels = 0
    var tealPixels = 0
    var bluePixels = 0
    for y in 0..<height {
      for x in 0..<width {
        let p = refBackend.framebuffer.pixel(x: x, y: y)
        if p.r > 150 && p.b > 190 && p.g < 150 { purplePixels += 1 }
        if p.g > 180 && p.b > 130 && p.r < 120 { tealPixels += 1 }
        if p.b > 200 && p.g > 130 && p.r < 120 { bluePixels += 1 }
      }
    }
    #expect(purplePixels > 40)
    #expect(tealPixels > 80)
    #expect(bluePixels > 20)

    let png = PNGCodec.encode(refBackend.framebuffer)
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == width && meta.height == height)
    let decoded = try PNGCodec.decode(png)
    #expect(decoded == refBackend.framebuffer)
  }

  private struct SyntaxPalette {
    let keyword: Color
    let ident: Color
    let op: Color
    let type: Color
    let call: Color
  }

  private static func makeSwiftSyntaxSample() -> (
    line: String, spans: [TextSpan], style: TextStyle, palette: SyntaxPalette
  ) {
    let line = "let git = await StudioGitService.load()"
    let p = SyntaxPalette(
      keyword: Color.srgb(red: 0.78, green: 0.46, blue: 0.96, alpha: 1.0),
      ident: Color.srgb(red: 0.94, green: 0.96, blue: 0.99, alpha: 1.0),
      op: Color.srgb(red: 0.35, green: 0.85, blue: 0.95, alpha: 1.0),
      type: Color.srgb(red: 0.32, green: 0.92, blue: 0.68, alpha: 1.0),
      call: Color.srgb(red: 0.38, green: 0.68, blue: 1.0, alpha: 1.0)
    )
    let spans: [TextSpan] = [
      TextSpan(range: 0..<3, color: p.keyword, weight: .bold),
      TextSpan(range: 3..<4, color: p.ident),
      TextSpan(range: 4..<7, color: p.ident),
      TextSpan(range: 7..<8, color: p.ident),
      TextSpan(range: 8..<9, color: p.op),
      TextSpan(range: 9..<10, color: p.ident),
      TextSpan(range: 10..<15, color: p.keyword, weight: .bold),
      TextSpan(range: 15..<16, color: p.ident),
      TextSpan(range: 16..<32, color: p.type),
      TextSpan(range: 32..<33, color: p.ident),
      TextSpan(range: 33..<37, color: p.call),
      TextSpan(range: 37..<39, color: p.ident),
    ]
    let style = TextStyle(fontFamily: "JetBrains Mono", fontSize: 18, color: p.ident)
    return (line, spans, style, p)
  }

  private static func scalarByteBoundaries(in text: String) -> Set<Int> {
    var set: Set<Int> = [0]
    var offset = 0
    for scalar in text.unicodeScalars {
      offset += UTF8.width(scalar)
      set.insert(offset)
    }
    return set
  }

  private static func slice(_ text: String, _ range: Range<Int>) -> String {
    let utf8 = text.utf8
    let start = utf8.index(utf8.startIndex, offsetBy: range.lowerBound)
    let end = utf8.index(utf8.startIndex, offsetBy: range.upperBound)
    return String(text[start..<end])
  }
}
