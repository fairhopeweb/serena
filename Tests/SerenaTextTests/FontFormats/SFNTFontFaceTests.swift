import SerenaText
import Testing

@Suite("SFNT face ownership through text measurement and shaping")
struct SFNTFontFaceTests {
  @Test("First label measurement resolves Inter and shaping returns from bundled fallback")
  func bundledLabelMeasurement() throws {
    var system = TextSystem()
    let style = TextStyle()
    let measured = system.measureWithBaselines(text: "Browse", style: style, maxWidth: 200)
    let baseline = try #require(measured.firstBaseline)
    #expect(measured.size.x > 0 && measured.size.x <= 200)
    #expect(baseline > 0 && baseline < measured.size.y)

    let primary = system.resolveFont(for: style)
    let fallback = BundledFonts.jetBrainsMonoRegular
    #expect(primary.faceID == BundledFonts.interRegular.faceID)
    let label = system.shape(text: "Browse", style: style).runs.flatMap(\.glyphs)
    #expect(label.allSatisfy { $0.faceID == primary.faceID })
    // Expected glyphs from the bundled Inter Regular format 12 cmap.
    #expect(label.map(\.glyphID) == [65, 852, 790, 984, 871, 614])

    #expect(primary.glyphID(for: "─") == 0)
    let glyphs = system.shape(text: "B─B", style: style).runs.flatMap(\.glyphs)
    #expect(glyphs.map(\.faceID) == [primary.faceID, fallback.faceID, primary.faceID])
    #expect(glyphs.map(\.glyphID) == [65, fallback.glyphID(for: "─"), 65])
  }

  @Test("Registered format 4 and 12 faces outlive their input spans across run resolution")
  func registeredFaces() throws {
    var system = TextSystem()
    system.registerFont(try makeFace(family: "BMP", scalar: 0x42))
    system.registerFallbackFont(try makeFace(family: "Supplementary", scalar: 0x1F680))
    let style = TextStyle(fontFamily: "BMP")
    let text = "B\u{1F680}B"
    let measured = system.measureWithBaselines(text: text, style: style)
    #expect(measured.size.x > 0)
    let glyphs = system.shape(text: text, style: style).runs.flatMap(\.glyphs)
    #expect(glyphs.map(\.glyphID) == [1, 1, 1])
    let families = glyphs.compactMap { system.fontFace(forID: $0.faceID)?.familyName }
    #expect(families == ["BMP", "Supplementary", "BMP"])
  }

  private func makeFace(family: String, scalar: UInt32) throws -> SFNTFontFace {
    var builder = SFNTTestBuilder()
    builder.familyName = family
    builder.useCmapFormat12 = scalar > 0xFFFF
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: scalar, advanceWidth: 600, lsb: 0, spec: .empty),
    ]
    let bytes = builder.build()
    return try SFNTParser.parse(bytes.span)
  }
}
