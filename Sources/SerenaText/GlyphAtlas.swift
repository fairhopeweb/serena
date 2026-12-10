public import SerenaRef

/// Cache key identifying a rasterized R8 glyph mask in `R8GlyphAtlas`.
@frozen
public struct GlyphCacheKey: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var faceID: UInt64
  public var glyphID: UInt32
  public var fontSizeBits: UInt32
  public var subpixelX: UInt8
  public var skew: Int8
  public var smoothingMode: FontSmoothingMode
  public var isLightOnDark: Bool

  @inlinable
  public init(
    faceID: UInt64,
    glyphID: UInt32,
    fontSize: Float,
    subpixelX: UInt8 = 0,
    skew: Int8 = 0,
    smoothingMode: FontSmoothingMode = .none,
    isLightOnDark: Bool = false
  ) {
    let resolved = smoothingMode.resolved
    self.faceID = faceID
    self.glyphID = glyphID
    self.fontSizeBits = fontSize.bitPattern
    self.subpixelX = subpixelX & 3
    self.skew = skew
    self.smoothingMode = resolved
    self.isLightOnDark = resolved == .none ? false : isLightOnDark
  }
}

/// Tight dirty rectangle in texel coordinates tracking modified atlas pixels for GPU upload.
@frozen
public struct AtlasDirtyRect: BitwiseCopyable, Sendable, Equatable, Hashable {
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

/// Placement of a rasterized glyph inside an R8 `GlyphPage`.
@frozen
public struct AtlasGlyphEntry: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var pageIndex: Int
  public var pageGeneration: UInt64
  public var x: Int
  public var y: Int
  public var width: Int
  public var height: Int
  public var bearingX: Int
  public var bearingY: Int
  public var isEmpty: Bool

  @inlinable
  public init(
    pageIndex: Int,
    pageGeneration: UInt64,
    x: Int,
    y: Int,
    width: Int,
    height: Int,
    bearingX: Int,
    bearingY: Int,
    isEmpty: Bool = false
  ) {
    self.pageIndex = pageIndex
    self.pageGeneration = pageGeneration
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.bearingX = bearingX
    self.bearingY = bearingY
    self.isEmpty = isEmpty
  }

  @inlinable
  public static var empty: Self {
    Self(
      pageIndex: 0, pageGeneration: 0, x: 0, y: 0, width: 0, height: 0,
      bearingX: 0, bearingY: 0, isEmpty: true
    )
  }
}

/// Single shelf row within an `R8GlyphAtlas` page.
private struct AtlasShelf: Sendable {
  var y: Int
  var height: Int
  var cursorX: Int
}

/// Resident shelf-packed R8 atlas page with dirty-rect and LRU metadata.
private struct AtlasPageSlot: Sendable {
  var page: GlyphPage
  var generation: UInt64
  var lastUsedFrame: UInt64
  var dirtyRect: AtlasDirtyRect?
  var shelves: [AtlasShelf]
  var nextShelfY: Int

  init(width: Int, height: Int, generation: UInt64, frame: UInt64) {
    self.page = GlyphPage(
      width: width, height: height, bytes: [UInt8](repeating: 0, count: width * height))
    self.generation = generation
    self.lastUsedFrame = frame
    self.dirtyRect = nil
    self.shelves = []
    self.nextShelfY = 1
  }

  mutating func reset(generation: UInt64, frame: UInt64) {
    self.page = GlyphPage(
      width: page.width, height: page.height,
      bytes: [UInt8](repeating: 0, count: page.width * page.height)
    )
    self.generation = generation
    self.lastUsedFrame = frame
    self.dirtyRect = AtlasDirtyRect(x: 0, y: 0, width: page.width, height: page.height)
    self.shelves.removeAll(keepingCapacity: true)
    self.nextShelfY = 1
  }

  /// Allocates a `(x, y)` slot with 1px gutter using best-height shelf fit.
  mutating func allocate(width w: Int, height h: Int) -> (Int, Int)? {
    guard w > 0 && h > 0 && w + 2 <= page.width && h + 2 <= page.height else { return nil }
    var bestIdx: Int?
    var bestWaste = Int.max
    for idx in 0..<shelves.count {
      let shelf = shelves[idx]
      guard h <= shelf.height && shelf.cursorX + w + 1 <= page.width else { continue }
      let waste = shelf.height - h
      if waste <= 8 && waste < bestWaste {
        bestWaste = waste
        bestIdx = idx
      }
    }
    if let idx = bestIdx {
      let pos = (shelves[idx].cursorX, shelves[idx].y)
      shelves[idx].cursorX += w + 1
      return pos
    }
    guard nextShelfY + h + 1 <= page.height else { return nil }
    let y = nextShelfY
    let newShelf = AtlasShelf(y: y, height: h, cursorX: 1 + w + 1)
    shelves.append(newShelf)
    nextShelfY = y + h + 1
    return (1, y)
  }

  mutating func blit(
    mask: [UInt8],
    width w: Int,
    height h: Int,
    atX dstX: Int,
    atY dstY: Int
  ) {
    for row in 0..<h {
      let srcStart = row * w
      let dstStart = (dstY + row) * page.width + dstX
      for col in 0..<w {
        page.bytes[dstStart + col] = mask[srcStart + col]
      }
    }
    let writeRect = AtlasDirtyRect(x: dstX, y: dstY, width: w, height: h)
    dirtyRect = dirtyRect.map { $0.union(writeRect) } ?? writeRect
  }
}

/// Non-copyable shelf-packing R8 glyph atlas with dirty-rect tracking, LRU page eviction,
/// byte-budget enforcement, and Windfoil CPU mask rasterization.
public struct R8GlyphAtlas: ~Copyable, Sendable {
  public static let defaultPageSize = 1_024
  public static let defaultByteBudget = 4 * 1_024 * 1_024

  public let pageWidth: Int
  public let pageHeight: Int
  public let byteBudget: Int
  public var smoothingMode: FontSmoothingMode

  public private(set) var currentFrame: UInt64 = 1
  public private(set) var generation: UInt64 = 1
  public private(set) var evictionCount: Int = 0
  public private(set) var rasterizedCount: Int = 0

  private var pages: [AtlasPageSlot] = []
  private var entries: [GlyphCacheKey: AtlasGlyphEntry] = [:]

  public init(
    pageWidth: Int = R8GlyphAtlas.defaultPageSize,
    pageHeight: Int = R8GlyphAtlas.defaultPageSize,
    byteBudget: Int = R8GlyphAtlas.defaultByteBudget,
    smoothingMode: FontSmoothingMode = .platformDefault
  ) {
    precondition(pageWidth >= 16 && pageHeight >= 16, "Atlas page dimensions must be >= 16")
    self.pageWidth = pageWidth
    self.pageHeight = pageHeight
    self.byteBudget = max(byteBudget, pageWidth * pageHeight)
    self.smoothingMode = smoothingMode
    self.pages = [AtlasPageSlot(width: pageWidth, height: pageHeight, generation: 1, frame: 1)]
  }

  /// Builds a `GlyphCacheKey` tagged with this atlas's active `smoothingMode`.
  public func makeCacheKey(
    faceID: UInt64,
    glyphID: UInt32,
    fontSize: Float,
    subpixelX: UInt8 = 0,
    skew: Int8 = 0,
    isLightOnDark: Bool = false
  ) -> GlyphCacheKey {
    GlyphCacheKey(
      faceID: faceID,
      glyphID: glyphID,
      fontSize: fontSize,
      subpixelX: subpixelX,
      skew: skew,
      smoothingMode: smoothingMode,
      isLightOnDark: isLightOnDark
    )
  }

  public var pageCount: Int { pages.count }
  public var cachedGlyphCount: Int { entries.count }
  public var bytesUsed: Int { pages.count * pageWidth * pageHeight }
  public var maxPageCount: Int { max(byteBudget / (pageWidth * pageHeight), 1) }

  /// Advances the logical frame counter used for LRU page aging.
  public mutating func beginFrame() {
    currentFrame &+= 1
  }

  /// Returns resident `SerenaRef.GlyphPage` snapshots for CPU oracle or GPU texture binding.
  public func glyphPages() -> [GlyphPage] {
    pages.map(\.page)
  }

  /// Returns and clears dirty rectangles across all resident pages for incremental GPU upload.
  public mutating func consumeDirtyRects() -> [(pageIndex: Int, rect: AtlasDirtyRect)] {
    var result: [(pageIndex: Int, rect: AtlasDirtyRect)] = []
    for idx in 0..<pages.count {
      if let rect = pages[idx].dirtyRect {
        result.append((pageIndex: idx, rect: rect))
        pages[idx].dirtyRect = nil
      }
    }
    return result
  }

  /// Looks up a previously rasterized glyph and refreshes its page's LRU frame timestamp.
  public mutating func lookup(_ key: GlyphCacheKey) -> AtlasGlyphEntry? {
    guard let entry = entries[key] else { return nil }
    if entry.isEmpty { return entry }
    guard entry.pageIndex < pages.count,
      pages[entry.pageIndex].generation == entry.pageGeneration
    else {
      entries.removeValue(forKey: key)
      return nil
    }
    pages[entry.pageIndex].lastUsedFrame = currentFrame
    return entry
  }

  /// Rasterizes a glyph directly from `WindfoilOutlineStore` into the R8 atlas (or returns a
  /// deduplicated cached entry). CPU boot and GPU Windfoil outlines share identical coverage math.
  public mutating func rasterizeAndCache(
    key: GlyphCacheKey,
    outlineStore: WindfoilOutlineStore,
    recordIndex: Int,
    bounds: OutlineBounds,
    scale: Float
  ) -> AtlasGlyphEntry {
    if let cached = lookup(key) {
      return cached
    }
    guard recordIndex >= 0 && !bounds.isEmpty && scale.isFinite && scale > 0.0,
      bounds.minX.isFinite && bounds.minY.isFinite
        && bounds.maxX.isFinite && bounds.maxY.isFinite
    else {
      entries[key] = .empty
      return .empty
    }

    let subpx = Float(key.subpixelX) * 0.25
    guard let px = computeRasterBounds(bounds: bounds, scale: scale, subpixelX: subpx) else {
      return .empty
    }
    var mask = Self.rasterizeWindfoilMask(
      outlineStore: outlineStore,
      recordIndex: recordIndex,
      scale: scale,
      minPxX: px.minX,
      maxPxY: px.maxY,
      subpixelX: subpx,
      width: px.width,
      height: px.height
    )
    if key.smoothingMode.resolved != .none {
      mask = FontSmoothingFilter.apply(
        alpha: mask,
        width: px.width,
        height: px.height,
        mode: key.smoothingMode,
        isLightOnDark: key.isLightOnDark
      )
    }
    let (pageIdx, slotX, slotY) = allocateSlot(width: px.width, height: px.height)
    pages[pageIdx].blit(mask: mask, width: px.width, height: px.height, atX: slotX, atY: slotY)
    pages[pageIdx].lastUsedFrame = currentFrame
    rasterizedCount += 1

    let entry = AtlasGlyphEntry(
      pageIndex: pageIdx,
      pageGeneration: pages[pageIdx].generation,
      x: slotX,
      y: slotY,
      width: px.width,
      height: px.height,
      bearingX: px.minX,
      bearingY: px.maxY,
      isEmpty: false
    )
    entries[key] = entry
    return entry
  }

  private func computeRasterBounds(
    bounds: OutlineBounds,
    scale: Float,
    subpixelX subpx: Float
  ) -> (minX: Int, maxY: Int, width: Int, height: Int)? {
    let scaledSpanX = (bounds.maxX - bounds.minX) * scale
    let scaledSpanY = (bounds.maxY - bounds.minY) * scale
    guard scaledSpanX.isFinite && scaledSpanY.isFinite,
      scaledSpanX + 4.0 <= Float(pageWidth),
      scaledSpanY + 4.0 <= Float(pageHeight)
    else {
      return nil
    }
    let fMinX = (bounds.minX * scale + subpx).rounded(.down) - 1.0
    let fMaxX = (bounds.maxX * scale + subpx).rounded(.up) + 1.0
    let fMinY = (bounds.minY * scale).rounded(.down) - 1.0
    let fMaxY = (bounds.maxY * scale).rounded(.up) + 1.0
    guard fMinX.isFinite && fMaxX.isFinite && fMinY.isFinite && fMaxY.isFinite,
      abs(fMinX) < 1e7 && abs(fMaxX) < 1e7 && abs(fMinY) < 1e7 && abs(fMaxY) < 1e7
    else {
      return nil
    }
    let minPxX = Int(fMinX)
    let maxPxY = Int(fMaxY)
    let width = Int(fMaxX) - minPxX
    let height = maxPxY - Int(fMinY)
    guard width > 0 && height > 0 && width + 2 <= pageWidth && height + 2 <= pageHeight else {
      return nil
    }
    return (minPxX, maxPxY, width, height)
  }

  /// Evaluates exact Windfoil coverage for every texel center, producing identical masks to GPU.
  public static func rasterizeWindfoilMask(
    outlineStore: WindfoilOutlineStore,
    recordIndex: Int,
    scale: Float,
    minPxX: Int,
    maxPxY: Int,
    subpixelX: Float,
    width: Int,
    height: Int
  ) -> [UInt8] {
    var mask = [UInt8](repeating: 0, count: width * height)
    for row in 0..<height {
      let localY = Float(maxPxY) - Float(row) - 0.5
      let rowOffset = row * width
      for col in 0..<width {
        let localX = Float(minPxX) + Float(col) + 0.5 - subpixelX
        let cov = outlineStore.coverage(
          recordIndex: recordIndex,
          local: SIMD2(localX, localY),
          scale: scale,
          hw: 0.5,
          hx: 0.5
        )
        if cov > 0.0 {
          let quantized = min(max((cov * 255.0).rounded(.toNearestOrEven), 0.0), 255.0)
          mask[rowOffset + col] = UInt8(quantized)
        }
      }
    }
    return mask
  }

  private mutating func allocateSlot(width: Int, height: Int) -> (Int, Int, Int) {
    for idx in 0..<pages.count {
      if let (x, y) = pages[idx].allocate(width: width, height: height) {
        return (idx, x, y)
      }
    }
    if pages.count < maxPageCount {
      generation &+= 1
      var fresh = AtlasPageSlot(
        width: pageWidth, height: pageHeight, generation: generation, frame: currentFrame
      )
      let pos = fresh.allocate(width: width, height: height) ?? (1, 1)
      let idx = pages.count
      pages.append(fresh)
      return (idx, pos.0, pos.1)
    }

    // Budget reached: evict least-recently-used page and bump generation.
    var victimIdx = 0
    for idx in 1..<pages.count {
      if pages[idx].lastUsedFrame < pages[victimIdx].lastUsedFrame {
        victimIdx = idx
      }
    }
    generation &+= 1
    let victimGen = generation
    pages[victimIdx].reset(generation: victimGen, frame: currentFrame)
    evictionCount += 1
    entries = entries.filter { _, entry in
      entry.isEmpty || entry.pageIndex != victimIdx
    }
    let pos = pages[victimIdx].allocate(width: width, height: height) ?? (1, 1)
    return (victimIdx, pos.0, pos.1)
  }
}
