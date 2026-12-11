import SerenaCore
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@Suite("Phase 32 — Text Baselines, U+2026 Truncation, MinimumScaleFactor, & BaselineOffset")
struct Phase32TextTypographyTests {
  @Test("U+2026 truncation supports .tail, .head, and .middle on single- and multi-line layouts")
  func unicodeEllipsisHeadMiddleTailTruncation() throws {
    var system = TextSystem()
    let face = system.resolveFont(for: TextStyle(fontFamily: "Inter", fontSize: 16))
    let ellipsisGID = face.glyphID(for: "\u{2026}")
    #expect(ellipsisGID != 0)

    let text = "/Users/developer/workspace/serena/Sources/SerenaUI/LayoutContainers.swift"

    let tail = system.layout(
      text: text,
      style: TextStyle(fontFamily: "Inter", fontSize: 16, maxLines: 1, truncationMode: .tail),
      maxWidth: 160
    )
    #expect(tail.wasTruncated && tail.lines.count == 1)
    #expect(tail.lines[0].width <= 160.1)
    #expect(tail.lines[0].glyphs.last?.glyphID == ellipsisGID)
    #expect(tail.lines[0].glyphs.first?.cluster == 0)

    let head = system.layout(
      text: text,
      style: TextStyle(fontFamily: "Inter", fontSize: 16, maxLines: 1, truncationMode: .head),
      maxWidth: 160
    )
    #expect(head.wasTruncated && head.lines.count == 1)
    #expect(head.lines[0].width <= 160.1)
    #expect(head.lines[0].glyphs.first?.glyphID == ellipsisGID)
    let lastHeadCluster = try #require(head.lines[0].glyphs.last?.cluster)
    #expect(lastHeadCluster >= text.utf8.count - 2)

    let middle = system.layout(
      text: text,
      style: TextStyle(fontFamily: "Inter", fontSize: 16, maxLines: 1, truncationMode: .middle),
      maxWidth: 180
    )
    #expect(middle.wasTruncated && middle.lines.count == 1)
    #expect(middle.lines[0].width <= 180.1)
    let midIdx = try #require(middle.lines[0].glyphs.firstIndex { $0.glyphID == ellipsisGID })
    #expect(midIdx > 0 && midIdx < middle.lines[0].glyphs.count - 1)
    #expect(middle.lines[0].glyphs.first?.cluster == 0)
    let midLastCluster = try #require(middle.lines[0].glyphs.last?.cluster)
    #expect(midLastCluster >= text.utf8.count - 2)

    // Multi-line .head and .middle preserve exact line count and emit U+2026.
    let para = "Alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron"
    let headMulti = system.layout(
      text: para,
      style: TextStyle(fontFamily: "Inter", fontSize: 16, maxLines: 2, truncationMode: .head),
      maxWidth: 120
    )
    #expect(headMulti.wasTruncated && headMulti.lines.count == 2)
    #expect(headMulti.lines[0].glyphs.first?.glyphID == ellipsisGID)
    #expect(headMulti.lines[0].width <= 120.1)

    let midMulti = system.layout(
      text: para,
      style: TextStyle(fontFamily: "Inter", fontSize: 16, maxLines: 2, truncationMode: .middle),
      maxWidth: 120
    )
    #expect(midMulti.wasTruncated && midMulti.lines.count == 2)
    #expect(midMulti.lines[0].glyphs.contains { $0.glyphID == ellipsisGID })
    #expect(midMulti.lines[0].width <= 120.1)
  }

  @Test("Fallback to ASCII '...' when font lacks U+2026 and UTF-8 cluster boundaries stay intact")
  func asciiFallbackAndClusterSafety() throws {
    var builder = SFNTTestBuilder()
    builder.familyName = "NoEllipsisFace"
    let box = SFNTColorTestHelper.rectPts(50, 0, 550, 700)
    var glyphs: [SFNTTestBuilder.GlyphEntry] = [
      .init(scalar: nil, advanceWidth: 600, lsb: 0, spec: .empty)
    ]
    for code in UInt32(0x20)...UInt32(0x7E) {
      glyphs.append(
        .init(
          scalar: code,
          advanceWidth: 600,
          lsb: 0,
          spec: code == 0x20 ? .empty : .simple(contours: box)
        )
      )
    }
    builder.glyphs = glyphs
    let noEllipsisFace = try SFNTParser.parse(builder.build())

    var system = TextSystem()
    system.registerFont(noEllipsisFace)
    let style = TextStyle(
      fontFamily: "NoEllipsisFace",
      fontSize: 16,
      maxLines: 1,
      truncationMode: .tail
    )
    let face = system.resolveFont(for: style)
    #expect(face.glyphID(for: "\u{2026}") == 0)
    let dotGID = face.glyphID(for: ".")
    let layout = system.layout(
      text: "Fallback ellipsis verification text",
      style: style,
      maxWidth: 100
    )
    #expect(layout.wasTruncated && layout.lines.count == 1)
    #expect(layout.lines[0].glyphs.suffix(3).map(\.glyphID) == [dotGID, dotGID, dotGID])

    // Multi-byte UTF-8 middle truncation never splits a scalar cluster boundary.
    var bundled = TextSystem()
    let utf8Text = "caf\u{00E9} \u{00FC}ber na\u{00EF}ve r\u{00E9}sum\u{00E9} fianc\u{00E9}e"
    let midUTF8 = bundled.layout(
      text: utf8Text,
      style: TextStyle(fontFamily: "Inter", fontSize: 16, maxLines: 1, truncationMode: .middle),
      maxWidth: 110
    )
    #expect(midUTF8.wasTruncated && midUTF8.lines.count == 1)
    for glyph in midUTF8.lines[0].glyphs where glyph.byteLength > 0 {
      #expect(glyph.cluster >= 0 && glyph.cluster + Int(glyph.byteLength) <= utf8Text.utf8.count)
    }
  }

  @Test("minimumScaleFactor shrinks font size to fit before truncating and respects minimum bound")
  func minimumScaleFactorBinarySearchAndFallback() throws {
    var system = TextSystem()
    let text = "Meeting starts at 10:42 AM"
    let fullWidth = system.measure(
      text: text,
      style: TextStyle(fontFamily: "Inter", fontSize: 20, maxLines: 1)
    ).x
    let targetWidth = fullWidth * 0.72

    // Without minimumScaleFactor, text truncates at 20pt.
    let unscaled = system.layout(
      text: text,
      style: TextStyle(fontFamily: "Inter", fontSize: 20, maxLines: 1, minimumScaleFactor: 1.0),
      maxWidth: targetWidth
    )
    #expect(unscaled.wasTruncated)

    // With minimumScaleFactor 0.5, binary search finds a size in [10, 20) fitting untruncated.
    let scaled = system.layout(
      text: text,
      style: TextStyle(fontFamily: "Inter", fontSize: 20, maxLines: 1, minimumScaleFactor: 0.5),
      maxWidth: targetWidth
    )
    #expect(!scaled.wasTruncated)
    #expect(scaled.width <= targetWidth + 0.5)
    let scaledFontSize = try #require(scaled.lines.first?.glyphs.first?.fontSize)
    #expect(scaledFontSize >= 10.0 && scaledFontSize < 20.0)

    // If even at minimumScaleFactor text cannot fit, it falls back to truncating at the min size.
    let tooNarrow = system.layout(
      text: text,
      style: TextStyle(fontFamily: "Inter", fontSize: 20, maxLines: 1, minimumScaleFactor: 0.6),
      maxWidth: fullWidth * 0.30
    )
    #expect(tooNarrow.wasTruncated)
    let minFontSize = try #require(tooNarrow.lines.first?.glyphs.first?.fontSize)
    #expect(abs(minFontSize - 12.0) < 0.05)

    // Sanitization clamps invalid/non-finite scale factors safely.
    #expect(TextStyle(minimumScaleFactor: .nan).minimumScaleFactor == 1.0)
    #expect(TextStyle(minimumScaleFactor: -0.5).minimumScaleFactor == 1.0)
    #expect(TextStyle(minimumScaleFactor: 0.01).minimumScaleFactor == 0.05)
    #expect(TextStyle(minimumScaleFactor: 2.0).minimumScaleFactor == 1.0)
  }

  @Test("baselineOffset shifts emitted glyph quads and measureWithBaselines exposes real baselines")
  func baselineOffsetAndMeasureWithBaselines() throws {
    var system = TextSystem()
    let baseStyle = TextStyle(fontFamily: "Inter", fontSize: 18, baselineOffset: 0.0)
    let raisedStyle = TextStyle(fontFamily: "Inter", fontSize: 18, baselineOffset: 6.0)
    let loweredStyle = TextStyle(fontFamily: "Inter", fontSize: 18, baselineOffset: -4.0)

    let single = system.measureWithBaselines(text: "Hello", style: baseStyle)
    let firstSingle = try #require(single.firstBaseline)
    let lastSingle = try #require(single.lastBaseline)
    #expect(firstSingle > 0 && firstSingle < single.size.y)
    #expect(abs(firstSingle - lastSingle) < 0.01)

    let multi = system.measureWithBaselines(
      text: "First line of text\nSecond line of text",
      style: baseStyle
    )
    let firstMulti = try #require(multi.firstBaseline)
    let lastMulti = try #require(multi.lastBaseline)
    #expect(lastMulti > firstMulti + 12.0)

    let empty = system.measureWithBaselines(text: "", style: baseStyle)
    #expect(empty.firstBaseline == nil && empty.lastBaseline == nil)

    let baseInstances = system.emitInstances(text: "Ag", style: baseStyle, origin: .zero)
    let raisedInstances = system.emitInstances(text: "Ag", style: raisedStyle, origin: .zero)
    let loweredInstances = system.emitInstances(text: "Ag", style: loweredStyle, origin: .zero)
    let baseY = try #require(baseInstances.first?.rect.y)
    let raisedY = try #require(raisedInstances.first?.rect.y)
    let loweredY = try #require(loweredInstances.first?.rect.y)
    #expect(abs((baseY - raisedY) - 6.0) < 0.2)
    #expect(abs((loweredY - baseY) - 4.0) < 0.2)

    // characterByteOffset strictly distinguishes glyphs from whitespace margins.
    let hitLayout = system.layout(text: "Alpha Beta", style: baseStyle, maxWidth: 200)
    let firstGlyph = try #require(hitLayout.lines[0].glyphs.first)
    let hitInGlyph = hitLayout.characterByteOffset(
      at: SIMD2(firstGlyph.x + firstGlyph.advance * 0.5, hitLayout.lines[0].lineHeight * 0.5)
    )
    #expect(hitInGlyph == 0)
    #expect(hitLayout.characterByteOffset(at: SIMD2(hitLayout.lines[0].width + 20, 8)) == nil)
    #expect(hitLayout.characterByteOffset(at: SIMD2(-5, 8)) == nil)
  }

  @Test("minimumScaleFactor never scales tiny fonts up and skips scaling on hard-newline overflow")
  func minimumScaleFactorEdgeCases() {
    var system = TextSystem()
    var tiny = TextStyle(fontFamily: "Inter", fontSize: 0.3, maxLines: 1, minimumScaleFactor: 0.5)
    let tinyLayout = system.layout(text: "Very long overflow string", style: tiny, maxWidth: 1.0)
    #expect(tinyLayout.lines.first?.glyphs.first != nil)
    #expect(tinyLayout.height < 2.0)

    tiny.fontSize = 20.0
    tiny.minimumScaleFactor = 0.5
    let hardBreak = system.layout(text: "Line One\nLine Two", style: tiny, maxWidth: nil)
    let baseline = system.layout(
      text: "Line One",
      style: TextStyle(fontFamily: "Inter", fontSize: 20.0, maxLines: 1),
      maxWidth: nil
    )
    #expect(hardBreak.wasTruncated == true)
    #expect(abs(hardBreak.height - baseline.height) < 0.5)
  }
}
