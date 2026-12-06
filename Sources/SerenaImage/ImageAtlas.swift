public import SerenaRef

/// Dirty texel rectangle tracking modified RGBA8 atlas regions for incremental GPU uploads.
@frozen
public struct ImageAtlasDirtyRect: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var x: Int
  public var y: Int
  public var width: Int
  public var height: Int

  @inlinable
  public init(x: Int, y: Int, width: Int, height: Int) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  @inlinable public var maxX: Int { x + width }
  @inlinable public var maxY: Int { y + height }

  @inlinable
  public func union(_ other: Self) -> Self {
    let minX = min(x, other.x)
    let minY = min(y, other.y)
    let hiX = max(maxX, other.maxX)
    let hiY = max(maxY, other.maxY)
    return Self(x: minX, y: minY, width: hiX - minX, height: hiY - minY)
  }
}

/// Placement handle returned by `ImageAtlas` for a packed RGBA8 image region.
@frozen
public struct ImageAtlasAllocation: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let key: ImageKey
  public let pageIndex: Int
  public let x: Int
  public let y: Int
  public let width: Int
  public let height: Int
  /// Normalized UV coordinates `[u0, v0, u1, v1]` in `[0, 1]`.
  public let uvRect: SIMD4<Float>
  public let generation: UInt64

  @inlinable
  public init(
    key: ImageKey,
    pageIndex: Int,
    x: Int,
    y: Int,
    width: Int,
    height: Int,
    uvRect: SIMD4<Float>,
    generation: UInt64
  ) {
    self.key = key
    self.pageIndex = pageIndex
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.uvRect = uvRect
    self.generation = generation
  }
}

private struct ImageAtlasShelf: Sendable {
  var y: Int
  var height: Int
  var cursorX: Int
}

private struct ImageAtlasPageSlot: Sendable {
  var framebuffer: RGBA8Framebuffer
  var generation: UInt64
  var lastUsedTick: UInt64
  var dirtyRect: ImageAtlasDirtyRect?
  var shelves: [ImageAtlasShelf]
  var nextShelfY: Int
  var liveEntryCount: Int

  init(width: Int, height: Int, generation: UInt64, tick: UInt64) {
    self.framebuffer = RGBA8Framebuffer(width: width, height: height, clear: .clear)
    self.generation = generation
    self.lastUsedTick = tick
    self.dirtyRect = nil
    self.shelves = []
    self.nextShelfY = 1
    self.liveEntryCount = 0
  }

  mutating func reset(generation: UInt64, tick: UInt64) {
    framebuffer.clear(to: .clear)
    self.generation = generation
    self.lastUsedTick = tick
    self.dirtyRect = ImageAtlasDirtyRect(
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
    guard w > 0 && h > 0 && w + 2 <= framebuffer.width && h + 2 <= framebuffer.height else {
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
    guard nextShelfY + h + 1 <= framebuffer.height else { return nil }
    let y = nextShelfY
    shelves.append(ImageAtlasShelf(y: y, height: h, cursorX: 1 + w + 1))
    nextShelfY = y + h + 1
    return (1, y)
  }

  mutating func blit(_ source: RGBA8Framebuffer, atX dstX: Int, atY dstY: Int) {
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
    let rect = ImageAtlasDirtyRect(x: dstX, y: dstY, width: source.width, height: source.height)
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
public struct ImageAtlas: ~Copyable, Sendable {
  public static let defaultPageSize = 2_048
  public static let defaultMaxBytes = 64 * 1_024 * 1_024

  public let pageWidth: Int
  public let pageHeight: Int
  public let maxBytes: Int
  public let maxEntries: Int

  public private(set) var currentTick: UInt64 = 1
  public private(set) var generation: UInt64 = 1
  public private(set) var evictionCount = 0
  public private(set) var decodedBytesUsed = 0

  private var pageSlots: [ImageAtlasPageSlot]
  private var records: [ImageKey: ImageAtlasRecord] = [:]

  public init(
    pageWidth: Int = Self.defaultPageSize,
    pageHeight: Int = Self.defaultPageSize,
    maxBytes: Int = Self.defaultMaxBytes,
    maxEntries: Int = 4_096
  ) {
    precondition(pageWidth >= 4 && pageHeight >= 4, "Atlas page dimensions must be >= 4")
    precondition(maxBytes > 0, "Atlas maxBytes must be positive")
    precondition(maxEntries > 0, "Atlas maxEntries must be positive")
    self.pageWidth = pageWidth
    self.pageHeight = pageHeight
    self.maxBytes = maxBytes
    self.maxEntries = maxEntries
    self.pageSlots = [
      ImageAtlasPageSlot(width: pageWidth, height: pageHeight, generation: 1, tick: 1)
    ]
  }

  public var pageCount: Int { pageSlots.count }
  public var entryCount: Int { records.count }
  public var pageBytesUsed: Int { pageSlots.count * pageWidth * pageHeight * 4 }
  public var maxPageCount: Int { max(maxBytes / (pageWidth * pageHeight * 4), 1) }

  /// Snapshot of all resident RGBA8 atlas pages ready for GPU or `SerenaRef.AtlasResources`.
  public var pages: [RGBA8Framebuffer] {
    pageSlots.map(\.framebuffer)
  }

  /// Returns and clears dirty rectangles across all resident pages for incremental GPU upload.
  public mutating func consumeDirtyRects() -> [(pageIndex: Int, rect: ImageAtlasDirtyRect)] {
    var result: [(pageIndex: Int, rect: ImageAtlasDirtyRect)] = []
    for idx in 0..<pageSlots.count {
      if let rect = pageSlots[idx].dirtyRect {
        result.append((pageIndex: idx, rect: rect))
        pageSlots[idx].dirtyRect = nil
      }
    }
    return result
  }

  /// Looks up a packed image by `key`, refreshing its LRU timestamp on hit.
  public mutating func lookup(key: ImageKey) -> ImageAtlasAllocation? {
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
  public mutating func insert(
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

    let invW = 1.0 / Float(pageWidth)
    let invH = 1.0 / Float(pageHeight)
    let uv = SIMD4<Float>(
      Float(slotX) * invW,
      Float(slotY) * invH,
      Float(slotX + w) * invW,
      Float(slotY + h) * invH
    )
    let alloc = ImageAtlasAllocation(
      key: key,
      pageIndex: pageIdx,
      x: slotX,
      y: slotY,
      width: w,
      height: h,
      uvRect: uv,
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
  public mutating func remove(key: ImageKey) {
    removeRecord(forKey: key)
  }

  /// Resets all pages and removes all cached atlas allocations.
  public mutating func clear() {
    records.removeAll(keepingCapacity: true)
    decodedBytesUsed = 0
    currentTick &+= 1
    generation &+= 1
    pageSlots = [
      ImageAtlasPageSlot(
        width: pageWidth,
        height: pageHeight,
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
        height: pageHeight,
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
