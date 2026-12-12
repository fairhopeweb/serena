#if canImport(CHarfBuzzBin)
  import Testing

  @testable import SerenaText

  @Suite("Static HarfBuzz FFI ownership and typed glyph records")
  struct HarfBuzzStaticFFISpikeTests {
    @Test("UTF-8 clusters and signed mark offsets survive buffer destruction and cache eviction")
    func typedRecords() throws {
      let loader = HarfBuzzStaticLoader(maxCachedFonts: 1)
      var bytes = try #require(BundledFonts.interRegular.rawFontBytes)
      let result = loader.shape(text: "q\u{0301}", fontSpan: bytes.span, cacheKey: 1)
      let original = try #require(result)
      // A cache hit must read the owned blob, not the caller's span.
      bytes = Array(repeating: 0, count: bytes.count)
      let hit = loader.shape(text: "a\u{0301}", fontSpan: bytes.span, cacheKey: 1)
      #expect(hit?.map(\.glyphID) == [508])
      #expect(hit?.first?.xAdvance == 1150)
      let other = try #require(BundledFonts.interBold.rawFontBytes)
      let next = loader.shape(text: "A\0B", fontSpan: other.span, cacheKey: 2)
      #expect(next?.map(\.cluster) == [0, 1, 2])
      #expect(loader.cachedFontCount == 1)
      #expect(loader.cacheStats.misses == 2)
      #expect(loader.cacheStats.hits == 1)
      #expect(original.map(\.glyphID) == [849, 1770])
      #expect(original.map(\.cluster) == [0, 0])
      #expect(original.map(\.xOffset) == [0, -878])
      #expect(original.map(\.xAdvance) == [1254, 0])
    }

    @Test("Empty runs skip allocation and invalid faces don't poison the font cache")
    func invalidInputs() throws {
      let loader = HarfBuzzStaticLoader()
      let bytes = try #require(BundledFonts.interRegular.rawFontBytes)
      let invalid: [UInt8] = [1, 2, 3]
      let empty = loader.shape(text: "", fontSpan: bytes.span)
      let malformed = loader.shape(text: "A", fontSpan: invalid.span)
      let missing = loader.shape(text: "A", fontSpan: bytes.span, faceIndex: 1)
      let namedInstance = loader.shape(text: "A", fontSpan: bytes.span, faceIndex: 0x10000)
      #expect(empty == [])
      #expect(malformed == nil)
      #expect(missing == nil)
      #expect(namedInstance == nil)
      #expect(loader.cachedFontCount == 0)
    }

    @Test("Concurrent callers share an immutable font and independent buffers")
    func sharedFont() async throws {
      let loader = HarfBuzzStaticLoader(maxCachedFonts: 1)
      let bytes = try #require(BundledFonts.interRegular.rawFontBytes)
      await withTaskGroup(of: [UInt32]?.self) { group in
        for _ in 0..<16 {
          group.addTask {
            loader.shape(text: "AV", fontSpan: bytes.span, cacheKey: 1)?.map(\.glyphID)
          }
        }
        for await ids in group {
          #expect(ids == [2, 456])
        }
      }
      #expect(loader.cacheStats.misses == 1)
      #expect(loader.cacheStats.hits == 15)
    }
  }
#endif
