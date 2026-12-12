import Testing

@testable import SerenaText

@Suite("Text dynamic library probing and lifetimes")
struct TextDynamicLoaderTests {
  @Test("Probes reject malformed paths and libraries without the required symbols")
  func rejectedCandidates() {
    let candidates = ["", "libharfbuzz.so.0\0suffix", "libfontconfig.so.1\0suffix"] + unrelated
    let fonts = FontconfigDynamicLoader(candidatePaths: candidates)
    let shaping = HarfBuzzDynamicLoader(candidatePaths: candidates)
    #expect(!fonts.isAvailable)
    #expect(!fonts.hasCachedConfig)
    #expect(!shaping.isAvailable)
    #expect(!shaping.supportsVariations)
    #expect(shaping.cachedFontCount == 0)
  }

  @Test("Probes skip incomplete libraries and still select the first usable candidate")
  func probeFallback() {
    let fonts = FontconfigDynamicLoader(
      candidatePaths: unrelated + FontconfigDynamicLoader.defaultCandidatePaths)
    let shaping = HarfBuzzDynamicLoader(
      candidatePaths: unrelated + HarfBuzzDynamicLoader.defaultCandidatePaths)
    #expect(fonts.probeResult == FontconfigDynamicLoader.shared.probeResult)
    #expect(shaping.probeResult == HarfBuzzDynamicLoader.shared.probeResult)
  }

  @Test("Fontconfig initializes lazily and isolates concurrent requests to each loader")
  func fontconfigCache() async {
    let loader = FontconfigDynamicLoader()
    let independent = FontconfigDynamicLoader()
    #expect(!loader.hasCachedConfig)
    guard loader.isAvailable else { return }
    let matches = await withTaskGroup(of: FontconfigMatch?.self) { group in
      for _ in 0..<8 {
        group.addTask { loader.resolveFontMatch(family: "sans-serif") }
      }
      var results: [FontconfigMatch?] = []
      for await result in group { results.append(result) }
      return results
    }
    #expect(matches.allSatisfy { $0 == matches[0] })
    if matches[0] != nil { #expect(loader.hasCachedConfig) }
    #expect(!independent.hasCachedConfig)
  }

  @Test("Concurrent shaping shares a single cached font and keeps its library alive")
  func concurrentShaping() async {
    let loader = HarfBuzzDynamicLoader(maxCachedFonts: 1)
    guard loader.isAvailable else { return }
    await withTaskGroup(of: [HarfBuzzShapedGlyph]?.self) { group in
      for _ in 0..<8 {
        group.addTask {
          let face = BundledFonts.interRegular
          return face.withRawFontSpan { bytes in
            loader.shape(text: "Serena", fontSpan: bytes, cacheKey: face.faceID)
          } ?? nil
        }
      }
      for await glyphs in group {
        #expect(glyphs?.isEmpty == false)
      }
    }
    #expect(loader.cachedFontCount == 1)
    #expect(loader.cacheStats.misses == 1)
    #expect(loader.cacheStats.hits == 7)
  }

  private var unrelated: [String] {
    #if canImport(Darwin)
      ["/usr/lib/libSystem.B.dylib"]
    #elseif canImport(Glibc)
      ["libc.so.6"]
    #elseif canImport(Musl) || canImport(Android)
      ["libc.so"]
    #else
      []
    #endif
  }
}
