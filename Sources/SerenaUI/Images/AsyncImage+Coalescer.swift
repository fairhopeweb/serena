internal import SerenaImage
internal import SerenaRender

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

// MARK: - URL Fetch Coalescer Backed by ImageCache

/// Coordinates URL-level in-flight request deduplication and bounded LRU `URL -> ImageKey` fast
/// hits per `ImageCache` instance without retaining deallocated caches or storing `data:` URIs.
internal final class AsyncImageFetchCoalescer: Sendable {
  internal static let shared = AsyncImageFetchCoalescer()
  internal static let maxURLKeysPerCache = 512

  private struct FetchKey: Hashable, Sendable {
    let cacheID: ObjectIdentifier
    let loaderID: UInt64
    let url: URL
  }

  private struct CachedURLEntry: Sendable {
    let imageKey: ImageKey
    var lastTick: UInt64
  }

  private struct CacheBucket: Sendable {
    weak var cache: ImageCache?
    var tick: UInt64 = 0
    var urlKeys: [FetchKey: CachedURLEntry] = [:]
  }

  private struct State: Sendable {
    var buckets: [ObjectIdentifier: CacheBucket] = [:]
  }

  private let fetches = ImageCacheFlights<FetchKey, [UInt8], State>(cache: State())

  @concurrent
  internal func loadAndDecode(
    url: URL,
    loader: AsyncImageLoader,
    cache: ImageCache
  ) async throws -> (key: ImageKey, framebuffer: RGBA8Framebuffer) {
    try Task.checkCancellation()
    let isDataURI = (url.scheme ?? "").lowercased() == "data"
    let cacheID = ObjectIdentifier(cache)
    let fetchKey = FetchKey(cacheID: cacheID, loaderID: loader.identity, url: url)

    if !isDataURI, let knownKey = lookupCachedKey(fetchKey, cacheID: cacheID, cache: cache) {
      if let cachedFB = cache.cached(for: knownKey) {
        return (knownKey, cachedFB)
      }
      removeCachedKey(fetchKey, cacheID: cacheID, cache: cache)
    }

    let bytes = try await fetches.value(for: fetchKey) {
      try await loader.load(from: url)
    }
    try Task.checkCancellation()
    let decoded = try await cache.decodeAsync(bytes)
    try Task.checkCancellation()
    if !isDataURI {
      recordCachedKey(decoded.key, for: fetchKey, cache: cache)
    }
    return decoded
  }

  internal func cachedURLKeyCount(for cache: ImageCache) -> Int {
    let cacheID = ObjectIdentifier(cache)
    return fetches.withCache { s in
      pruneDeadBucketsLocked(&s)
      guard let bucket = s.buckets[cacheID], bucket.cache === cache else { return 0 }
      return bucket.urlKeys.count
    }
  }
}

extension AsyncImageFetchCoalescer {
  private func lookupCachedKey(
    _ key: FetchKey,
    cacheID: ObjectIdentifier,
    cache: ImageCache
  ) -> ImageKey? {
    fetches.withCache { s in
      pruneDeadBucketsLocked(&s)
      guard var bucket = s.buckets[cacheID] else { return nil }
      guard bucket.cache === cache else {
        s.buckets.removeValue(forKey: cacheID)
        return nil
      }
      if cache.stats.entryCount == 0 {
        bucket.urlKeys.removeAll(keepingCapacity: true)
        s.buckets[cacheID] = bucket
        return nil
      }
      guard var entry = bucket.urlKeys[key] else { return nil }
      bucket.tick &+= 1
      entry.lastTick = bucket.tick
      bucket.urlKeys[key] = entry
      s.buckets[cacheID] = bucket
      return entry.imageKey
    }
  }

  private func removeCachedKey(
    _ key: FetchKey,
    cacheID: ObjectIdentifier,
    cache: ImageCache
  ) {
    fetches.withCache { s in
      guard var bucket = s.buckets[cacheID], bucket.cache === cache else { return }
      bucket.urlKeys.removeValue(forKey: key)
      s.buckets[cacheID] = bucket
    }
  }

  private func recordCachedKey(_ imageKey: ImageKey, for key: FetchKey, cache: ImageCache) {
    let cacheID = ObjectIdentifier(cache)
    fetches.withCache { s in
      pruneDeadBucketsLocked(&s)
      var bucket: CacheBucket
      if let existing = s.buckets[cacheID], existing.cache === cache {
        bucket = existing
      } else {
        bucket = CacheBucket(cache: cache)
      }
      if bucket.urlKeys[key] == nil && bucket.urlKeys.count >= Self.maxURLKeysPerCache {
        if let oldestKey = bucket.urlKeys.min(by: { $0.value.lastTick < $1.value.lastTick })?.key {
          bucket.urlKeys.removeValue(forKey: oldestKey)
        }
      }
      bucket.tick &+= 1
      bucket.urlKeys[key] = CachedURLEntry(imageKey: imageKey, lastTick: bucket.tick)
      s.buckets[cacheID] = bucket
    }
  }

  private func pruneDeadBucketsLocked(_ s: inout State) {
    guard !s.buckets.isEmpty else { return }
    let deadIDs = s.buckets.keys.filter { s.buckets[$0]?.cache == nil }
    for id in deadIDs {
      s.buckets.removeValue(forKey: id)
    }
  }
}
