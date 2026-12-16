import Testing

@testable import SerenaText

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite("Stable glyph metrics across automatic font discovery")
struct FallbackPriorityTests {
  private func font(_ name: String = "Symbol Coverage", width: UInt16 = 790) -> [UInt8] {
    var builder = SFNTTestBuilder()
    builder.familyName = name
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 0x2500, advanceWidth: 980, lsb: 0, spec: .empty),
      .init(scalar: 0xEABC, advanceWidth: width, lsb: 0, spec: .empty),
    ]
    return builder.build()
  }

  @Test("A missing scalar cannot change an already covered neighbor or rewrap a measured label")
  func discoveredScript() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data(font()).write(to: dir.appendingPathComponent("symbols.ttf"))
    let catalog = SystemFontCatalog(
      searchDirectories: [dir.path(percentEncoded: false)], useFontconfig: false
    )
    var system = TextSystem(fontResolutionPolicy: .synchronous, systemFontCatalog: catalog)
    let width = system.measure(text: "─K").x
    let expected = BundledFonts.jetBrainsMonoRegular.faceID
    let mixed = system.shape(text: "\u{EABC}─").runs.flatMap(\.glyphs)
    try #require(mixed.count == 2)
    #expect(system.fontFace(forID: mixed[0].faceID)?.familyName == "Symbol Coverage")
    #expect(mixed[1].faceID == expected)
    #expect(system.measure(text: "─K").x == width)
    #expect(system.layout(text: "─K", maxWidth: width).lines.count == 1)
  }

  @Test("A span family and a script fallback keep discovery order inside and across paragraphs")
  func mixedSpans() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data(font()).write(to: dir.appendingPathComponent("a.ttf"))
    try Data(font("Named Face", width: 420)).write(to: dir.appendingPathComponent("b.ttf"))
    let catalog = SystemFontCatalog(
      searchDirectories: [dir.path(percentEncoded: false)], useFontconfig: false
    )
    for namedFirst in [false, true] {
      var system = TextSystem(fontResolutionPolicy: .synchronous, systemFontCatalog: catalog)
      let span = TextSpan(range: namedFirst ? 0..<3 : 3..<6, fontFamily: "Named Face")
      let glyphs = system.shape(text: "\u{EABC}\u{EABC}", spans: [span]).runs.flatMap(\.glyphs)
      try #require(glyphs.count == 2)
      let names = glyphs.map { system.fontFace(forID: $0.faceID)?.familyName }
      #expect(names == [namedFirst ? "Named Face" : "Symbol Coverage", "Named Face"])
      let next = try #require(system.shape(text: "\u{EABC}").runs.first?.glyphs.first)
      #expect(next.faceID == glyphs[0].faceID)
      #expect(next.xAdvance == glyphs[0].xAdvance)
    }
  }

  @Test("An asynchronous fallback load honors explicitly registered glyphs")
  func asyncFallback() throws {
    let catalog = SystemFontCatalog(searchDirectories: [], useFontconfig: false)
    var system = TextSystem(fontResolutionPolicy: .asyncNonBlocking, systemFontCatalog: catalog)
    let symbols = try SFNTParser.parse(font())
    _ = system.shape(text: "\u{EABC}")
    let ticket = try #require(system.drainPendingSystemFontLoads().first)
    let installed = system.completeSystemFontLoad(ticket, face: symbols)
    #expect(installed)
    let result = system.shape(text: "─\u{EABC}").runs.flatMap(\.glyphs)
    #expect(result.map(\.faceID) == [BundledFonts.jetBrainsMonoRegular.faceID, symbols.faceID])
    system.registerFont(symbols)
    #expect(system.shape(text: "─").runs.first?.glyphs.first?.faceID == symbols.faceID)
  }

  @Test("Discovery preserves fallback priority and explicit registration can override it")
  func discoveredFamily() throws {
    let face = try SFNTParser.parse(font())
    var system = TextSystem()
    let bundled = BundledFonts.jetBrainsMonoRegular.faceID
    _ = system.registerResolvedFamilyFace(face, forNormalizedFamily: "symbol coverage")
    let explicit = system.shape(text: "─", style: TextStyle(fontFamily: "Symbol Coverage"))
    #expect(explicit.runs.first?.glyphs.first?.faceID == face.faceID)
    let initial = system.shape(text: "─\u{EABC}").runs.flatMap(\.glyphs)
    #expect(initial.map(\.faceID) == [bundled, face.faceID])
    system.registerFallbackFont(face)
    #expect(system.shape(text: "─").runs.first?.glyphs.first?.faceID == face.faceID)
  }
}
