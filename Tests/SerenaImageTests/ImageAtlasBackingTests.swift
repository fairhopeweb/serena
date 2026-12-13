import SerenaImage
import SerenaRender
import Testing

@Suite("Image atlas backing rows")
struct ImageAtlasBackingTests {
  @Test("Growth preserves exact shelf placement, snapshots, generation and clear gutters")
  func stableTexelsAcrossGrowth() throws {
    var atlas = ImageAtlas()
    let generation = atlas.generation
    let red = RGBA8Pixel(r: 255, g: 0, b: 0, a: 255)
    let tile = RGBA8Framebuffer(width: 48, height: 32, clear: red)
    let firstKey = ImageKey(lo: 1, hi: 0)
    let first = atlas.insert(key: firstKey, framebuffer: tile)
    #expect(first?.pageIndex == 0 && first?.x == 1 && first?.y == 1)
    let snapshot = atlas.pages[0]
    let second = atlas.insert(
      key: ImageKey(lo: 2, hi: 0),
      framebuffer: RGBA8Framebuffer(width: 48, height: 32, clear: .white)
    )
    #expect(second?.x == 50 && second?.y == 1)
    #expect(atlas.pageBytesUsed == 2_048 * 64 * 4)
    #expect(atlas.decodedBytesUsed == 2 * 48 * 32 * 4)
    #expect(atlas.lookup(key: firstKey) == first)
    #expect(snapshot.pixel(x: 50, y: 1) == .clear)
    #expect(atlas.pages[0].pixel(x: 50, y: 1) == .white)
    let fit = atlas.insert(
      key: ImageKey(lo: 3, hi: 0),
      framebuffer: RGBA8Framebuffer(width: 2_046, height: 29, clear: .white)
    )
    #expect(fit?.x == 1 && fit?.y == 34)
    let exactlyFull = atlas.pages[0]
    #expect(exactlyFull.height == 64)
    #expect(exactlyFull.pixel(x: 2_046, y: 62) == .white)
    let initial = atlas.consumeDirtyRects()
    #expect(initial.first?.rect == AtlasDirtyRect(x: 1, y: 1, width: 2_046, height: 62))

    // Each full-width tile requires another shelf. The last row is always a gutter.
    for (index, height, y, rows) in [(4, 1, 64, 128), (5, 62, 66, 256), (6, 600, 129, 1_024)] {
      let placement = atlas.insert(
        key: ImageKey(lo: UInt64(index), hi: 0),
        framebuffer: RGBA8Framebuffer(width: 2_046, height: height, clear: .white)
      )
      #expect(placement?.pageIndex == 0 && placement?.x == 1 && placement?.y == y)
      #expect(placement?.generation == generation && atlas.generation == generation)
      #expect(atlas.lookup(key: firstKey) == first)
      let dirty = atlas.consumeDirtyRects()
      #expect(dirty.count == 1 && dirty.first?.pageIndex == 0)
      #expect(dirty.first?.rect == AtlasDirtyRect(x: 0, y: 0, width: 2_048, height: rows))
      #expect(atlas.consumeDirtyRects().isEmpty)
      let page = atlas.pages[0]
      try #require(page.width == 2_048 && page.height == rows)
      #expect(atlas.pageBytesUsed == rows * 2_048 * 4)
      #expect(page.pixel(x: 48, y: 32) == red && page.pixel(x: 49, y: 32) == .clear)
      #expect(page.pixel(x: 50, y: 32) == .white && page.pixel(x: 50, y: 33) == .clear)
      #expect(page.pixel(x: 0, y: y) == .clear && page.pixel(x: 2_047, y: y) == .clear)
      #expect(page.pixel(x: 2_046, y: y + height - 1) == .white)
      #expect(page.pixel(x: 1, y: y + height) == .clear)
    }
    #expect(snapshot.height == 64 && snapshot.pixel(x: 50, y: 1) == .clear)
    #expect(exactlyFull.height == 64 && exactlyFull.pixel(x: 1, y: 63) == .clear)
    #expect(atlas.pageCount == 1 && atlas.evictionCount == 0)
  }

  @Test("Four logical pages: eviction and empty-page reuse clear without shrinking high rows")
  func reusePreservesExtentUntilClear() throws {
    var atlas = ImageAtlas()
    #expect(atlas.pageWidth == 2_048 && atlas.pageHeight == 2_048 && atlas.maxPageCount == 4)
    var full = RGBA8Framebuffer(width: 2_046, height: 2_046)
    full.setPixel(x: 2_045, y: 2_045, .white)
    let tiny = RGBA8Framebuffer(width: 4, height: 4, clear: .white)
    let firstKey = ImageKey(lo: 1, hi: 0)
    let extraKey = ImageKey(lo: 10, hi: 0)
    let first = atlas.insert(key: firstKey, framebuffer: full)
    let extra = atlas.insert(key: extraKey, framebuffer: tiny)
    #expect(extra?.pageIndex == 1 && atlas.pageCount == 2)
    #expect(atlas.pageBytesUsed == 2_048 * (2_048 + 64) * 4)
    atlas.remove(key: extraKey)
    for index in 1...3 {
      let allocation = atlas.insert(key: ImageKey(lo: UInt64(index + 1), hi: 0), framebuffer: full)
      #expect(allocation?.pageIndex == index)
    }
    #expect(atlas.pageBytesUsed == ImageAtlas.defaultMaxBytes)
    #expect(atlas.decodedBytesUsed == 4 * full.bytes.count)
    let old = atlas.pages[0]
    _ = atlas.consumeDirtyRects()
    let replacement = atlas.insert(key: extraKey, framebuffer: tiny)
    #expect(replacement?.pageIndex == 0 && replacement?.x == 1 && replacement?.y == 1)
    #expect(replacement?.generation != first?.generation && atlas.lookup(key: firstKey) == nil)
    #expect(atlas.pageCount == 4 && atlas.evictionCount == 1)
    #expect(atlas.decodedBytesUsed == 3 * full.bytes.count + tiny.bytes.count)
    let dirty = atlas.consumeDirtyRects()
    #expect(dirty.count == 1 && dirty.first?.pageIndex == 0)
    #expect(dirty.first?.rect == AtlasDirtyRect(x: 0, y: 0, width: 2_048, height: 2_048))
    let reused = atlas.pages[0]
    try #require(reused.height == 2_048)
    #expect(reused.pixel(x: 1, y: 1) == .white && reused.pixel(x: 2_046, y: 2_046) == .clear)
    #expect(old.pixel(x: 2_046, y: 2_046) == .white)
    atlas.remove(key: extraKey)
    #expect(atlas.pages[0].height == 2_048 && atlas.pages[0].pixel(x: 1, y: 1) == .clear)
    #expect(atlas.pageBytesUsed == ImageAtlas.defaultMaxBytes)
    let generation = atlas.generation
    atlas.clear()
    #expect(atlas.generation > generation && atlas.pageCount == 1 && atlas.entryCount == 0)
    #expect(atlas.decodedBytesUsed == 0 && atlas.pageBytesUsed == 2_048 * 64 * 4)
    #expect(reused.pixel(x: 1, y: 1) == .white)
  }

  @Test("Explicit dimensions and limits always use fixed backing, including default values")
  func fixedConfiguration() {
    let custom = ImageAtlas(pageWidth: 72, pageHeight: 113, maxBytes: 72 * 113 * 4)
    #expect(custom.pages[0].width == 72 && custom.pages[0].height == 113)
    #expect(custom.maxPageCount == 1 && custom.pageBytesUsed == 72 * 113 * 4)
    let explicit = ImageAtlas(pageHeight: ImageAtlas.defaultPageSize)
    #expect(explicit.pages[0].height == 2_048)
    let budget = ImageAtlas(maxBytes: ImageAtlas.defaultMaxBytes)
    #expect(budget.pages[0].height == 2_048)
    let entries = ImageAtlas(maxEntries: 4_096)
    #expect(entries.pages[0].height == 2_048)
  }
}
