package import SerenaRender

/// Placement handle returned by `ImageAtlas` for a packed RGBA8 image region.
@frozen
package struct ImageAtlasAllocation: BitwiseCopyable, Sendable, Equatable, Hashable {
  package let key: ImageKey
  package let pageIndex: Int
  package let x: Int
  package let y: Int
  package let width: Int
  package let height: Int
  package let generation: UInt64

  @inlinable
  package init(
    key: ImageKey,
    pageIndex: Int,
    x: Int,
    y: Int,
    width: Int,
    height: Int,
    generation: UInt64
  ) {
    self.key = key
    self.pageIndex = pageIndex
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.generation = generation
  }
}

private struct ImageAtlasShelf: Sendable {
  var y: Int
  var height: Int
  var cursorX: Int
}

private struct ImageAtlasPageSlot: Sendable {
  let heightLimit: Int
  var framebuffer: RGBA8Framebuffer
  var generation: UInt64
  var lastUsedTick: UInt64
  var dirtyRect: AtlasDirtyRect?
  var shelves: [ImageAtlasShelf]
  var nextShelfY: Int
  var liveEntryCount: Int

  init(width: Int, height: Int, heightLimit: Int, generation: UInt64, tick: UInt64) {
    self.heightLimit = heightLimit
    self.framebuffer = RGBA8Framebuffer(width: width, height: height, clear: .clear)
    self.generation = generation
    self.lastUsedTick = tick
    self.dirtyRect = nil
    self.shelves = []
    self.nextShelfY = 1
    self.liveEntryCount = 0
  }

  mutating func reset(generation: UInt64, tick: UInt64) {
    // A retained scene may still address high texel rows until it finishes exiting.
    framebuffer.clear(to: .clear)
    self.generation = generation
    self.lastUsedTick = tick
    self.dirtyRect = AtlasDirtyRect(
      x: 0,
      y: 0,
      width: framebuffer.width,
      height: framebuffer.height
    )
    self.shelves.removeAll(keepingCapacity: true)
    self.nextShelfY = 1
    self.liveEntryCount = 0
  }

  /// Best-height shelf allocator leaving a 1px transparent gutter around every packed image.
  mutating func allocate(width w: Int, height h: Int) -> (Int, Int)? {
    guard w > 0 && h > 0 && w + 2 <= framebuffer.width && h + 2 <= heightLimit else {
      return nil
    }
    var bestIdx: Int?
    var bestWaste = Int.max
    let maxAllowedWaste = max(16, h / 2)
    for idx in 0..<shelves.count {
      let shelf = shelves[idx]
      guard h <= shelf.height && shelf.cursorX + w + 1 <= framebuffer.width else { continue }
      let waste = shelf.height - h
      if waste <= maxAllowedWaste && waste < bestWaste {
        bestWaste = waste
        bestIdx = idx
      }
    }
    if let idx = bestIdx {
      let pos = (shelves[idx].cursorX, shelves[idx].y)
      shelves[idx].cursorX += w + 1
      return pos
    }
    guard nextShelfY + h + 1 <= heightLimit else { return nil }
    let y = nextShelfY
    shelves.append(ImageAtlasShelf(y: y, height: h, cursorX: 1 + w + 1))
    nextShelfY = y + h + 1
    return (1, y)
  }

  mutating func blit(_ source: RGBA8Framebuffer, atX dstX: Int, atY dstY: Int) {
    // Shelves use the logical height. Grow complete rows, including the bottom gutter, so
    // texel origins and the stride stay stable even while prior snapshots are in flight.
    let requiredHeight = dstY + source.height + 1
    if requiredHeight > framebuffer.height {
      precondition(requiredHeight <= heightLimit)
      var height = framebuffer.height
      while height < requiredHeight { height = min(height * 2, heightLimit) }
      var expanded = RGBA8Framebuffer(width: framebuffer.width, height: height)
      expanded.bytes.replaceSubrange(0..<framebuffer.bytes.count, with: framebuffer.bytes)
      framebuffer = expanded
      dirtyRect = AtlasDirtyRect(x: 0, y: 0, width: framebuffer.width, height: height)
    }
    let rowBytes = source.width * 4
    let pageStride = framebuffer.width * 4
    for row in 0..<source.height {
      let srcStart = row * rowBytes
      let dstStart = (dstY + row) * pageStride + dstX * 4
      framebuffer.bytes.replaceSubrange(
        dstStart..<(dstStart + rowBytes),
        with: source.bytes[srcStart..<(srcStart + rowBytes)]
      )
    }
    let rect = AtlasDirtyRect(x: dstX, y: dstY, width: source.width, height: source.height)
    dirtyRect = dirtyRect.map { $0.union(rect) } ?? rect
  }
}

private struct ImageAtlasRecord: Sendable {
  var allocation: ImageAtlasAllocation
  var byteCount: Int
  var lastUsedTick: UInt64
}

/// Non-copyable shelf-packing RGBA8 image atlas with 1px gutter padding, dirty-rect tracking,
/// and bounded decoded-byte + page LRU eviction.
package struct ImageAtlas: ~Copyable, Sendable {
  package static let defaultPageSize = 2_048
  package static let defaultMaxBytes = 64 * 1_024 * 1_024

  package let pageWidth: Int
  package let pageHeight: Int
  package let maxBytes: Int
  package let maxEntries: Int

  package private(set) var currentTick: UInt64 = 1
  package private(set) var generation: UInt64 = 1
  package private(set) var evictionCount = 0
  package private(set) var decodedBytesUsed = 0

  private let initialHeight: Int
  private var pageSlots: [ImageAtlasPageSlot]
  private var records: [ImageKey: ImageAtlasRecord] = [:]

  package init(
    pageWidth: Int? = nil,
    pageHeight: Int? = nil,
    maxBytes: Int? = nil,
    maxEntries: Int? = nil
  ) {
    let automatic = pageWidth == nil && pageHeight == nil && maxBytes == nil && maxEntries == nil
    let pageWidth = pageWidth ?? Self.defaultPageSize
    let pageHeight = pageHeight ?? Self.defaultPageSize
    let maxBytes = maxBytes ?? Self.defaultMaxBytes
    let maxEntries = maxEntries ?? 4_096
    precondition(pageWidth >= 4 && pageHeight >= 4, "Atlas page dimensions must be >= 4")
    precondition(maxBytes > 0, "Atlas maxBytes must be positive")
    precondition(maxEntries > 0, "Atlas maxEntries must be positive")
    self.pageWidth = pageWidth
    self.pageHeight = pageHeight
    self.maxBytes = maxBytes
    self.maxEntries = maxEntries
    // An explicit configuration always materializes exactly the requested page dimensions.
    let initialHeight = automatic ? min(64, pageHeight) : pageHeight
    self.initialHeight = initialHeight
    self.pageSlots = [
      ImageAtlasPageSlot(
        width: pageWidth, height: initialHeight, heightLimit: pageHeight, generation: 1, tick: 1
      )
    ]
  }

  package var pageCount: Int { pageSlots.count }
  package var entryCount: Int { records.count }
  package var pageBytesUsed: Int { pageSlots.reduce(0) { $0 + $1.framebuffer.bytes.count } }
  package var maxPageCount: Int { max(maxBytes / (pageWidth * pageHeight * 4), 1) }

  /// Snapshot of all resident RGBA8 atlas pages ready for GPU or `AtlasResources`.
  package var pages: [RGBA8Framebuffer] {
    pageSlots.map(\.framebuffer)
  }

  /// Returns and clears dirty rectangles across all resident pages for incremental GPU upload.
  package mutating func consumeDirtyRects() -> [(pageIndex: Int, rect: AtlasDirtyRect)] {
    var result: [(pageIndex: Int, rect: AtlasDirtyRect)] = []
    for idx in 0..<pageSlots.count {
      if let rect = pageSlots[idx].dirtyRect {
        result.append((pageIndex: idx, rect: rect))
        pageSlots[idx].dirtyRect = nil
      }
    }
    return result
  }

  /// Looks up a packed image by `key`, refreshing its LRU timestamp on hit.
  package mutating func lookup(key: ImageKey) -> ImageAtlasAllocation? {
    guard var record = records[key] else { return nil }
    let alloc = record.allocation
    guard alloc.pageIndex < pageSlots.count,
      pageSlots[alloc.pageIndex].generation == alloc.generation
    else {
      removeRecord(forKey: key)
      return nil
    }
    currentTick &+= 1
    record.lastUsedTick = currentTick
    records[key] = record
    pageSlots[alloc.pageIndex].lastUsedTick = currentTick
    return alloc
  }

  /// Packs `framebuffer` into the atlas under `key`, returning its placement or `nil` if oversized.
  @discardableResult
  package mutating func insert(
    key: ImageKey,
    framebuffer: RGBA8Framebuffer
  ) -> ImageAtlasAllocation? {
    if let existing = lookup(key: key) {
      return existing
    }
    let w = framebuffer.width
    let h = framebuffer.height
    guard w > 0 && h > 0 && w + 2 <= pageWidth && h + 2 <= pageHeight else {
      return nil
    }
    let imageBytes = w * h * 4
    guard imageBytes <= maxBytes else { return nil }

    currentTick &+= 1
    evictDecodedBudget(neededBytes: imageBytes)

    let (pageIdx, slotX, slotY) = allocateSlot(width: w, height: h)
    pageSlots[pageIdx].blit(framebuffer, atX: slotX, atY: slotY)
    pageSlots[pageIdx].lastUsedTick = currentTick
    pageSlots[pageIdx].liveEntryCount += 1

    let alloc = ImageAtlasAllocation(
      key: key,
      pageIndex: pageIdx,
      x: slotX,
      y: slotY,
      width: w,
      height: h,
      generation: pageSlots[pageIdx].generation
    )
    records[key] = ImageAtlasRecord(
      allocation: alloc,
      byteCount: imageBytes,
      lastUsedTick: currentTick
    )
    decodedBytesUsed += imageBytes
    return alloc
  }

  /// Removes a single entry from the lookup table (reclaiming its page once empty).
  package mutating func remove(key: ImageKey) {
    removeRecord(forKey: key)
  }

  /// Resets all pages and removes all cached atlas allocations.
  package mutating func clear() {
    records.removeAll(keepingCapacity: true)
    decodedBytesUsed = 0
    currentTick &+= 1
    generation &+= 1
    pageSlots = [
      ImageAtlasPageSlot(
        width: pageWidth,
        height: initialHeight,
        heightLimit: pageHeight,
        generation: generation,
        tick: currentTick
      )
    ]
  }

  private mutating func evictDecodedBudget(neededBytes: Int) {
    while !records.isEmpty
      && (decodedBytesUsed + neededBytes > maxBytes || records.count >= maxEntries)
    {
      var victimKey: ImageKey?
      var oldestTick = UInt64.max
      for (key, rec) in records where rec.lastUsedTick < oldestTick {
        oldestTick = rec.lastUsedTick
        victimKey = key
      }
      guard let key = victimKey else { break }
      removeRecord(forKey: key)
      evictionCount += 1
    }
  }

  private mutating func removeRecord(forKey key: ImageKey) {
    guard let removed = records.removeValue(forKey: key) else { return }
    decodedBytesUsed = max(decodedBytesUsed - removed.byteCount, 0)
    let pageIdx = removed.allocation.pageIndex
    if pageIdx < pageSlots.count
      && pageSlots[pageIdx].generation == removed.allocation.generation
    {
      pageSlots[pageIdx].liveEntryCount = max(pageSlots[pageIdx].liveEntryCount - 1, 0)
      if pageSlots[pageIdx].liveEntryCount == 0 {
        generation &+= 1
        pageSlots[pageIdx].reset(generation: generation, tick: currentTick)
      }
    }
  }

  private mutating func allocateSlot(width: Int, height: Int) -> (Int, Int, Int) {
    for idx in 0..<pageSlots.count {
      if let (x, y) = pageSlots[idx].allocate(width: width, height: height) {
        return (idx, x, y)
      }
    }
    if pageSlots.count < maxPageCount {
      generation &+= 1
      var fresh = ImageAtlasPageSlot(
        width: pageWidth,
        height: initialHeight,
        heightLimit: pageHeight,
        generation: generation,
        tick: currentTick
      )
      let pos = fresh.allocate(width: width, height: height) ?? (1, 1)
      let idx = pageSlots.count
      pageSlots.append(fresh)
      return (idx, pos.0, pos.1)
    }
    var victimIdx = 0
    for idx in 1..<pageSlots.count {
      if pageSlots[idx].lastUsedTick < pageSlots[victimIdx].lastUsedTick {
        victimIdx = idx
      }
    }
    evictPage(at: victimIdx)
    let pos = pageSlots[victimIdx].allocate(width: width, height: height) ?? (1, 1)
    return (victimIdx, pos.0, pos.1)
  }

  private mutating func evictPage(at victimIdx: Int) {
    generation &+= 1
    pageSlots[victimIdx].reset(generation: generation, tick: currentTick)
    evictionCount += 1
    var evictedBytes = 0
    records = records.filter { _, rec in
      if rec.allocation.pageIndex == victimIdx {
        evictedBytes += rec.byteCount
        return false
      }
      return true
    }
    decodedBytesUsed = max(decodedBytesUsed - evictedBytes, 0)
  }
}
