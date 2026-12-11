import SerenaCore
import SerenaKit
import SerenaRuntime
import Testing

@Suite("Wave 40B — Reviewer Blocker Regressions")
struct Phase40ReviewerRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  private func assertValidUTF8Lossless(_ line: String, language: CodeLanguage) {
    let bytes = Array(line.utf8)
    let tokens = CodeTokenizer.tokenize(line, language: language)
    #expect(
      tokens.map(\.text).joined() == line,
      "Lossless join mismatch for \(language.rawValue)"
    )
    var cursor = 0
    for token in tokens {
      let lo = token.byteRange.lowerBound
      let hi = token.byteRange.upperBound
      #expect(lo == cursor, "Non-contiguous start for \(language.rawValue)")
      #expect(hi <= bytes.count && hi >= lo, "Out-of-bounds range for \(language.rawValue)")
      if lo < bytes.count {
        #expect(
          (bytes[lo] & 0xC0) != 0x80,
          "Token starts on UTF-8 continuation byte for \(language.rawValue)"
        )
      }
      if hi < bytes.count {
        #expect(
          (bytes[hi] & 0xC0) != 0x80,
          "Token ends mid-scalar before continuation byte for \(language.rawValue)"
        )
      }
      #expect(
        !token.text.unicodeScalars.contains("\u{FFFD}"),
        "Replacement character emitted for \(language.rawValue): \(token.text)"
      )
      cursor = hi
    }
    #expect(cursor == bytes.count, "Unconsumed trailing bytes for \(language.rawValue)")
  }

  @Test("Blocker 6: All 56 CodeLanguage cases preserve valid UTF-8 scalar boundaries")
  func allFiftySixLanguagesMultiByteUTF8() {
    let general = "let caf\u{00E9} = \"\u{1F680} \u{65E5}\u{672C}\u{8A9E}\" // caf\u{00E9}"
    let customSamples: [CodeLanguage: [String]] = [
      .regex: [
        "^\\é[caf\u{00E9}\u{1F680}]+(\u{65E5}\u{672C}\u{8A9E}|\\\u{1F680})$",
        "caf\u{00E9}\u{1F680}\u{65E5}\u{672C}\u{8A9E}",
      ],
      .html: [
        "<div data-caf\u{00E9}=\"\u{1F680}\">\u{65E5}\u{672C}\u{8A9E}</div>",
        "<!-- caf\u{00E9} \u{1F680} --><span \u{65E5}=\"ok\"/>",
      ],
      .xml: [
        "<node data-caf\u{00E9}=\"\u{1F680}\" \u{65E5}=\"1\">\u{65E5}\u{672C}\u{8A9E}</node>"
      ],
      .css: [
        ".caf\u{00E9} { content: \"\u{1F680}\"; /* \u{65E5}\u{672C}\u{8A9E} */ }"
      ],
      .scss: [
        "$caf\u{00E9}: \"\u{1F680}\"; .caf\u{00E9} { content: $caf\u{00E9}; } // \u{65E5}"
      ],
    ]

    for lang in CodeLanguage.allCases {
      assertValidUTF8Lossless(general, language: lang)
      if let extras = customSamples[lang] {
        for sample in extras {
          assertValidUTF8Lossless(sample, language: lang)
        }
      }
    }
  }

  @Test("Blocker 7: RangeSliderMath equal bounds stay exact and OKLCHColor sanitizes mutations")
  func rangeSliderEqualBoundsAndOKLCHMutations() {
    let eq = 5.0...5.0
    #expect(RangeSliderMath.sanitize(0.0...10.0, in: eq, minSeparation: 2.0) == eq)
    #expect(RangeSliderMath.sanitize(eq, in: eq, minSeparation: 0.0) == eq)
    #expect(RangeSliderMath.updateLower(10.0, current: eq, in: eq, minSeparation: 2.0) == eq)
    #expect(RangeSliderMath.updateUpper(-10.0, current: eq, in: eq, minSeparation: 2.0) == eq)
    #expect(RangeSliderMath.fraction(for: 5.0, in: eq) == 0.0)

    // Mutated negative chroma clamps to 0 (neutral gray: r == g == b).
    var negChroma = OKLCHColor(lightness: 0.55, chroma: 0.2, hue: 120, alpha: 1.0)
    negChroma.chroma = -0.3
    let gray = negChroma.toColor()
    #expect(gray.red.isFinite && gray.green.isFinite && gray.blue.isFinite && gray.alpha == 1.0)
    #expect(abs(gray.red - gray.green) < 1e-4 && abs(gray.green - gray.blue) < 1e-4)

    // Mutated NaN chroma also produces finite neutral gray.
    var nanChroma = OKLCHColor(lightness: 0.55, chroma: 0.2, hue: 240, alpha: 1.0)
    nanChroma.chroma = .nan
    let grayNaN = nanChroma.toColor()
    #expect(grayNaN.red.isFinite && grayNaN.green.isFinite && grayNaN.blue.isFinite)
    #expect(abs(grayNaN.red - grayNaN.green) < 1e-4 && abs(grayNaN.green - grayNaN.blue) < 1e-4)

    // Mutated NaN / Infinity lightness, hue, chroma, and alpha stay finite and clamped.
    var corrupted = OKLCHColor(lightness: 0.5, chroma: 0.1, hue: 30, alpha: 0.8)
    corrupted.lightness = .nan
    corrupted.chroma = .infinity
    corrupted.hue = .infinity
    corrupted.alpha = .nan
    let safe1 = corrupted.toColor()
    #expect(safe1.red.isFinite && safe1.red >= 0 && safe1.red <= 1)
    #expect(safe1.green.isFinite && safe1.green >= 0 && safe1.green <= 1)
    #expect(safe1.blue.isFinite && safe1.blue >= 0 && safe1.blue <= 1)
    #expect(safe1.alpha.isFinite && safe1.alpha >= 0 && safe1.alpha <= 1)

    corrupted.lightness = .infinity
    corrupted.alpha = -0.3
    let safe2 = corrupted.toColor()
    #expect(safe2 == .clear)
  }

  @Test("CalendarDate extreme Int overflow guards and DockWorkspaceModel missing-pane split")
  @AppActor
  func calendarOverflowAndDockMissingPane() {
    let minD = CalendarDate(daysSinceEpoch: Int.min)
    let maxD = CalendarDate(daysSinceEpoch: Int.max)
    #expect(minD < maxD)
    let clamped = CalendarDate(clampingYear: Int.max, month: 99, day: 99)
    #expect(clamped.month == 12 && clamped.day == 31)
    let base = CalendarDate(clampingYear: 2024, month: 6, day: 15)
    #expect(base.addingDays(Int.max) > base)
    #expect(base.addingDays(Int.min) < base)
    #expect(base.addingMonths(Int.max) > base)
    #expect(base.addingMonths(Int.min) < base)
    #expect(CalendarDate(year: Int.max, month: 1, day: 1) == nil)

    let initialPane = DockPane(id: "p1", tabs: [DockTab(id: "t1", title: "Main")])
    let model = DockWorkspaceModel(root: .pane(initialPane))
    #expect(model.focusedPaneID == "p1")
    let orphan = DockPane(id: "p2", tabs: [DockTab(id: "t2", title: "Orphan")])
    model.splitPane("nonexistent", axis: .horizontal, with: orphan, splitID: "s1")
    #expect(model.focusedPaneID == "p1")
    #expect(model.root?.allPanes.map(\.id) == ["p1"])
  }
}
