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
/// decoding, generation-fenced invalidation, and cancellable in-flight deduplication.
public final class ImageCache: Sendable {
  internal typealias CustomDecoder =
    @Sendable (
      _ bytes: [UInt8],
      _ targetSize: (width: Int, height: Int)?
    ) async throws -> RGBA8Framebuffer

  private typealias WaiterContinuation = CheckedContinuation<RGBA8Framebuffer, any Error>

  private enum DecodeBackend: Sendable {
    case standard
    case custom(CustomDecoder)
  }

  private struct CacheEntry: Sendable {
    var framebuffer: RGBA8Framebuffer
    var byteCount: Int
    var lastUsedTick: UInt64
  }

  private struct InFlightEntry: Sendable {
    let key: ImageKey
    let generation: UInt64
    var shouldPopulateCache: Bool = true
    var task: Task<Void, Never>?
    var activeWaiterIDs: Set<UInt64>
    var continuations: [UInt64: WaiterContinuation] = [:]
    var completedResult: Result<RGBA8Framebuffer, any Error>?
  }

  private struct State: Sendable {
    var entries: [ImageKey: CacheEntry] = [:]
    var inFlightByKey: [ImageKey: UInt64] = [:]
    var inFlightByID: [UInt64: InFlightEntry] = [:]
    var currentBytes = 0
    var tick: UInt64 = 0
    var generation: UInt64 = 0
    var nextEntryID: UInt64 = 1
    var nextWaiterID: UInt64 = 1
    var decodeCount = 0
    var cacheHitCount = 0
    var inFlightDeduplicatedCount = 0
    var evictionCount = 0
  }

  private enum AcquireResult: Sendable {
    case hit(RGBA8Framebuffer)
    case start(entryID: UInt64, waiterID: UInt64)
    case join(entryID: UInt64, waiterID: UInt64)
  }

  public let maxBytes: Int
  private let backend: DecodeBackend
  private let state: Mutex<State>

  public init(maxBytes: Int = 64 * 1_024 * 1_024) {
    precondition(maxBytes > 0, "ImageCache maxBytes must be positive")
    self.maxBytes = maxBytes
    self.backend = .standard
    self.state = Mutex(State())
  }

  internal init(maxBytes: Int = 64 * 1_024 * 1_024, decoder: @escaping CustomDecoder) {
    precondition(maxBytes > 0, "ImageCache maxBytes must be positive")
    self.maxBytes = maxBytes
    self.backend = .custom(decoder)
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

  /// Removes a single entry from the cache and fences any in-flight decode for `key`.
  public func remove(for key: ImageKey) {
    state.withLock { s in
      if let removed = s.entries.removeValue(forKey: key) {
        s.currentBytes = max(s.currentBytes - removed.byteCount, 0)
      }
      if let existingID = s.inFlightByKey.removeValue(forKey: key) {
        s.inFlightByID[existingID]?.shouldPopulateCache = false
      }
    }
  }

  /// Evicts all completed entries from the cache and invalidates prior in-flight decodes so they
  /// do not repopulate the cache on completion.
  public func clear() {
    state.withLock { s in
      s.generation &+= 1
      s.entries.removeAll(keepingCapacity: true)
      s.inFlightByKey.removeAll(keepingCapacity: true)
      s.currentBytes = 0
    }
  }

  /// Decodes `bytes` asynchronously off-actor, deduplicating cached and simultaneous in-flight
  /// requests sharing the same `ImageKey`.
  ///
  /// Cancelling a caller throws `CancellationError` promptly without cancelling shared decodes
  /// that still have other active waiters. If the last waiter cancels, the decode task is
  /// cancelled.
  @concurrent
  public func decodeAsync(
    _ bytes: [UInt8],
    targetSize: (width: Int, height: Int)? = nil
  ) async throws -> (key: ImageKey, framebuffer: RGBA8Framebuffer) {
    try Task.checkCancellation()
    guard !bytes.isEmpty else { throw ImageError.emptyInput }
    if let size = targetSize {
      try ImageDecoder.validateDimensions(width: size.width, height: size.height)
    }
    let key = ImageKey.from(
      bytes: bytes,
      targetWidth: targetSize?.width ?? 0,
      targetHeight: targetSize?.height ?? 0
    )
    try Task.checkCancellation()

    let acquired = acquireDecodeSlot(for: key)
    switch acquired {
    case .hit(let framebuffer):
      return (key: key, framebuffer: framebuffer)
    case .start(let entryID, let waiterID):
      let task = Task<Void, Never> {
        await self.runDecode(entryID: entryID, bytes: bytes, targetSize: targetSize)
      }
      attachTask(task, to: entryID)
      let framebuffer = try await awaitInFlight(entryID: entryID, waiterID: waiterID)
      return (key: key, framebuffer: framebuffer)
    case .join(let entryID, let waiterID):
      let framebuffer = try await awaitInFlight(entryID: entryID, waiterID: waiterID)
      return (key: key, framebuffer: framebuffer)
    }
  }
}

extension ImageCache {
  private func acquireDecodeSlot(for key: ImageKey) -> AcquireResult {
    state.withLock { s in
      if var entry = s.entries[key] {
        s.tick &+= 1
        entry.lastUsedTick = s.tick
        s.entries[key] = entry
        s.cacheHitCount += 1
        return .hit(entry.framebuffer)
      }
      let waiterID = s.nextWaiterID
      s.nextWaiterID &+= 1
      if let existingID = s.inFlightByKey[key], var existing = s.inFlightByID[existingID] {
        existing.activeWaiterIDs.insert(waiterID)
        s.inFlightByID[existingID] = existing
        s.inFlightDeduplicatedCount += 1
        return .join(entryID: existingID, waiterID: waiterID)
      }
      let entryID = s.nextEntryID
      s.nextEntryID &+= 1
      s.inFlightByKey[key] = entryID
      s.inFlightByID[entryID] = InFlightEntry(
        key: key,
        generation: s.generation,
        activeWaiterIDs: [waiterID]
      )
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

  private func awaitInFlight(
    entryID: UInt64,
    waiterID: UInt64
  ) async throws -> RGBA8Framebuffer {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let immediate: Result<RGBA8Framebuffer, any Error>? = state.withLock { s in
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
    let cancellation: (continuation: WaiterContinuation?, taskToCancel: Task<Void, Never>?) =
      state.withLock { s in
        guard var entry = s.inFlightByID[entryID] else {
          return (nil, nil)
        }
        let removedActive = entry.activeWaiterIDs.remove(waiterID) != nil
        let continuation = entry.continuations.removeValue(forKey: waiterID)
        guard removedActive || continuation != nil else {
          return (nil, nil)
        }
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
        return (continuation, taskToCancel)
      }
    cancellation.continuation?.resume(throwing: CancellationError())
    cancellation.taskToCancel?.cancel()
  }

  private func runDecode(
    entryID: UInt64,
    bytes: [UInt8],
    targetSize: (width: Int, height: Int)?
  ) async {
    if Task.isCancelled {
      finishInFlight(entryID: entryID, result: .failure(CancellationError()))
      return
    }
    let result: Result<RGBA8Framebuffer, any Error>
    switch backend {
    case .standard:
      result = Self.decodeStandard(bytes: bytes, targetSize: targetSize)
    case .custom(let customDecode):
      do {
        result = .success(try await customDecode(bytes, targetSize))
      } catch {
        result = .failure(error)
      }
    }
    finishInFlight(entryID: entryID, result: result)
  }

  private static func decodeStandard(
    bytes: [UInt8],
    targetSize: (width: Int, height: Int)?
  ) -> Result<RGBA8Framebuffer, any Error> {
    do {
      return .success(try ImageDecoder.decode(bytes, targetSize: targetSize))
    } catch {
      return .failure(error)
    }
  }

  private func finishInFlight(
    entryID: UInt64,
    result: Result<RGBA8Framebuffer, any Error>
  ) {
    let waitersToResume: [WaiterContinuation] = state.withLock { s in
      guard var entry = s.inFlightByID[entryID] else {
        return []
      }
      if s.inFlightByKey[entry.key] == entryID {
        s.inFlightByKey.removeValue(forKey: entry.key)
      }
      if case .success(let framebuffer) = result {
        s.decodeCount += 1
        if entry.generation == s.generation && entry.shouldPopulateCache {
          insertLocked(&s, framebuffer: framebuffer, for: entry.key)
        }
      }
      let continuations = Array(entry.continuations.values)
      for waiterID in entry.continuations.keys {
        entry.activeWaiterIDs.remove(waiterID)
      }
      entry.continuations.removeAll()
      entry.task = nil
      if entry.activeWaiterIDs.isEmpty {
        s.inFlightByID.removeValue(forKey: entryID)
      } else {
        entry.completedResult = result
        s.inFlightByID[entryID] = entry
      }
      return continuations
    }
    for continuation in waitersToResume {
      continuation.resume(with: result)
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
