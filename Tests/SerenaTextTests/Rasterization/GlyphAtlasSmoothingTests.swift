import SerenaCore
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@Suite("Glyph atlas smoothing through text emission")
struct GlyphAtlasSmoothingTests {
  @Test("Smoothing changes rendered alpha and reuses masks by mode and foreground brightness")
  func renderedCoverage() throws {
    var system = TextSystem(atlasPageSize: 128)
    let initial = try renderedAlpha(&system, color: .black)
    #expect(system.atlas.rasterizedCount == 1)

    system.fontSmoothingMode = .platformDefault.resolved
    let resolved = try renderedAlpha(&system, color: .black)
    #expect(resolved == initial)
    #expect(system.atlas.rasterizedCount == 1)

    system.fontSmoothingMode = .none
    let raw = try renderedAlpha(&system, color: .black)
    let whiteRaw = try renderedAlpha(&system, color: .white)
    #expect(raw == whiteRaw)
    #expect(raw.contains { $0 > 0 && $0 < 255 })

    var previousDark = raw
    var previousBright = raw
    for mode in [FontSmoothingMode.light, .medium, .strong] {
      system.fontSmoothingMode = mode
      let dark = try renderedAlpha(&system, color: .black)
      let bright = try renderedAlpha(&system, color: .white)
      expectStronger(dark, than: previousDark)
      expectStronger(bright, than: previousBright)
      expectStronger(dark, than: bright)
      previousDark = dark
      previousBright = bright
    }
    // One raw mask and two polarity variants for each of the three smoothing strengths.
    #expect(system.atlas.rasterizedCount == 7)
    system.fontSmoothingMode = .none
    let repeated = try renderedAlpha(&system, color: .black)
    #expect(repeated == raw)
    #expect(system.atlas.rasterizedCount == 7)
  }

  private func renderedAlpha(_ system: inout TextSystem, color: Color) throws -> [UInt8] {
    let style = TextStyle(fontFamily: "Inter", fontSize: 18, color: color)
    let instances = system.emitInstances(text: "H", style: style, origin: SIMD2(4, 4))
    try #require(instances.count == 1)
    let glyph = instances[0]
    try #require(glyph.radii == .zero)  // Grayscale atlas, not a direct outline.
    try #require(glyph.fill == color.simd)
    var backend = SerenaRefBackend(width: 32, height: 32, clearColor: .zero)
    system.installResources(into: &backend)
    backend.submit(globals: GlobalsUniform(viewport: SIMD2(32, 32)), instances: instances.span)
    let bytes = backend.framebuffer.bytes
    return stride(from: 3, to: bytes.count, by: 4).map { bytes[$0] }
  }

  private func expectStronger(_ mask: [UInt8], than reference: [UInt8]) {
    #expect(mask != reference)
    #expect(
      zip(mask, reference).allSatisfy { pixel, base in
        base == 0 ? pixel == 0 : pixel >= base
      })
  }
}
