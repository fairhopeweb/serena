import Testing

@testable import SerenaText

@Suite("Paragraph resolution, wrapped visual order and cluster editing")
struct BidiLayoutTests {
  private func layout(
    _ text: String, direction: BaseDirection = .auto, width: Float? = nil,
    spans: [TextSpan] = [], face: SFNTFontFace = BundledFonts.interRegular,
    backend: any TextShaperBackend = PureSwiftShaperBackend()
  ) -> TextLayout {
    let style = TextStyle(fontSize: 20, direction: direction)
    let shaped = TextShaper.shape(
      text: text, spans: spans, style: style, face: face, backend: backend)
    return TextLayoutEngine.wrap(shaped: shaped, style: style, maxWidth: width, face: face)
  }

  @Test("Numbers keep their internal order, punctuation resolves, source stays logical")
  func mixedDigits() throws {
    let source = "A אב 12 B"
    let result = layout(source, spans: [TextSpan(range: 8..<9, underline: true)])
    let line = try #require(result.lines.first)
    #expect(line.glyphs.map(\.cluster) == [0, 1, 7, 8, 6, 4, 2, 9, 10])
    #expect(line.glyphs.filter(\.underline).map(\.cluster) == [8])
    let digits = line.glyphs.filter { (7..<9).contains($0.cluster) }
    try #require(digits.count == 2)
    for glyph in digits {
      #expect(glyph.direction == .ltr)
      #expect(abs(result.caretRect(forByteOffset: glyph.cluster).x - glyph.x) < 0.01)
      let point = SIMD2(glyph.x + glyph.advance * 0.25, line.lineHeight * 0.5)
      #expect(result.hitTest(point: point) == glyph.cluster)
      #expect(result.characterByteOffset(at: point) == glyph.cluster)
    }
    let range = 2..<8
    #expect(result.selectionRects(for: range).count == 2)
    #expect(String(decoding: Array(source.utf8)[range], as: UTF8.self) == "אב 1")
    let decimal = try #require(layout("אב 12.34").lines.first)
    #expect(decimal.glyphs.map(\.cluster) == [5, 6, 7, 8, 9, 4, 2, 0])
    let arabic = try #require(layout("ب ١٢").lines.first)
    #expect(arabic.glyphs.map(\.cluster) == [3, 5, 2, 0])
  }

  @Test("Isolates, embeddings and directional marks affect order but have no ink or advance")
  func isolates() throws {
    for start in ["\u{2067}", "\u{2068}"] {
      let text = "A\(start)אב12\u{2069}B"
      let line = try #require(layout(text).lines.first)
      #expect(line.baseDirection == .ltr)
      #expect(line.glyphs.map(\.cluster) == [0, 8, 9, 6, 4, 13])
      #expect(line.byteRange == 0..<text.utf8.count)
    }
    let override = try #require(layout("A\u{202E}12\u{202C}B").lines.first)
    #expect(override.glyphs.map(\.cluster) == [0, 5, 4, 9])
    let marks = try #require(layout("\u{200F}A\u{061C}").lines.first)
    #expect(marks.glyphs.map(\.cluster) == [3])
    #expect(marks.byteRange == 0..<6)
    #expect(marks.width == layout("A").width)
    #expect(TextShaper.detectBaseDirection("١٢ABC") == .ltr)
    #expect(TextShaper.detectBaseDirection("\u{2068}א\nא") == .ltr)
    #expect(TextShaper.detectBaseDirection("\u{10D40}א") == .rtl)
  }

  @Test("P1 resets at paragraph separators; L1 and L2 operate on each actual line")
  func paragraphAndLineBoundaries() throws {
    let result = layout("A\nאב 12", width: 300)
    try #require(result.lines.count == 2)
    let rtl = result.lines[1]
    #expect(rtl.baseDirection == .rtl)
    #expect(abs(rtl.originX + rtl.width - 300) < 0.001)
    #expect(rtl.glyphs.map(\.cluster) == [7, 8, 6, 4, 2])
    let y = result.lines[0].lineHeight + rtl.lineHeight * 0.5
    #expect(result.hitTest(point: SIMD2(0, y)) == 7)
    #expect(result.hitTest(point: SIMD2(330, y)) == rtl.byteRange.lowerBound)
    let hard = layout("A\u{2028}אב 12", width: 300)
    #expect(hard.lines.map(\.baseDirection) == [.ltr, .ltr])
    let wrapped = layout("A אב 12 B", width: layout("A אב").width + 0.5)
    try #require(wrapped.lines.count >= 2)
    #expect(wrapped.lines[0].glyphs.map(\.cluster) == [0, 1, 4, 2])
    #expect(wrapped.lines[1].glyphs.prefix(2).map(\.cluster) == [7, 8])
    let separators = try #require(layout("א \tב", direction: .ltr).lines.first)
    #expect(separators.glyphs.map(\.direction) == [.rtl, .ltr, .ltr, .rtl])
  }

  @Test("Pure Swift substitutes bracket mirrors before font lookup at odd levels")
  func pairedBrackets() throws {
    let face = BundledFonts.interRegular
    let glyphs = try #require(layout("א(ב)").lines.first?.glyphs)
    #expect(glyphs.map(\.cluster) == [5, 3, 2, 0])
    #expect(glyphs.first?.glyphID == face.glyphID(for: "("))
    #expect(glyphs.first { $0.cluster == 2 }?.glyphID == face.glyphID(for: ")"))
    #expect(BidiData.mirrors.count == 428)
    #expect(BidiData.brackets.count == 128)
  }

  @Test("Oversized clusters stay whole across line wrapping, spans, caret stops and selection")
  func extendedClusters() throws {
    let samples = [
      "a\u{0301}", "ש\u{05B0}", "क्षि",
      "\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F467}",
      "e" + String(repeating: "\u{301}", count: 150),
    ]
    for sample in samples {
      let end = sample.utf8.count
      let result = layout(
        sample + "X", width: 0.1, spans: [TextSpan(range: 1..<end, underline: true)])
      try #require(result.lines.count == 2, "\(sample)")
      let line = result.lines[0]
      #expect(line.byteRange == 0..<end)
      #expect(line.glyphs.allSatisfy { $0.cluster == 0 })
      #expect(line.glyphs.reduce(0) { $0 + $1.byteLength } == end)
      #expect(result.caretRect(forByteOffset: 1) == result.caretRect(forByteOffset: 0))
      #expect(result.selectionRects(for: 1..<end) == result.selectionRects(for: 0..<end))
      for part: Float in [0.2, 0.8] {
        let hit = result.hitTest(point: SIMD2(line.originX + part * line.width, 1))
        #expect(hit == 0 || hit == end)
      }
    }
    #expect(MemoryLayout<ShapedGlyph>.stride <= 56)
  }

  private struct MarkLoader: HarfBuzzLoader {
    let isAvailable = true
    let supportsVariations = true

    func shape(
      text: String, fontSpan: Span<UInt8>, faceIndex: UInt32, direction: TextDirection,
      cacheKey: UInt64?, variations: [(tag: UInt32, value: Float)], features: FontFeatureSet
    ) -> [HarfBuzzShapedGlyph]? {
      if text == "कि" {
        return [
          HarfBuzzShapedGlyph(
            glyphID: 21, cluster: 0, xAdvance: 250, yAdvance: 0, xOffset: 0, yOffset: 0),
          HarfBuzzShapedGlyph(
            glyphID: 22, cluster: 0, xAdvance: 500, yAdvance: 0, xOffset: 0, yOffset: 0),
        ]
      }
      if text == "A" {
        return [
          HarfBuzzShapedGlyph(
            glyphID: 20, cluster: 0, xAdvance: 500,
            yAdvance: 0, xOffset: 250, yOffset: 0)
        ]
      }
      guard text == "ب\u{064E}ب", direction == .rtl else { return nil }
      return [
        HarfBuzzShapedGlyph(
          glyphID: 10, cluster: 4, xAdvance: 500, yAdvance: 0, xOffset: 0, yOffset: 0),
        HarfBuzzShapedGlyph(
          glyphID: 11, cluster: 0, xAdvance: 0, yAdvance: 0, xOffset: 80, yOffset: 90),
        HarfBuzzShapedGlyph(
          glyphID: 12, cluster: 0, xAdvance: 500, yAdvance: 0, xOffset: 0, yOffset: 0),
      ]
    }
  }

  @Test("Navigation and highlights use the typographic pen, not a shifted glyph origin")
  func shiftedInk() throws {
    let layout = layout("A", backend: HarfBuzzShaperBackend(loader: MarkLoader()))
    let glyph = try #require(layout.lines.first?.glyphs.first)
    #expect(glyph.x > 0)
    #expect(layout.caretRect(forByteOffset: 0).x == 0)
    #expect(layout.caretRect(forByteOffset: 1).x == glyph.advance)
    #expect(layout.selectionRects(for: 0..<1).first?.minX == 0)
    #expect(layout.characterByteOffset(at: SIMD2(0.1, 1)) == 0)
    #expect(layout.hitTest(point: SIMD2(glyph.advance * 0.6, 1)) == 1)
  }

  @Test("Swift tracking leaves a mark attached and spaces a multi-advance grapheme only once")
  func swiftTracking() throws {
    let face = BundledFonts.interRegular
    // q + acute has no precomposed form, so the mark remains a separate glyph.
    for sample in ["q\u{0301}", "कि"] {
      let plain = TextShaper.shape(text: sample, style: TextStyle(fontSize: 20), face: face)
      let spaced = TextShaper.shape(
        text: sample, style: TextStyle(fontSize: 20, letterSpacing: 3), face: face)
      let a = try #require(plain.runs.first)
      let b = try #require(spaced.runs.first)
      try #require(a.glyphs.count == 2 && b.glyphs.count == 2)
      #expect(abs(b.totalAdvance - a.totalAdvance - 3) < 0.001)
      let x = a.glyphs[0].xAdvance + a.glyphs[1].xOffset
      let trackedX = b.glyphs[0].xAdvance + b.glyphs[1].xOffset
      #expect(abs(trackedX - x) < 0.001)
      let direct = PureSwiftShaperBackend().shapeRun(
        ShapingRunRequest(text: sample, fontSize: 20, letterSpacing: 3), face: face)
      #expect(direct.map(\.xAdvance) == b.glyphs.map(\.xAdvance))
    }
  }

  @Test("HarfBuzz retains intra-cluster mark order through logical wrapping and L2")
  func harfBuzzMarks() throws {
    let result = layout("ب\u{064E}ب", backend: HarfBuzzShaperBackend(loader: MarkLoader()))
    let glyphs = try #require(result.lines.first?.glyphs)
    #expect(glyphs.map(\.glyphID) == [10, 11, 12])
    #expect(glyphs.map(\.cluster) == [4, 0, 0])
    #expect(glyphs.map(\.byteLength) == [2, 4, 0])
    #expect(result.caretRect(forByteOffset: 2) == result.caretRect(forByteOffset: 0))
  }

  @Test("HarfBuzz guesses scripts independently and spaces the advancing glyph in a cluster")
  func scriptsAndSpacing() {
    let backend = HarfBuzzShaperBackend(loader: MarkLoader())
    let face = BundledFonts.interRegular
    let indic = backend.shapeRun(
      ShapingRunRequest(text: "Aकि", baseClusterOffset: 10, fontSize: 20), face: face)
    #expect(indic.map(\.glyphID) == [20, 21, 22])
    #expect(indic.map(\.cluster) == [10, 11, 11])
    #expect(indic.map(\.byteLength) == [1, 6, 0])
    let tracked = backend.shapeRun(
      ShapingRunRequest(text: "Aकि", fontSize: 20, letterSpacing: 3), face: face)
    #expect(zip(indic, tracked).map { $1.xAdvance - $0.xAdvance } == [3, 0, 3])
    let plain = ShapingRunRequest(text: "ب\u{064E}ب", direction: .rtl, fontSize: 20)
    var spaced = plain
    spaced.letterSpacing = 3
    let a = backend.shapeRun(plain, face: face)
    let b = backend.shapeRun(spaced, face: face)
    #expect(zip(a, b).map { $1.xAdvance - $0.xAdvance } == [0, 3, 3])
  }

  @Test("A head ellipsis never becomes part of a retained HarfBuzz mark cluster")
  func truncatedMarks() throws {
    var system = TextSystem(shaperBackend: HarfBuzzShaperBackend(loader: MarkLoader()))
    let style = TextStyle(fontSize: 20, maxLines: 1, truncationMode: .head)
    let result = system.layout(text: "ب\u{064E}ب\nX", style: style)
    let line = try #require(result.lines.first)
    #expect(line.wasTruncated)
    #expect(line.glyphs.prefix(3).map(\.glyphID) == [10, 11, 12])
    let candidate = line.glyphs.first(where: \.isSynthetic)
    let ellipsis = try #require(candidate)
    #expect(ellipsis.byteLength == 0)
    let point = SIMD2(ellipsis.x + ellipsis.advance * 0.5, line.lineHeight * 0.5)
    #expect(result.characterByteOffset(at: point) == nil)
    let mark = try #require(result.selectionRects(for: 0..<4).first)
    #expect(abs(mark.maxX - ellipsis.x) < 0.01)
  }

  @Test("Arabic joining, zero-width non-joiner, ligatures, and mark attachment survive L2")
  func arabicShaping() throws {
    let face = try SFNTParser.parse(Phase39OpenTypeFixtures.buildArabicShapingTTF())
    let gid = Phase39OpenTypeFixtures.ArabicGID.self
    let joined = try #require(layout("ببب", face: face).lines.first)
    #expect(
      joined.glyphs.map(\.glyphID) == [gid.behFina, gid.behMedi, gid.behInit].map(UInt32.init))
    let broken = try #require(layout("ب\u{200C}ب", face: face).lines.first)
    #expect(broken.glyphs.map(\.glyphID) == [UInt32(gid.behIsol), UInt32(gid.behIsol)])
    let marked = layout("ل\u{064E}ا", width: 1, face: face)
    try #require(marked.lines.count == 1)
    let glyphs = marked.lines[0].glyphs
    try #require(glyphs.count == 2)
    #expect(glyphs.map(\.cluster) == [0, 0])
    #expect(glyphs.map(\.glyphID) == [UInt32(gid.fatha), UInt32(gid.lamAlefIsol)])
    #expect(abs(glyphs[0].x - glyphs[1].x - 6.2) < 0.05)
    #expect(marked.caretRect(forByteOffset: 2) == marked.caretRect(forByteOffset: 0))
  }
}
