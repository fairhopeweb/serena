import Synchronization
import Testing

@testable import SerenaText

@Suite("HarfBuzz cached font ownership")
struct HarfBuzzOwnershipTests {
  private final class Releases: Sendable {
    let ids = Mutex<[Int]>([])
  }

  private struct Font: ~Copyable {
    let id: Int
    let releases: Releases

    deinit {
      releases.ids.withLock { $0.append(id) }
    }
  }

  @Test("Both drivers require a matching position for every glyph before reading records")
  func pairedRecords() {
    #expect(HarfBuzzGlyphRecords.count(infos: 2, positions: 1) == nil)
    #expect(HarfBuzzGlyphRecords.count(infos: 0, positions: 1) == nil)
    #expect(HarfBuzzGlyphRecords.count(infos: 0, positions: 0) == 0)
    #expect(HarfBuzzGlyphRecords.count(infos: 2, positions: 2) == 2)
  }

  @Test("A losing insertion releases its font; an evicted font survives an active borrow")
  func eviction() {
    let releases = Releases()
    do {
      let cache = HarfBuzzFontCache<Font>(maxCachedFonts: 1)
      func key(_ id: UInt64) -> HarfBuzzFontCacheKey {
        .explicit(id: id, byteCount: 1, faceIndex: 0, variationsHash: 0)
      }
      let first = key(1)
      let second = key(2)
      let entry = cache.resolve(first) {
        // Reenter during creation to force the same interleaving as two concurrent misses.
        _ = cache.resolve(first) { Font(id: 1, releases: releases) }
        return Font(id: 2, releases: releases)
      }
      let borrowed = entry?.withFont { font in
        _ = cache.resolve(second) { Font(id: 3, releases: releases) }
        #expect(releases.ids.withLock { $0 } == [2])
        return font.id
      }
      #expect(borrowed == 1)
      #expect(cache.stats.hits == 1)
      #expect(cache.stats.misses == 2)
    }
    #expect(releases.ids.withLock { $0.sorted() } == [1, 2, 3])
  }

  @Test(
    "A dynamic cache hit shapes from copied font bytes after the source is overwritten",
    .enabled(if: HarfBuzzDynamicLoader().isAvailable)
  )
  func dynamicBlob() throws {
    let loader = HarfBuzzDynamicLoader(maxCachedFonts: 1)
    // Use independent storage so the overwrite cannot trigger a copy of the bundled array.
    var bytes = try #require(BundledFonts.interRegular.rawFontBytes).map { $0 }
    let first = try #require(loader.shape(text: "q\u{0301}", fontBytes: bytes, cacheKey: 1))
    #expect(!first.isEmpty)
    for index in bytes.indices { bytes[index] = 0 }
    let hit = loader.shape(text: "AV", fontBytes: bytes, cacheKey: 1)
    #expect(hit?.map(\.glyphID) == [2, 456])
    #expect(loader.cacheStats.hits == 1)
    #expect(loader.cacheStats.misses == 1)
  }
}
