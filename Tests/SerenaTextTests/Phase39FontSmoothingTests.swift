import SerenaText
import Testing

@Suite("R8 font smoothing")
struct Phase39FontSmoothingTests {
  @Test("Platform defaults and foreground polarity resolve before cache lookup")
  func platformDefaultResolution() {
    #if os(macOS)
      #expect(FontSmoothingMode.platformDefault.resolved == .light)
    #else
      #expect(FontSmoothingMode.platformDefault.resolved == .none)
    #endif
    #expect(MemoryLayout<GlyphCacheKey>.stride == 24)
    var atlas = R8GlyphAtlas(pageWidth: 64, pageHeight: 64)
    for mode in FontSmoothingMode.allCases {
      atlas.smoothingMode = mode
      let dark = atlas.makeCacheKey(faceID: 1, glyphID: 1, fontSize: 16)
      let bright = atlas.makeCacheKey(faceID: 1, glyphID: 1, fontSize: 16, isLightOnDark: true)
      #expect(dark.smoothingMode == mode.resolved)
      #expect((dark == bright) == (mode.resolved == .none))
    }
  }

  @Test("Only horizontal neighbors affect partial coverage; zero and full coverage stay fixed")
  func horizontalCoverage() {
    let input: [UInt8] = [255, 64, 0, 64, 0, 255]
    let raw = FontSmoothingFilter.apply(alpha: input, width: 3, height: 2, mode: .none)
    #expect(raw == input)
    let mask = FontSmoothingFilter.apply(alpha: input, width: 3, height: 2, mode: .strong)
    #expect(mask[0] == 255 && mask[2] == 0 && mask[4] == 0 && mask[5] == 255)
    // The first partial pixel borders a full one horizontally, the second only vertically.
    #expect(mask[1] > mask[3] && mask[3] > 64)
  }
}
