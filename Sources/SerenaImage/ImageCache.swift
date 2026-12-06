public import SerenaRef
private import Synchronization

/// Snapshot of `ImageCache` occupancy and deduplication telemetry.
@frozen
public struct ImageCacheStats: BitwiseCopyable, Sendable, Equatable {
  public let entryCount: Int
  public let bytesUsed: Int
  public let decodeCount: Int
  public let cacheHitCount: Int
  public let inFlightDeduplicatedCount: Int
  public let evictionCount: Int
}

/// Thread-safe, `Mutex`-backed content-addressed image cache with `@concurrent` off-actor
/// decoding and in-flight task deduplication.
public final class ImageCache: Sendable {
  private struct CacheEntry: Sendable {
    var framebuffer: RGBA8Framebuffer
    var byteCount: Int
    var lastUsedTick: UInt64
  }

  private struct State: Sendable {
    var entries: [ImageKey: CacheEntry] = [:]
    var inFlight: [ImageKey: Task<Result<RGBA8Framebuffer, ImageError>, Never>] = [:]
    var currentBytes = 0
    var tick: UInt64 = 0
    var decodeCount = 0
    var cacheHitCount = 0
    var inFlightDeduplicatedCount = 0
    var evictionCount = 0
  }

  private enum AcquireResult: Sendable {
    case hit(RGBA8Framebuffer)
    case join(Task<Result<RGBA8Framebuffer, ImageError>, Never>)
  }

  public let maxBytes: Int
  private let state: Mutex<State>

  public init(maxBytes: Int = 64 * 1_024 * 1_024) {
    precondition(maxBytes > 0, "ImageCache maxBytes must be positive")
    self.maxBytes = maxBytes
    self.state = Mutex(State())
  }

  public var stats: ImageCacheStats {
    state.withLock { s in
      ImageCacheStats(
        entryCount: s.entries.count,
        bytesUsed: s.currentBytes,
        decodeCount: s.decodeCount,
        cacheHitCount: s.cacheHitCount,
        inFlightDeduplicatedCount: s.inFlightDeduplicatedCount,
        evictionCount: s.evictionCount
      )
    }
  }

  /// Synchronously looks up a cached framebuffer for `key`, refreshing its LRU rank on hit.
  public func cached(for key: ImageKey) -> RGBA8Framebuffer? {
    state.withLock { s in
      guard var entry = s.entries[key] else { return nil }
      s.tick &+= 1
      entry.lastUsedTick = s.tick
      s.entries[key] = entry
      s.cacheHitCount += 1
      return entry.framebuffer
    }
  }

  /// Inserts a decoded framebuffer directly into the cache, evicting LRU entries as needed.
  public func store(_ framebuffer: RGBA8Framebuffer, for key: ImageKey) {
    state.withLock { s in
      insertLocked(&s, framebuffer: framebuffer, for: key)
    }
  }

  /// Removes a single entry from the cache.
  public func remove(for key: ImageKey) {
    state.withLock { s in
      if let removed = s.entries.removeValue(forKey: key) {
        s.currentBytes = max(s.currentBytes - removed.byteCount, 0)
      }
    }
  }

  /// Evicts all completed entries from the cache.
  public func clear() {
    state.withLock { s in
      s.entries.removeAll(keepingCapacity: true)
      s.currentBytes = 0
    }
  }

  /// Decodes `bytes` asynchronously on the concurrent executor, deduplicating cached and
  /// simultaneous in-flight requests sharing the same `ImageKey`.
  @concurrent
  public func decodeAsync(
    _ bytes: [UInt8],
    targetSize: (width: Int, height: Int)? = nil
  ) async throws(ImageError) -> (key: ImageKey, framebuffer: RGBA8Framebuffer) {
    guard !bytes.isEmpty else { throw .emptyInput }
    if let size = targetSize {
      try ImageDecoder.validateDimensions(width: size.width, height: size.height)
    }
    let key = ImageKey.from(
      bytes: bytes,
      targetWidth: targetSize?.width ?? 0,
      targetHeight: targetSize?.height ?? 0
    )
    let acquired: AcquireResult = state.withLock { s in
      if var entry = s.entries[key] {
        s.tick &+= 1
        entry.lastUsedTick = s.tick
        s.entries[key] = entry
        s.cacheHitCount += 1
        return .hit(entry.framebuffer)
      }
      if let existing = s.inFlight[key] {
        s.inFlightDeduplicatedCount += 1
        return .join(existing)
      }
      let task = Task<Result<RGBA8Framebuffer, ImageError>, Never> {
        let result = await Self.decodeWorker(bytes: bytes, targetSize: targetSize)
        self.finishInFlight(key: key, result: result)
        return result
      }
      s.inFlight[key] = task
      return .join(task)
    }

    switch acquired {
    case .hit(let framebuffer):
      return (key: key, framebuffer: framebuffer)
    case .join(let task):
      let result = await task.value
      switch result {
      case .success(let framebuffer):
        return (key: key, framebuffer: framebuffer)
      case .failure(let error):
        throw error
      }
    }
  }

  @concurrent
  private static func decodeWorker(
    bytes: [UInt8],
    targetSize: (width: Int, height: Int)?
  ) async -> Result<RGBA8Framebuffer, ImageError> {
    do {
      return .success(try ImageDecoder.decode(bytes, targetSize: targetSize))
    } catch {
      return .failure(error)
    }
  }

  private func finishInFlight(key: ImageKey, result: Result<RGBA8Framebuffer, ImageError>) {
    state.withLock { s in
      s.inFlight.removeValue(forKey: key)
      if case .success(let framebuffer) = result {
        s.decodeCount += 1
        insertLocked(&s, framebuffer: framebuffer, for: key)
      }
    }
  }

  private func insertLocked(
    _ s: inout State,
    framebuffer: RGBA8Framebuffer,
    for key: ImageKey
  ) {
    let byteCount = framebuffer.bytes.count
    if let previous = s.entries.removeValue(forKey: key) {
      s.currentBytes = max(s.currentBytes - previous.byteCount, 0)
    }
    guard byteCount <= maxBytes else { return }
    while !s.entries.isEmpty && s.currentBytes + byteCount > maxBytes {
      var victimKey: ImageKey?
      var oldestTick = UInt64.max
      for (candidateKey, entry) in s.entries where entry.lastUsedTick < oldestTick {
        oldestTick = entry.lastUsedTick
        victimKey = candidateKey
      }
      guard let evictKey = victimKey else { break }
      if let removed = s.entries.removeValue(forKey: evictKey) {
        s.currentBytes = max(s.currentBytes - removed.byteCount, 0)
        s.evictionCount += 1
      }
    }
    s.tick &+= 1
    s.entries[key] = CacheEntry(
      framebuffer: framebuffer,
      byteCount: byteCount,
      lastUsedTick: s.tick
    )
    s.currentBytes += byteCount
  }
}
