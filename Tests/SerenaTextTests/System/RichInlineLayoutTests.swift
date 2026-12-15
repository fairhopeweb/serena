import SerenaCore
import Testing

@testable import SerenaText

@Suite("Inline metrics, fragments and cache reuse")
struct RichInlineLayoutTests {
  @Test("Hover and foreground changes reuse both tiers while returning updated paint")
  func repaint() throws {
    var system = TextSystem()
    let text = "abc"
    var style = TextStyle()
    var span = TextSpan(range: 1..<2, color: .white)
    let initial = system.layout(text: text, spans: [span], style: style)
    let initialRect = try #require(initial.inlineFragments.first?.rect)
    span.color = .black
    span.underline = true
    span.strikethrough = true
    span.background = .init(fill: .white, hoverFill: .black, verticalPadding: 4)
    style.color = .white
    let updated = system.layout(text: text, spans: [span], style: style)
    let glyphs = try #require(updated.lines.first?.glyphs)
    #expect(glyphs.map(\.color) == [.white, .black, .white])
    #expect(glyphs[1].underline && glyphs[1].strikethrough)
    let rect = try #require(updated.inlineFragments.first?.rect)
    #expect(rect.y == initialRect.y - 4 && rect.w == initialRect.w + 8)
    span.background?.hoverFill = .white
    let hovered = system.layout(text: text, spans: [span], style: style)
    #expect(hovered.lines == updated.lines)
    let shaped = system.shape(text: text, spans: [span], style: style)
    #expect(shaped.runs.map(\.color) == [.white, .black, .white])
    #expect(system.stats.shapeHits == 1)
    #expect(system.stats.shapeMisses == 1)
    #expect(system.stats.layoutHits == 2)
    #expect(system.stats.layoutMisses == 1)
    span.fontFamily = "SerenaMono"
    let changed = system.layout(text: text, spans: [span], style: style)
    #expect(changed.lines[0].glyphs[1].faceID == BundledFonts.jetBrainsMonoRegular.faceID)
    #expect(system.stats.shapeMisses == 2)
    #expect(system.stats.layoutMisses == 2)
  }

  @Test("Horizontal insets reserve both sides, and a centered image owns its true ink box")
  func attachment() throws {
    var system = TextSystem(fontResolutionPolicy: .asyncNonBlocking)
    let text = "a\u{FFFC}Ab"
    let style = TextStyle(fontSize: 20)
    let chip = TextSpan(
      range: 1..<5, layoutInsets: .init(leading: 6, trailing: 4), keepTogether: true,
      attachment: .init(
        id: 27, width: 18, ascent: 40, descent: 5, baselineAlignment: .xHeightCentered)
    )
    let layout = system.layout(text: text, spans: [chip], style: style)
    let line = try #require(layout.lines.first)
    let fragment = try #require(layout.inlineFragments.first)
    let box = try #require(fragment.attachmentRect)
    #expect(fragment.attachmentID == 27)
    #expect(box.x == fragment.rect.x + 6)
    #expect(box.z == 18 && box.w == 45)
    #expect(line.glyphs[2].x == box.x + 18)
    #expect(abs(line.glyphs[3].x - fragment.rect.x - fragment.rect.z) < 0.001)
    let label = system.measure(text: "A", style: style)
    #expect(abs(fragment.rect.z - (6 + 18 + label.x + 4)) < 0.001)
    let metrics = BundledFonts.interRegular.metrics
    let center = metrics.xHeight * metrics.scale(forFontSize: style.fontSize) / 2
    #expect(abs(box.y + box.w / 2 - (line.baselineY - center)) < 0.001)
    #expect(line.lineHeight >= box.w)
    #expect(system.drainPendingSystemFontLoads().isEmpty)
    var fragments: [TextInlineFragment] = []
    let instances = system.emitInstances(
      text: text, spans: [chip], style: style, colorGlyphSink: nil,
      inlineFragmentSink: { fragments = $0 })
    #expect(instances.count == 3)
    #expect(fragments == layout.inlineFragments)
    #expect(system.stats.layoutMisses == 2)
    #expect(system.stats.layoutHits == 1)
  }

  @Test("Attachment and zero-width space break locally and never trigger script fallback")
  func controls() {
    var system = TextSystem(fontResolutionPolicy: .asyncNonBlocking)
    let text = "a\u{FFFC}b\u{200B}c"
    let shaped = system.shape(text: text)
    #expect(shaped.breakOpportunities.map(\.byteOffset) == [1, 4, 8])
    let controls = system.emitInstances(text: "\u{200B}\u{FFFC}")
    #expect(controls.isEmpty)
    #expect(system.drainPendingSystemFontLoads().isEmpty)
  }

  @Test("A keep-together span stays intact even under emergency wrapping")
  func atomic() {
    for optimal in [false, true] {
      var system = TextSystem()
      let span = TextSpan(range: 1..<8, keepTogether: true)
      let text = "Xa b-c dY"
      let style = TextStyle(useKnuthPlass: optimal)
      let shaped = system.shape(text: text, spans: [span], style: style)
      #expect(shaped.breakOpportunities.map(\.byteOffset) == [1, 8])
      let layout = system.layout(text: text, spans: [span], style: style, maxWidth: 25)
      #expect(layout.lines.map(\.byteRange) == [0..<1, 1..<8, 8..<9])
      #expect(layout.inlineFragments.count == 1)
      #expect(layout.width > 25)
      #expect(!layout.wasTruncated)
    }
  }

  @Test("Independent inline truncation preserves siblings and a tail chip's leading attachment")
  func limits() throws {
    var system = TextSystem()
    let prefix = "A "
    let chip = "\u{FFFC}" + String(repeating: "a long URL ", count: 8)
    let tag = String(repeating: "project", count: 10)
    let chipStart = prefix.utf8.count
    let tagStart = chipStart + chip.utf8.count + 1
    let text = prefix + chip + " " + tag + " B"
    let spans = [
      TextSpan(
        range: chipStart..<(tagStart - 1), layoutInsets: .init(leading: 6, trailing: 6),
        keepTogether: true, maxInlineWidth: 260, attachment: .init(id: 7, width: 16, ascent: 14)),
      TextSpan(
        range: tagStart..<(tagStart + tag.utf8.count), maxInlineWidth: 100,
        truncationMode: .middle),
      TextSpan(range: (text.utf8.count - 1)..<text.utf8.count),
    ]
    let layout = system.layout(text: text, spans: spans)
    #expect(layout.lines.count == 1 && layout.wasTruncated)
    let glyphs = try #require(layout.lines.first?.glyphs)
    #expect(glyphs.filter(\.isSynthetic).count == 2)
    #expect(glyphs.last?.cluster == text.utf8.count - 1)
    #expect(glyphs.contains { $0.cluster == tagStart })
    #expect(glyphs.contains { $0.cluster == tagStart + tag.utf8.count - 1 })
    #expect(layout.inlineFragments.map(\.wasTruncated) == [true, true, false])
    #expect(layout.inlineFragments.first?.attachmentID == 7)
    #expect(layout.inlineFragments[0].rect.z <= 260)
    #expect(layout.inlineFragments[1].rect.z <= 100)
    let measurement = TextMeasurer().measure(text, spans: spans)
    #expect(measurement.wasTruncated)
    #expect(measurement.width == layout.width)
    #expect(measurement.firstBaseline == layout.firstBaseline)
  }

  @Test("Mixed faces contribute independent line metrics and uncached families schedule loads")
  func metrics() throws {
    var builder = SFNTTestBuilder()
    builder.familyName = "Tall"
    builder.ascender = 1700
    builder.descender = -600
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 65, advanceWidth: 500, lsb: 0, spec: .empty),
    ]
    let tall = try SFNTParser.parse(builder.build())
    var system = TextSystem(
      fontResolutionPolicy: .asyncNonBlocking, systemFontCatalog: .init(searchDirectories: []))
    let spans = [TextSpan(range: 1..<2, fontSize: 20, fontFamily: "Tall")]
    _ = system.layout(text: "aA", spans: spans)
    let ticket = try #require(system.drainPendingSystemFontLoads().first)
    #expect(ticket.request == .family(name: "Tall", weight: .regular, style: .normal))
    let accepted = system.completeSystemFontLoad(ticket, face: tall)
    #expect(accepted)
    let layout = system.layout(text: "aA", spans: spans)
    let line = try #require(layout.lines.first)
    #expect(line.glyphs.last?.faceID == tall.faceID)
    #expect(line.ascent == 34)
    #expect(line.descent == 12)
    #expect(line.lineHeight >= line.ascent + line.descent)
  }

  @Test("Inline ellipses retain the hidden UTF-8 range, padding and caret stops")
  func inlineElisionSelection() throws {
    var system = TextSystem()
    let text = "prefix " + String(repeating: "é🐟", count: 10)
    let range = 7..<text.utf8.count
    let insets = HorizontalInsets(leading: 5, trailing: 6)
    for mode in TruncationMode.allCases {
      let span = TextSpan(
        range: range, layoutInsets: insets, keepTogether: true, maxInlineWidth: 100,
        truncationMode: mode)
      let layout = system.layout(text: text, spans: [span])
      let fragment = try #require(layout.inlineFragments.first)
      let line = try #require(layout.lines.first)
      let candidate = line.glyphs.first(where: \.isSynthetic)
      let ellipsis = try #require(candidate)
      #expect(ellipsis.byteLength > 0)
      #expect(line.byteRange == 0..<text.utf8.count)
      let selection = layout.selectionRects(for: range)
      #expect(selection.count == 1)
      let rect = try #require(selection.first)
      #expect(abs(rect.x - fragment.rect.x) < 0.001)
      #expect(abs(rect.width - fragment.rect.z) < 0.001)
      #expect(abs(layout.caretRect(forByteOffset: range.upperBound).x - rect.maxX) < 0.001)
      let cells = Array(TextLayout.ClusterCursor(line))
      #expect(cells.dropFirst().map(\.byteStart) == cells.dropLast().map(\.byteEnd))
    }
  }

  @Test("A lone inline ellipsis provides a complete cell for hit testing and selection")
  func ellipsisOnly() throws {
    var system = TextSystem()
    let text = "abcdefghijk"
    let range = 0..<text.utf8.count
    let ellipsis = system.measure(text: "…").x
    let span = TextSpan(
      range: range, layoutInsets: .init(leading: 5, trailing: 6), maxInlineWidth: ellipsis + 11)
    let layout = system.layout(text: text, spans: [span])
    let line = try #require(layout.lines.first)
    #expect(line.glyphs.count == 1)
    #expect(line.glyphs.first?.glyphID == BundledFonts.interRegular.glyphID(for: "…"))
    #expect(layout.characterByteOffset(at: SIMD2(layout.width / 2, 1)) == 0)
    #expect(layout.hitTest(point: SIMD2(1, 1)) == range.lowerBound)
    #expect(layout.hitTest(point: SIMD2(layout.width - 1, 1)) == range.upperBound)
    #expect(layout.selectionRects(for: range).first?.width == layout.width)
  }
}
