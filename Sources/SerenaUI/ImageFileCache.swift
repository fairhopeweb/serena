internal import SerenaCore
private import SerenaImage
private import SerenaRender
private import Synchronization

// MARK: - Bounded Thread-Safe ImageFileCache

/// Bounded `Mutex`-guarded LRU cache of decoded local image files keyed by
/// `(canonicalPath, mtime, fileSize, targetSize)`.
public final class ImageFileCache: Sendable {
  /// Default maximum source file size accepted before refusing to read (`32 MiB`).
  public static let defaultMaxFileBytes = 32 * 1_024 * 1_024

  /// Process-wide shared cache backing `Image(filePath:)` and `Image(named:in:)`.
  public static let shared = ImageFileCache()

  /// Occupancy and hit/miss counters for `ImageFileCache`.
  public struct Stats: Sendable, Equatable {
    public let entryCount: Int
    public let currentBytes: Int
    public let hits: UInt64
    public let misses: UInt64
    public let evictions: UInt64
  }

  private struct CacheKey: Hashable, Sendable {
    let canonicalPath: String
    let metadata: CoreFileIdentity
    let targetWidth: Int
    let targetHeight: Int
  }

  private struct CacheEntry: Sendable {
    let value: CachedFileImage
    let bytes: Int
    var lastUsedTick: UInt64
  }

  private struct State: Sendable {
    var entries: [CacheKey: CacheEntry] = [:]
    var currentBytes = 0
    var tick: UInt64 = 0
    var hits: UInt64 = 0
    var misses: UInt64 = 0
    var evictions: UInt64 = 0
  }

  public let maxEntries: Int
  public let maxBytes: Int
  public let maxFileBytes: Int
  private let state = Mutex(State())

  /// Creates an isolated bounded cache with explicit entry, decoded-pixel byte, and file-size caps.
  public init(
    maxEntries: Int = 256,
    maxBytes: Int = 64 * 1_024 * 1_024,
    maxFileBytes: Int = ImageFileCache.defaultMaxFileBytes
  ) {
    self.maxEntries = max(maxEntries, 1)
    self.maxBytes = max(maxBytes, 1)
    self.maxFileBytes = max(maxFileBytes, 1)
  }

  /// Current cache occupancy and hit/miss telemetry snapshot.
  public var stats: Stats {
    state.withLock { s in
      Stats(
        entryCount: s.entries.count,
        currentBytes: s.currentBytes,
        hits: s.hits,
        misses: s.misses,
        evictions: s.evictions
      )
    }
  }

  /// Evicts all cached entries and releases their pixel buffers.
  public func clear() {
    state.withLock { s in
      s.entries.removeAll(keepingCapacity: false)
      s.currentBytes = 0
    }
  }

  /// Loads and caches a PNG, JPEG, WebP, GIF, or SVG file from `filePath`, returning `nil` on
  /// invalid paths, NUL bytes, non-regular files, oversized files, or decode errors.
  public func load(
    filePath: String,
    targetSize: (width: Int, height: Int)? = nil
  ) -> CachedFileImage? {
    loadInternal(filePath: filePath, targetSize: targetSize, onAfterInitialStat: nil)
  }

  internal func loadInternal(
    filePath: String,
    targetSize: (width: Int, height: Int)? = nil,
    onAfterInitialStat: (() -> Void)? = nil
  ) -> CachedFileImage? {
    if let size = targetSize, size.width <= 0 || size.height <= 0 { return nil }
    guard BundleLocator.isValidPath(filePath) else { return nil }
    let canonical = BundleLocator.canonicalPath(of: filePath)
    let targetW = targetSize?.width ?? 0
    let targetH = targetSize?.height ?? 0

    guard
      let outcome = CoreAtomicFileIO.loadRegularFileWithIdentity(
        at: canonical,
        maxFileBytes: maxFileBytes,
        lookupCached: { meta in
          let key = CacheKey(
            canonicalPath: canonical, metadata: meta, targetWidth: targetW, targetHeight: targetH
          )
          return self.lookup(for: key)
        },
        onAfterInitialStat: onAfterInitialStat
      )
    else {
      return nil
    }

    switch outcome {
    case .cached(let hit):
      return hit
    case .read(let bytes, let metadata, let afterMetadata):
      let consistent = Self.isConsistentRead(
        before: metadata,
        after: afterMetadata,
        byteCount: bytes.count,
        maxFileBytes: maxFileBytes
      )
      guard consistent else { return nil }
      guard
        let decoded = try? ImageDecoder.decode(bytes, targetSize: targetSize),
        Image.isValidFramebuffer(decoded)
      else {
        return nil
      }
      let imageKey = ImageKey.from(
        bytes: bytes,
        targetWidth: decoded.width,
        targetHeight: decoded.height
      )
      let result = CachedFileImage(key: imageKey, framebuffer: decoded)
      let cacheKey = CacheKey(
        canonicalPath: canonical, metadata: metadata, targetWidth: targetW, targetHeight: targetH
      )
      insert(result, for: cacheKey)
      return result
    }
  }
}

extension ImageFileCache {
  internal static func isConsistentRead(
    before: CoreFileIdentity,
    after: CoreFileIdentity?,
    byteCount: Int,
    maxFileBytes: Int
  ) -> Bool {
    guard byteCount > 0 && byteCount <= maxFileBytes else { return false }
    guard let after, before == after else { return false }
    return UInt64(byteCount) == before.fileSize
  }

  private func lookup(for key: CacheKey) -> CachedFileImage? {
    state.withLock { s in
      guard var entry = s.entries[key] else { return nil }
      s.tick &+= 1
      entry.lastUsedTick = s.tick
      s.entries[key] = entry
      s.hits &+= 1
      return entry.value
    }
  }

  private func insert(_ value: CachedFileImage, for key: CacheKey) {
    let byteCount = value.framebuffer.bytes.count
    state.withLock { s in
      s.misses &+= 1
      for staleKey in s.entries.keys
      where staleKey.canonicalPath == key.canonicalPath && staleKey.metadata != key.metadata {
        if let removed = s.entries.removeValue(forKey: staleKey) {
          s.currentBytes = max(s.currentBytes - removed.bytes, 0)
        }
      }
      if let previous = s.entries.removeValue(forKey: key) {
        s.currentBytes = max(s.currentBytes - previous.bytes, 0)
      }
      guard byteCount <= maxBytes else { return }
      while !s.entries.isEmpty
        && (s.entries.count >= maxEntries || s.currentBytes > maxBytes - byteCount)
      {
        guard let victim = s.entries.min(by: { $0.value.lastUsedTick < $1.value.lastUsedTick })
        else {
          break
        }
        if let removed = s.entries.removeValue(forKey: victim.key) {
          s.currentBytes = max(s.currentBytes - removed.bytes, 0)
          s.evictions &+= 1
        }
      }
      s.tick &+= 1
      s.entries[key] = CacheEntry(value: value, bytes: byteCount, lastUsedTick: s.tick)
      s.currentBytes += byteCount
    }
  }
}
