import Testing

@testable import SerenaText

@Suite("Caret affinity, visual movement, and UTF-8 cache identity")
struct BidiCaretTests {
  @Test("The trailing edge of a digit stays next to the digit, not its logical successor")
  func digitAffinity() throws {
    var system = TextSystem()
    let layout = system.layout(text: "A אב 12 B")
    let line = try #require(layout.lines.first)
    let two = try #require(line.glyphs.first { $0.cluster == 8 })
    let hit = layout.hitTestCaret(point: SIMD2(two.x + two.advance * 0.9, line.lineHeight * 0.5))
    #expect(hit == TextCaret(byteOffset: 9, affinity: .upstream))
    let edge = layout.caretRect(for: hit)
    #expect(abs(edge.x - two.x - two.advance) < 0.001)
    #expect(layout.caretRect(forByteOffset: 9).x > edge.x)
    let right = layout.visualCaret(from: hit, movingRight: true)
    #expect(layout.caretRect(for: right).x > edge.x)
    let left = layout.visualCaret(from: right, movingRight: false)
    #expect(abs(layout.caretRect(for: left).x - edge.x) < 0.001)
    #expect(layout.lineEdgeCaret(from: hit, right: true).byteOffset == 11)
    #expect(layout.lineEdgeCaret(from: hit, right: false).byteOffset == 0)
  }

  @Test("Soft line breaks admit two positions for one offset and support arrow navigation")
  func wrappedAffinity() throws {
    var system = TextSystem()
    let style = TextStyle(fontFamily: "JetBrains Mono", fontSize: 20)
    let width = system.layout(text: "ab", style: style).width + 0.1
    let layout = system.layout(text: "abcd", style: style, maxWidth: width)
    try #require(layout.lines.count == 2)
    let first = layout.lines[0]
    let hit = layout.hitTestCaret(point: SIMD2(first.width - 1, first.lineHeight / 2))
    #expect(hit == TextCaret(byteOffset: 2, affinity: .upstream))
    #expect(layout.caretRect(for: hit).y == 0)
    let next = layout.visualCaret(from: hit, movingRight: true)
    #expect(next == TextCaret(byteOffset: 2, affinity: .downstream))
    #expect(layout.caretRect(for: next).y == first.lineHeight)
    #expect(layout.lineRange(for: hit) == 0..<2)
    #expect(layout.lineRange(for: next) == 2..<4)
    #expect(layout.visuallyPrecedes(hit, next))
    #expect(!layout.visuallyPrecedes(next, hit))
    #expect(layout.visualCaret(from: next, movingRight: false) == hit)
    #expect(layout.lineEdgeCaret(from: hit, right: false).byteOffset == 0)
    let below = layout.verticalCaret(from: hit, movingDown: true)
    #expect(below.byteOffset == 4)
    #expect(layout.verticalCaret(from: below, movingDown: false) == hit)
    #expect(layout.verticalCaret(from: hit, movingDown: true, preferredX: 0) == next)
  }

  @Test("Physical margins and vertical movement preserve the outer visual stop")
  func physicalMargins() throws {
    var system = TextSystem()
    let layout = system.layout(text: "A אב\nA אב")
    let line = try #require(layout.lines.first)
    let right = layout.hitTestCaret(point: SIMD2(line.width + 5, line.lineHeight / 2))
    #expect(right == TextCaret(byteOffset: 2))
    #expect(abs(layout.caretRect(for: right).x - line.width) < 0.001)
    #expect(layout.verticalCaret(from: right, movingDown: true).byteOffset == 9)
    let left = TextCaret(byteOffset: 2, affinity: .upstream)
    #expect(layout.visuallyPrecedes(left, right))
    #expect(!layout.visuallyPrecedes(right, left))
    #expect(!layout.visuallyPrecedes(right, right))
    #expect(layout.selectionEdgeCaret(for: 2..<6, right: true) == right)
    #expect(layout.selectionEdgeCaret(for: 2..<6, right: false)?.byteOffset == 6)
    #expect(layout.selectionEdgeCaret(for: 0..<0, right: true) == nil)
  }

  @Test("Long mixed lines index logical stops without enlarging per-glyph storage")
  func longMixedLine() throws {
    var system = TextSystem()
    let layout = system.layout(text: String(repeating: "A אב 12 B ", count: 1_024))
    let line = try #require(layout.lines.first)
    #expect(line.indexedClusters)
    #expect(MemoryLayout<PositionedGlyph>.stride <= 72)
    #expect(MemoryLayout<TextLine>.stride <= 56)
    for i in stride(from: 0, to: line.glyphs.count, by: 37) {
      let glyph = line.glyphs[i]
      let caret = TextCaret(byteOffset: glyph.cluster)
      let x = glyph.direction == .ltr ? glyph.x : glyph.x + glyph.advance
      #expect(abs(layout.caretRect(for: caret).x - x) < 0.01)
      let right = layout.visualCaret(from: caret, movingRight: true)
      #expect(layout.visuallyPrecedes(caret, right) || right == caret)
    }
  }

  @Test("Canonically equivalent strings do not share byte-indexed cache entries")
  func cacheIdentity() throws {
    var system = TextSystem()
    let composed = system.layout(text: "éא")
    let decomposed = system.layout(text: "e\u{0301}א")
    #expect(composed.utf8ByteCount == 4)
    #expect(decomposed.utf8ByteCount == 5)
    #expect(composed.lines.first?.glyphs.last?.cluster == 2)
    #expect(decomposed.lines.first?.glyphs.last?.cluster == 3)
    #expect(system.layout(text: "éא") == composed)
  }

  @Test("Hard paragraphs share one break index and resolve empty lines independently")
  func manyParagraphs() throws {
    var system = TextSystem()
    let layout = system.layout(text: String(repeating: "a\n", count: 2_048), maxWidth: 100)
    #expect(layout.lines.count == 2_049)
    #expect(layout.lines.last?.byteRange == 4_096..<4_096)
    let empty = system.layout(text: "אב\n\n", maxWidth: 100)
    #expect(empty.lines.map(\.baseDirection) == [.rtl, .ltr, .ltr])
    #expect(empty.lines.last?.originX == 0)
  }
}
