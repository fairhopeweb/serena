internal import SerenaImage
internal import SerenaRender
private import Synchronization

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

  private typealias WaiterContinuation = CheckedContinuation<[UInt8], any Error>

  private struct InFlightFetch: Sendable {
    let key: FetchKey
    var task: Task<Void, Never>?
    var activeWaiterIDs: Set<UInt64>
    var continuations: [UInt64: WaiterContinuation] = [:]
    var completedResult: Result<[UInt8], any Error>?
  }

  private final class WeakCacheBox: @unchecked Sendable {
    weak var cache: ImageCache?
    init(_ cache: ImageCache) { self.cache = cache }
  }

  private struct CachedURLEntry: Sendable {
    let imageKey: ImageKey
    var lastTick: UInt64
  }

  private struct CacheBucket: Sendable {
    let weakCache: WeakCacheBox
    var tick: UInt64 = 0
    var urlKeys: [FetchKey: CachedURLEntry] = [:]
  }

  private struct State: Sendable {
    var buckets: [ObjectIdentifier: CacheBucket] = [:]
    var inFlightByKey: [FetchKey: UInt64] = [:]
    var inFlightByID: [UInt64: InFlightFetch] = [:]
    var nextEntryID: UInt64 = 1
    var nextWaiterID: UInt64 = 1
  }

  private enum AcquireResult: Sendable {
    case start(entryID: UInt64, waiterID: UInt64)
    case join(entryID: UInt64, waiterID: UInt64)
  }

  private let state = Mutex<State>(State())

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

    let bytes = try await fetchBytesCoalesced(fetchKey: fetchKey, url: url, loader: loader)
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
    return state.withLock { s in
      pruneDeadBucketsLocked(&s)
      guard let bucket = s.buckets[cacheID], bucket.weakCache.cache === cache else { return 0 }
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
    state.withLock { s in
      pruneDeadBucketsLocked(&s)
      guard var bucket = s.buckets[cacheID] else { return nil }
      guard bucket.weakCache.cache === cache else {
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
    state.withLock { s in
      guard var bucket = s.buckets[cacheID], bucket.weakCache.cache === cache else { return }
      bucket.urlKeys.removeValue(forKey: key)
      s.buckets[cacheID] = bucket
    }
  }

  private func recordCachedKey(_ imageKey: ImageKey, for key: FetchKey, cache: ImageCache) {
    let cacheID = ObjectIdentifier(cache)
    state.withLock { s in
      pruneDeadBucketsLocked(&s)
      var bucket: CacheBucket
      if let existing = s.buckets[cacheID], existing.weakCache.cache === cache {
        bucket = existing
      } else {
        bucket = CacheBucket(weakCache: WeakCacheBox(cache))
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
    let deadIDs = s.buckets.keys.filter { s.buckets[$0]?.weakCache.cache == nil }
    for id in deadIDs {
      s.buckets.removeValue(forKey: id)
    }
  }

  private func fetchBytesCoalesced(
    fetchKey: FetchKey,
    url: URL,
    loader: AsyncImageLoader
  ) async throws -> [UInt8] {
    let acquired = acquireSlot(for: fetchKey)
    switch acquired {
    case .start(let entryID, let waiterID):
      let task = Task<Void, Never> {
        await self.runFetch(entryID: entryID, url: url, loader: loader)
      }
      attachTask(task, to: entryID)
      return try await awaitWaiter(entryID: entryID, waiterID: waiterID)
    case .join(let entryID, let waiterID):
      return try await awaitWaiter(entryID: entryID, waiterID: waiterID)
    }
  }

  private func acquireSlot(for key: FetchKey) -> AcquireResult {
    state.withLock { s in
      let waiterID = s.nextWaiterID
      s.nextWaiterID &+= 1
      if let existingID = s.inFlightByKey[key], var existing = s.inFlightByID[existingID] {
        existing.activeWaiterIDs.insert(waiterID)
        s.inFlightByID[existingID] = existing
        return .join(entryID: existingID, waiterID: waiterID)
      }
      let entryID = s.nextEntryID
      s.nextEntryID &+= 1
      s.inFlightByKey[key] = entryID
      s.inFlightByID[entryID] = InFlightFetch(key: key, activeWaiterIDs: [waiterID])
      return .start(entryID: entryID, waiterID: waiterID)
    }
  }

  private func attachTask(_ task: Task<Void, Never>, to entryID: UInt64) {
    state.withLock { s in
      guard var entry = s.inFlightByID[entryID], entry.completedResult == nil else { return }
      entry.task = task
      s.inFlightByID[entryID] = entry
    }
  }

  private func awaitWaiter(entryID: UInt64, waiterID: UInt64) async throws -> [UInt8] {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let immediate: Result<[UInt8], any Error>? = state.withLock { s in
          guard var entry = s.inFlightByID[entryID],
            entry.activeWaiterIDs.contains(waiterID)
          else {
            return .failure(CancellationError())
          }
          if let completed = entry.completedResult {
            entry.activeWaiterIDs.remove(waiterID)
            if entry.activeWaiterIDs.isEmpty {
              s.inFlightByID.removeValue(forKey: entryID)
            } else {
              s.inFlightByID[entryID] = entry
            }
            return completed
          }
          entry.continuations[waiterID] = continuation
          s.inFlightByID[entryID] = entry
          return nil
        }
        if let immediate {
          continuation.resume(with: immediate)
        }
      }
    } onCancel: {
      self.cancelWaiter(entryID: entryID, waiterID: waiterID)
    }
  }

  private func cancelWaiter(entryID: UInt64, waiterID: UInt64) {
    let cancellation: (WaiterContinuation?, Task<Void, Never>?) = state.withLock { s in
      guard var entry = s.inFlightByID[entryID] else { return (nil, nil) }
      let removed = entry.activeWaiterIDs.remove(waiterID) != nil
      let cont = entry.continuations.removeValue(forKey: waiterID)
      guard removed || cont != nil else { return (nil, nil) }
      var taskToCancel: Task<Void, Never>?
      if entry.activeWaiterIDs.isEmpty {
        if s.inFlightByKey[entry.key] == entryID {
          s.inFlightByKey.removeValue(forKey: entry.key)
        }
        if entry.completedResult == nil {
          taskToCancel = entry.task
        }
        s.inFlightByID.removeValue(forKey: entryID)
      } else {
        s.inFlightByID[entryID] = entry
      }
      return (cont, taskToCancel)
    }
    cancellation.0?.resume(throwing: CancellationError())
    cancellation.1?.cancel()
  }

  private func runFetch(entryID: UInt64, url: URL, loader: AsyncImageLoader) async {
    let result: Result<[UInt8], any Error>
    if Task.isCancelled {
      result = .failure(CancellationError())
    } else {
      do {
        result = .success(try await loader.load(from: url))
      } catch {
        result = .failure(error)
      }
    }
    let waiters: [WaiterContinuation] = state.withLock { s in
      guard var entry = s.inFlightByID[entryID] else { return [] }
      if s.inFlightByKey[entry.key] == entryID {
        s.inFlightByKey.removeValue(forKey: entry.key)
      }
      let pending = Array(entry.continuations.values)
      for id in entry.continuations.keys {
        entry.activeWaiterIDs.remove(id)
      }
      entry.continuations.removeAll()
      entry.task = nil
      if entry.activeWaiterIDs.isEmpty {
        s.inFlightByID.removeValue(forKey: entryID)
      } else {
        entry.completedResult = result
        s.inFlightByID[entryID] = entry
      }
      return pending
    }
    for continuation in waiters {
      continuation.resume(with: result)
    }
  }
}
