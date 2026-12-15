import Testing

@testable import SerenaText

@Suite("Feature overrides in the Swift and HarfBuzz shapers")
struct FontFeatureTests {
  @Test("OpenType feature order, replacement and removal preserve shape key identity")
  func sorted() {
    var features: FontFeatureSet = ["tnum": 1, "calt": 1, "liga": 0, "calt": 0]
    let ordered: FontFeatureSet = ["calt": 0, "liga": 0, "tnum": 1]
    #expect(features == ordered)
    #expect(Set([features, ordered]).count == 1)
    #expect(features.entry(0).tag == OpenTypeTag.calt)
    #expect(features["liga"] == 0)
    #expect(MemoryLayout<HBFeatureC>.stride == 16)
    features["liga"] = nil
    features["bad"] = 1
    #expect(features.count == 2)
    #expect(features["liga"] == nil)
    #expect(features["tnum"] == 1)
  }

  @Test("GSUB disables ligatures and applies one-based alternate indices")
  func alternate() throws {
    let font = try SFNTParser.parse(Phase39OpenTypeFixtures.buildLatinLigatureAndExtensionTTF())
    let backend = PureSwiftShaperBackend()
    var request = ShapingRunRequest(text: "fiy", fontSize: 20)
    #expect(backend.shapeRun(request, face: font).map(\.glyphID) == [6, 10])
    request.fontFeatures = ["liga": 0, "calt": 2]
    #expect(backend.shapeRun(request, face: font).map(\.glyphID) == [1, 2, 4])
    request.fontFeatures = ["calt": .max]
    #expect(backend.shapeRun(request, face: font).map(\.glyphID) == [6, 9])
  }

  @Test("Switching off Arabic rlig and mark affects their respective stages")
  func arabic() throws {
    let font = try SFNTParser.parse(Phase39OpenTypeFixtures.buildArabicShapingTTF())
    let backend = PureSwiftShaperBackend()
    var request = ShapingRunRequest(text: "لَا", direction: .rtl, fontSize: 20)
    #expect(backend.shapeRun(request, face: font).count == 2)
    request.fontFeatures = ["mark": 0]
    let unpositioned = backend.shapeRun(request, face: font)
    #expect(unpositioned.count == 2)
    #expect(unpositioned.last?.xOffset == 0)
    #expect(unpositioned.last?.yOffset == 0)
    request.fontFeatures = ["rlig": 0]
    #expect(backend.shapeRun(request, face: font).count == 3)
  }

  @Test("Run features override defaults per span and disable GPOS kerning")
  func runs() throws {
    let face = BundledFonts.interRegular
    var system = TextSystem()
    let base = system.layout(text: "AV")
    let style = TextStyle(fontFeatures: ["kern": 0, "calt": 0])
    let disabled = system.layout(text: "AV", style: style)
    #expect(disabled.width > base.width)
    let active = TextSpan(range: 2..<4, fontFeatures: ["calt": 1])
    let layout = system.layout(text: "->->", spans: [active], style: style)
    let line = try #require(layout.lines.first)
    #expect(line.glyphs.map(\.glyphID) == ["-", ">", "→"].map { face.glyphID(for: $0) })
    #expect(system.stats.shapeMisses == 3)
  }

  @Test("Simple kerning table follows the same feature override")
  func kern() throws {
    var builder = SFNTTestBuilder()
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 65, advanceWidth: 500, lsb: 0, spec: .empty),
    ]
    builder.kernPairs = [(1, 1, -100)]
    let face = try SFNTParser.parse(builder.build())
    let backend = PureSwiftShaperBackend()
    var request = ShapingRunRequest(text: "AA", fontSize: 20)
    #expect(backend.shapeRun(request, face: face).first?.xAdvance == 8)
    request.fontFeatures = ["kern": 0]
    #expect(backend.shapeRun(request, face: face).first?.xAdvance == 10)
  }
}
