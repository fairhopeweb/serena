import SerenaCore
import SerenaText
import Testing

@Suite("Phase 9 Wave A: SerenaText Hit-Test & Layout Review Regressions (Blockers 1-5)")
struct SerenaTextHitTestRegressionTests {
  // MARK: - Blocker 1: Mixed BiDi Margins & Zero-Advance Combining Marks

  @Test("Blocker 1: Mixed BiDi margin clicks clamp using baseDirection and line.byteRange")
  func mixedBiDiMarginClamping() {
    var system = TextSystem()
    let style = TextStyle(fontFamily: "SerenaMono", fontSize: 20)

    // LTR paragraph ending with RTL run: "Hello " (0..<6) + "\u{05D0}\u{05D1}" (6..<10).
    let ltrEndingRTL = "Hello \u{05D0}\u{05D1}"
    let ltrLayout = system.layout(text: ltrEndingRTL, style: style)
    #expect(ltrLayout.baseDirection == .ltr)
    #expect(ltrLayout.lines.count == 1)
    let ltrLine = ltrLayout.lines[0]
    let ltrMidY = ltrLine.lineHeight * 0.5
    #expect(ltrLayout.hitTest(point: SIMD2(-20.0, ltrMidY)) == 0)
    #expect(ltrLayout.hitTest(point: SIMD2(ltrLine.width + 40.0, ltrMidY)) == 10)

    // RTL paragraph ending with LTR run: "\u{05D0}\u{05D1} " (0..<5) + "Hello" (5..<10).
    let rtlEndingLTR = "\u{05D0}\u{05D1} Hello"
    let rtlLayout = system.layout(text: rtlEndingLTR, style: style, maxWidth: 220)
    #expect(rtlLayout.baseDirection == .rtl)
    #expect(rtlLayout.lines.count == 1)
    let rtlLine = rtlLayout.lines[0]
    let rtlMidY = rtlLine.lineHeight * 0.5
    #expect(rtlLayout.hitTest(point: SIMD2(-20.0, rtlMidY)) == 10)
    #expect(rtlLayout.hitTest(point: SIMD2(rtlLine.originX + rtlLine.width + 40.0, rtlMidY)) == 0)
  }

  @Test("Blocker 1: Trailing zero-advance combining mark with negative xOffset never shadows base")
  func zeroAdvanceCombiningMarkNegativeXOffset() {
    // Separate-cluster zero-advance mark at x = -3 following base 'a' at [0, 10].
    let baseGlyph = PositionedGlyph(
      glyphID: 1,
      cluster: 0,
      byteLength: 1,
      x: 0.0,
      baselineY: 14.0,
      advance: 10.0,
      fontSize: 16.0,
      color: .white,
      weight: .regular,
      fontStyle: .normal
    )
    let markGlyph = PositionedGlyph(
      glyphID: 2,
      cluster: 1,
      byteLength: 2,
      x: -3.0,
      baselineY: 14.0,
      advance: 0.0,
      fontSize: 16.0,
      color: .white,
      weight: .regular,
      fontStyle: .normal
    )
    let line = TextLine(
      glyphs: [baseGlyph, markGlyph],
      byteRange: 0..<3,
      width: 10.0,
      ascent: 12.0,
      descent: 4.0,
      lineHeight: 20.0,
      baselineY: 14.0
    )
    let layout = TextLayout(
      lines: [line],
      width: 10.0,
      height: 20.0,
      baseDirection: .ltr,
      wasTruncated: false,
      utf8ByteCount: 3
    )

    // Left margin (< 0) clamps to 0, interior hits base glyph cleanly, right margin (>= 10) -> 3.
    #expect(layout.hitTest(point: SIMD2(-5.0, 10.0)) == 0)
    #expect(layout.hitTest(point: SIMD2(-1.0, 10.0)) == 0)
    #expect(layout.hitTest(point: SIMD2(2.0, 10.0)) == 0)
    #expect(layout.hitTest(point: SIMD2(8.0, 10.0)) == 1)
    #expect(layout.hitTest(point: SIMD2(12.0, 10.0)) == 3)
  }

  // MARK: - Blocker 2: Vertical Band Sync with Non-Positive / Non-Finite lineHeight

  @Test("Blocker 2: hitTest, caretRect, and selectionRects share y-bands for invalid lineHeights")
  func invalidLineHeightVerticalBandSync() {
    let makeLine: (Int, Float) -> TextLine = { cluster, lh in
      let glyph = PositionedGlyph(
        glyphID: 1,
        cluster: cluster,
        byteLength: 1,
        x: 0.0,
        baselineY: 12.0,
        advance: 10.0,
        fontSize: 16.0,
        color: .white,
        weight: .regular,
        fontStyle: .normal
      )
      return TextLine(
        glyphs: [glyph],
        byteRange: cluster..<(cluster + 1),
        width: 10.0,
        ascent: 12.0,
        descent: 4.0,
        lineHeight: lh,
        baselineY: 12.0
      )
    }

    let layout = TextLayout(
      lines: [
        makeLine(0, 0.0),
        makeLine(2, -4.0),
        makeLine(4, .nan),
      ],
      width: 10.0,
      height: 0.0,
      baseDirection: .ltr,
      wasTruncated: false,
      utf8ByteCount: 5
    )

    let defaultH: Float = 20.0
    let sel = layout.selectionRects(for: 0..<5, defaultLineHeight: defaultH)
    #expect(sel.count == 3)

    for (idx, offset) in [0, 2, 4].enumerated() {
      let caret = layout.caretRect(forByteOffset: offset, defaultLineHeight: defaultH)
      let expectedY = Float(idx) * defaultH
      #expect(abs(caret.y - expectedY) < 1e-3)
      #expect(caret.height == defaultH)
      #expect(abs(sel[idx].y - expectedY) < 1e-3)
      #expect(sel[idx].height == defaultH)
      let midY = expectedY + defaultH * 0.5
      #expect(layout.hitTest(point: SIMD2(2.0, midY), defaultLineHeight: defaultH) == offset)
      #expect(layout.hitTest(point: SIMD2(8.0, midY), defaultLineHeight: defaultH) == offset + 1)
    }
  }

  // MARK: - Blocker 3: Ellipsis byteRange Monotonicity, Multi-Glyph Clusters, & Non-Finite Spacing

  @Test("Blocker 3: Narrow ellipsis-only line stays monotonic and sanitizes non-finite spacing")
  func ellipsisMonotonicByteRangeAndNonFiniteSpacing() {
    var system = TextSystem()
    // Narrow width wraps across 3+ lines; maxLines: 2 forces ellipsis to pop all chars on line 1.
    let text = "Alpha Beta Gamma"
    let narrowStyle = TextStyle(fontFamily: "SerenaMono", fontSize: 20, maxLines: 2)
    let narrow = system.layout(text: text, style: narrowStyle, maxWidth: 25)
    #expect(narrow.wasTruncated && narrow.lines.count == 2)
    #expect(narrow.lines[0].byteRange.upperBound > 0)
    #expect(narrow.lines[1].byteRange.lowerBound >= narrow.lines[0].byteRange.upperBound)
    #expect(narrow.lines[1].byteRange.lowerBound <= narrow.lines[1].byteRange.upperBound)

    // Non-finite letterSpacing under truncation never produces NaN/Inf dot advances or widths.
    for badLS in [Float.nan, Float.infinity, -Float.infinity] {
      let style = TextStyle(
        fontFamily: "SerenaMono",
        fontSize: 16,
        letterSpacing: badLS,
        maxLines: 1
      )
      let layout = system.layout(text: "Alpha Beta Gamma Delta", style: style, maxWidth: 80)
      #expect(layout.wasTruncated && layout.lines.count == 1)
      #expect(layout.width.isFinite && layout.lines[0].width.isFinite)
      #expect(layout.lines[0].glyphs.allSatisfy { $0.x.isFinite && $0.advance.isFinite })
    }
  }

  @Test("Blocker 3: Multi-glyph combining cluster before ellipsis keeps ellipsis strictly past end")
  func ellipsisAfterMultiGlyphCombiningCluster() throws {
    var system = TextSystem(shaperBackend: HarfBuzzShaperBackend())
    // "q\u{0301}" has no precomposed code point, keeping a multi-glyph cluster in HarfBuzz.
    let text = "q\u{0301}q\u{0301} tail words overflow"
    let style = TextStyle(fontFamily: "Inter", fontSize: 18, maxLines: 1)
    let layout = system.layout(text: text, style: style, maxWidth: 48)
    #expect(layout.wasTruncated && layout.lines.count == 1)
    let line = layout.lines[0]
    let ellipsisGID = system.resolveFont(for: style).glyphID(for: "\u{2026}")
    let ellipsisGlyph = try #require(line.glyphs.last)
    #expect(ellipsisGlyph.glyphID == ellipsisGID)
    #expect(ellipsisGlyph.byteLength == 0)
    #expect(ellipsisGlyph.cluster >= line.byteRange.upperBound)
    let endHit = layout.hitTest(point: SIMD2(line.width + 10.0, line.lineHeight * 0.5))
    #expect(endHit == line.byteRange.upperBound)
  }

  // MARK: - Blocker 4 & 5: Justified RTL Indent, Greedy Indent No Phantom Line, & Tail Ordering

  @Test("Blocker 4 & 5: Justified RTL indent fits maxWidth and greedy indent avoids blank line 0")
  func justifiedRTLIndentAndGreedyLeadingIndent() {
    var system = TextSystem()

    // Blocker 4: Justified RTL paragraph with leading indentation must not overflow maxWidth.
    let rtlText = "    \u{05D0}\u{05D1} \u{05D2}\u{05D3} \u{05D4}\u{05D5} \u{05D6}\u{05D7}"
    let rtlStyle = TextStyle(
      fontFamily: "SerenaMono",
      fontSize: 20,
      alignment: .justified
    )
    let rtlMaxW: Float = 130.0
    let rtlLayout = system.layout(text: rtlText, style: rtlStyle, maxWidth: rtlMaxW)
    #expect(rtlLayout.baseDirection == .rtl)
    #expect(rtlLayout.lines.count >= 2)
    #expect(abs(rtlLayout.lines[0].width - rtlMaxW) < 1e-3)
    for line in rtlLayout.lines {
      #expect(line.width <= rtlMaxW + 1e-3)
    }

    // Blocker 5a: wrapGreedily on "    HelloWorld" never emits a phantom whitespace-only line 0.
    // 20pt SerenaMono (12px/char): "    HelloWorld" = 168px > 100, "    H..." = 96px <= 100.
    let indented = "    HelloWorld"
    let monoStyle = TextStyle(fontFamily: "SerenaMono", fontSize: 20)
    let wrapped = system.layout(text: indented, style: monoStyle, maxWidth: 100)
    #expect(wrapped.lines.count >= 2)
    #expect(wrapped.lines[0].glyphs.count > 4)
    #expect(wrapped.lines[0].byteRange.upperBound > 4)

    let singleLineStyle = TextStyle(fontFamily: "SerenaMono", fontSize: 20, maxLines: 1)
    let single = system.layout(text: indented, style: singleLineStyle, maxWidth: 100)
    #expect(single.wasTruncated && single.lines.count == 1)
    #expect(single.lines[0].byteRange.upperBound > 4)

    // Blocker 5b: flushGreedyTail stops on first overflowing trailing space (no byte-range hole).
    let trailText = "ab  "
    let spans = [
      TextSpan(range: 2..<3, fontSize: 60),
      TextSpan(range: 3..<4, fontSize: 6),
    ]
    let trailLayout = system.layout(
      text: trailText,
      spans: spans,
      style: TextStyle(fontFamily: "SerenaMono", fontSize: 20),
      maxWidth: 40
    )
    #expect(trailLayout.lines.count == 1)
    #expect(trailLayout.lines[0].glyphs.map(\.cluster) == [0, 1])
    #expect(trailLayout.lines[0].byteRange == 0..<2)
  }

  // MARK: - Word Selection Boundary Regressions

  @Test("wordRange handles EOF, Int.min/Int.max, double newline, and ZWJ family/flag emoji")
  func wordRangeBoundaryAndEmojiRegressions() {
    let sample = "alpha beta"
    #expect(TextLayout.wordRange(atByteOffset: sample.utf8.count, in: sample) == 6..<10)
    #expect(TextLayout.wordRange(atByteOffset: Int.min, in: sample) == 0..<5)
    #expect(TextLayout.wordRange(atByteOffset: Int.max, in: sample) == 6..<10)

    let doubleNL = "\n\n"
    #expect(TextLayout.wordRange(atByteOffset: 0, in: doubleNL) == 0..<1)
    #expect(TextLayout.wordRange(atByteOffset: 1, in: doubleNL) == 1..<2)
    #expect(TextLayout.wordRange(atByteOffset: 2, in: doubleNL) == 1..<2)

    // ZWJ family emoji (4+3+4+3+4+3+4 = 25 UTF-8 bytes) and regional-indicator US flag (8 bytes).
    let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
    let flag = "\u{1F1FA}\u{1F1F8}"
    let emojiLine = "\(family) \(flag) ok"
    let familyLen = family.utf8.count
    let flagStart = familyLen + 1
    let flagEnd = flagStart + flag.utf8.count
    for pos in 0..<familyLen {
      #expect(TextLayout.wordRange(atByteOffset: pos, in: emojiLine) == 0..<familyLen)
    }
    #expect(TextLayout.wordRange(atByteOffset: familyLen, in: emojiLine) == familyLen..<flagStart)
    for pos in flagStart..<flagEnd {
      #expect(TextLayout.wordRange(atByteOffset: pos, in: emojiLine) == flagStart..<flagEnd)
    }
    let okRange = (flagEnd + 1)..<emojiLine.utf8.count
    #expect(TextLayout.wordRange(atByteOffset: emojiLine.utf8.count, in: emojiLine) == okRange)
  }
}
