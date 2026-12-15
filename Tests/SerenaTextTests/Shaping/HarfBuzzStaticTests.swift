import SerenaCore
import Testing

@testable import SerenaText

@Suite("Pinned static HarfBuzz selection and multilingual shaping")
struct HarfBuzzStaticTests {
  @Test("Swift remains the default and explicit HarfBuzz resolves the configured driver")
  func selection() throws {
    #expect(TextSystem.defaultShaperBackend(environmentShaper: nil) is PureSwiftShaperBackend)
    let selected = TextSystem.defaultShaperBackend(environmentShaper: " HarfBuzz ")
    let backend = try #require(selected as? HarfBuzzShaperBackend)
    #if canImport(CHarfBuzzBin)
      let loader = try #require(backend.loader as? HarfBuzzStaticLoader)
      #expect(loader === HarfBuzzStaticLoader.shared)
      #expect(loader.version == "15.2.0")
      #expect(backend.isHarfBuzzActive)
      #expect(backend.supportsVariations)
    #else
      #expect(SerenaConfiguration.environmentVariable("SERENA_BUNDLED_HARFBUZZ") != "1")
      #expect(backend.loader is HarfBuzzDynamicLoader)
    #endif
  }

  @Test("An available driver declining a run falls back to Swift without resolving a second driver")
  func declinedRun() {
    let backend = HarfBuzzShaperBackend(loader: DecliningLoader())
    let face = BundledFonts.interRegular
    let request = ShapingRunRequest(text: "AVATAR 123", baseClusterOffset: 7, fontSize: 18)
    #expect(backend.canShape(face: face))
    #expect(
      backend.shapeRun(request, face: face)
        == PureSwiftShaperBackend().shapeRun(request, face: face)
    )
  }

  private struct DecliningLoader: HarfBuzzLoader {
    let isAvailable = true
    let supportsVariations = true

    func shape(
      text: String, fontSpan: Span<UInt8>, faceIndex: UInt32, direction: TextDirection,
      cacheKey: UInt64?, variations: [(tag: UInt32, value: Float)], features: FontFeatureSet
    ) -> [HarfBuzzShapedGlyph]? {
      nil
    }
  }

  #if canImport(CHarfBuzzBin)
    @Test("The pinned Noto faces shape Arabic joins and marks, Hebrew, and Indic syllables")
    func multilingual() throws {
      let folder = try #require(
        SerenaConfiguration.environmentVariable("SERENA_HARFBUZZ_FONTS"),
        "Set SERENA_HARFBUZZ_FONTS to the verified Noto fixture directory."
      )
      let backend = try #require(
        TextSystem.defaultShaperBackend(environmentShaper: "harfbuzz") as? HarfBuzzShaperBackend
      )
      let loader = try #require(backend.loader as? HarfBuzzStaticLoader)
      for sample in Self.samples {
        let face = try FontDiscovery.loadFace(
          atPath: "\(folder)/NotoSans\(sample.script)-Regular.ttf")
        #expect(face.metrics.unitsPerEm == 1000)
        #expect(backend.canShape(face: face))
        let bytes = try #require(face.rawFontBytes)
        let shaped = loader.shape(
          text: sample.text, fontSpan: bytes.span, direction: sample.direction,
          cacheKey: face.faceID
        )
        #expect(shaped == sample.visual, "\(sample.text)")
        let request = ShapingRunRequest(
          text: sample.text, baseClusterOffset: 9, direction: sample.direction, fontSize: 20
        )
        let run = backend.shapeRun(request, face: face)
        #expect(run.map(\.glyphID) == sample.logicalIDs, "\(sample.text)")
        #expect(run.map(\.cluster) == sample.logicalOffsets.map { $0 + 9 }, "\(sample.text)")
        #expect(run.map(\.byteLength) == sample.lengths, "\(sample.text)")
        let advance = sample.visual.reduce(0) { $0 + $1.xAdvance }
        #expect(abs(run.reduce(0) { $0 + $1.xAdvance } - Float(advance) / 50) < 0.001)
      }
    }

    private struct Sample {
      let text: String
      let script: String
      let direction: TextDirection
      let visual: [HarfBuzzShapedGlyph]
      let logicalIDs: [UInt32]
      let logicalOffsets: [Int]
      let lengths: [Int]
    }

    private static func glyph(
      _ id: UInt32, _ cluster: UInt32, _ advance: Int32, _ x: Int32 = 0, _ y: Int32 = 0
    ) -> HarfBuzzShapedGlyph {
      HarfBuzzShapedGlyph(
        glyphID: id, cluster: cluster, xAdvance: advance, yAdvance: 0, xOffset: x, yOffset: y
      )
    }

    private static let samples: [Sample] = [
      Sample(
        text: "سلام", script: "Arabic", direction: .rtl,
        visual: [glyph(770, 6, 484), glyph(705, 2, 599), glyph(1083, 0, 784)],
        logicalIDs: [1083, 705, 770], logicalOffsets: [0, 2, 6], lengths: [2, 4, 2]
      ),
      Sample(
        text: "سَلَام", script: "Arabic", direction: .rtl,
        visual: [
          glyph(770, 10, 484), glyph(292, 4, 0, 260, 256), glyph(705, 4, 599),
          glyph(292, 0, 0, 266, -126), glyph(1083, 0, 784),
        ],
        logicalIDs: [292, 1083, 292, 705, 770], logicalOffsets: [0, 0, 4, 4, 10],
        lengths: [4, 0, 6, 0, 2]
      ),
      Sample(
        text: "אב", script: "Hebrew", direction: .rtl,
        visual: [glyph(12, 2, 572), glyph(3, 0, 632)],
        logicalIDs: [3, 12], logicalOffsets: [0, 2], lengths: [2, 2]
      ),
      Sample(
        text: "कि", script: "Devanagari", direction: .ltr,
        visual: [glyph(607, 0, 259), glyph(25, 0, 762)],
        logicalIDs: [607, 25], logicalOffsets: [0, 0], lengths: [6, 0]
      ),
      Sample(
        text: "क्षि", script: "Devanagari", direction: .ltr,
        visual: [glyph(610, 0, 259), glyph(179, 0, 712)],
        logicalIDs: [610, 179], logicalOffsets: [0, 0], lengths: [12, 0]
      ),
    ]

    @Test("The weight coordinate reaches HarfBuzz and gets a separate cached font")
    func variations() throws {
      let loader = HarfBuzzStaticLoader(maxCachedFonts: 2)
      let bytes = BlockerFixtures.buildPhantomOriginShiftVarTTF()
      let tag = FontVariationAxisTag.weight.rawValue
      for (weight, expected): (Float, Int32) in [(400, 600), (900, 550), (400, 600)] {
        let output = loader.shape(
          text: "A", fontSpan: bytes.span, cacheKey: 42, variations: [(tag, weight)]
        )
        #expect(output?.first?.xAdvance == expected)
      }
      #expect(loader.cachedFontCount == 2)
      #expect(loader.cacheStats.hits == 1)
    }
  #endif
}
