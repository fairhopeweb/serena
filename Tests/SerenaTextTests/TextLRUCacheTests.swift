import SerenaCore
import Testing

@testable import SerenaText

@Suite("SerenaText O(1) LRU Cache & Default Budget")
struct TextLRUCacheTests {
  @Test("Default TextCacheBudget matches upgraded entry and byte limits")
  func defaultBudgetValues() {
    let budget = TextCacheBudget()
    #expect(budget.maxShapeEntries == 4_096)
    #expect(budget.maxShapeBytes == 16 * 1_024 * 1_024)
    #expect(budget.maxLayoutEntries == 8_192)
    #expect(budget.maxLayoutBytes == 32 * 1_024 * 1_024)
  }

  @Test("TextLRUCache promotes hits to MRU and evicts true LRU with free-slot recycling")
  func lruOrderAndRecycling() {
    var cache = TextLRUCache<Int, String>()
    #expect(cache.insert("a", forKey: 1, byteSize: 10, maxEntries: 3, maxBytes: 1_000) == 0)
    #expect(cache.insert("b", forKey: 2, byteSize: 10, maxEntries: 3, maxBytes: 1_000) == 0)
    #expect(cache.insert("c", forKey: 3, byteSize: 10, maxEntries: 3, maxBytes: 1_000) == 0)

    // Touch key 1 so key 2 becomes the least-recently-used entry (not key 1!).
    #expect(cache.get(1) == "a")
    #expect(cache.insert("d", forKey: 4, byteSize: 10, maxEntries: 3, maxBytes: 1_000) == 1)

    #expect(cache.get(2) == nil)
    #expect(cache.get(1) == "a")
    #expect(cache.get(3) == "c")
    #expect(cache.get(4) == "d")
    #expect(cache.count == 3)
    #expect(cache.totalBytes == 30)

    // Update existing key and test byte-budget eviction while preserving the newly inserted key.
    let evicted = cache.insert("big", forKey: 5, byteSize: 25, maxEntries: 10, maxBytes: 35)
    #expect(evicted == 2)
    #expect(cache.count == 2)
    #expect(cache.get(5) == "big")
    #expect(cache.totalBytes == 35)

    // Heavy churn (10,000 inserts with cap 32) stays O(1) and strictly bounded.
    for key in 100..<10_100 {
      _ = cache.insert("v\(key)", forKey: key, byteSize: 8, maxEntries: 32, maxBytes: 10_000)
    }
    #expect(cache.count == 32)
    #expect(cache.totalBytes == 32 * 8)
    #expect(cache.get(10_099) == "v10099")
    #expect(cache.get(100) == nil)
  }

  @Test(
    "TextSystem preserves LRU hits across evictions and invalidates font resolution on registerFont"
  )
  func textSystemLRUEvictionAndFontInvalidation() {
    var system = TextSystem(
      cacheBudget: TextCacheBudget(
        maxShapeEntries: 3,
        maxShapeBytes: 1_024 * 1_024,
        maxLayoutEntries: 3,
        maxLayoutBytes: 1_024 * 1_024
      )
    )
    let style = TextStyle(fontSize: 14)

    _ = system.layout(text: "Entry A", style: style, maxWidth: 200)
    _ = system.layout(text: "Entry B", style: style, maxWidth: 200)
    _ = system.layout(text: "Entry C", style: style, maxWidth: 200)
    // Promote Entry A to MRU before inserting Entry D -> Entry B must be evicted, Entry A retained!
    _ = system.layout(text: "Entry A", style: style, maxWidth: 200)
    let hitsAfterPromote = system.stats.layoutHits
    #expect(hitsAfterPromote == 1)

    _ = system.layout(text: "Entry D", style: style, maxWidth: 200)
    #expect(system.stats.evictions > 0)
    #expect(system.stats.layoutEntries == 3)

    // Entry A must still be a tier-2 layout hit!
    _ = system.layout(text: "Entry A", style: style, maxWidth: 200)
    #expect(system.stats.layoutHits == hitsAfterPromote + 1)

    // Registering a font bumps registryGeneration and invalidates cached entries cleanly.
    let genBefore = system.registryGeneration
    system.registerFont(EmbeddedVectorFont.monoBold)
    #expect(system.registryGeneration == genBefore + 1)
    #expect(system.stats.shapeEntries == 0)
    #expect(system.stats.layoutEntries == 0)
  }
}
