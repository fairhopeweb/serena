import SerenaRender
import Synchronization
import Testing

@testable import SerenaImage

private final class ImageTestGate: Sendable {
  private struct State: Sendable {
    var isOpen = false
    var nextID: UInt64 = 1
    var waiters: [UInt64: CheckedContinuation<Void, any Error>] = [:]
    var cancelledIDs: Set<UInt64> = []
  }

  private let state = Mutex(State())

  func wait() async throws {
    try Task.checkCancellation()
    let id: UInt64? = state.withLock { s in
      if s.isOpen { return nil }
      let next = s.nextID
      s.nextID &+= 1
      return next
    }
    guard let id else { return }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let immediate: Result<Void, any Error>? = state.withLock { s in
          if s.isOpen { return .success(()) }
          if s.cancelledIDs.remove(id) != nil { return .failure(CancellationError()) }
          s.waiters[id] = continuation
          return nil
        }
        if let immediate {
          continuation.resume(with: immediate)
        }
      }
    } onCancel: {
      let waiter: CheckedContinuation<Void, any Error>? = state.withLock { s in
        if let existing = s.waiters.removeValue(forKey: id) { return existing }
        if !s.isOpen { s.cancelledIDs.insert(id) }
        return nil
      }
      waiter?.resume(throwing: CancellationError())
    }
  }

  func open() {
    let waiters: [CheckedContinuation<Void, any Error>] = state.withLock { s in
      s.isOpen = true
      let pending = Array(s.waiters.values)
      s.waiters.removeAll()
      s.cancelledIDs.removeAll()
      return pending
    }
    for waiter in waiters {
      waiter.resume()
    }
  }
}

@Suite("ImageCache Concurrency, Generation Fencing & Cancellation")
struct ImageCacheConcurrencyTests {
  private static func solidFramebuffer(r: UInt8) -> RGBA8Framebuffer {
    RGBA8Framebuffer(width: 4, height: 4, clear: RGBA8Pixel(r: r, g: 40, b: 80, a: 255))
  }

  @Test("clear() while decode is in flight prevents stale completion from repopulating cache")
  func clearFencesInFlightDecode() async throws {
    let started = ImageTestGate()
    let releaseFirst = ImageTestGate()
    let callCount = Mutex(0)

    let cache = ImageCache(maxBytes: 16_384) { _, _ in
      let attempt: Int = callCount.withLock { count in
        count += 1
        return count
      }
      if attempt == 1 {
        started.open()
        try await releaseFirst.wait()
        return Self.solidFramebuffer(r: 10)
      }
      return Self.solidFramebuffer(r: 20)
    }

    let payload = Array("image-clear-fence".utf8)
    let key = ImageKey.from(bytes: payload)

    let firstTask = Task {
      try await cache.decodeAsync(payload)
    }
    try await started.wait()

    cache.clear()
    releaseFirst.open()

    let firstResult = try await firstTask.value
    #expect(firstResult.key == key)
    #expect(firstResult.framebuffer == Self.solidFramebuffer(r: 10))
    #expect(cache.cached(for: key) == nil)
    #expect(cache.stats.entryCount == 0)
    #expect(cache.stats.bytesUsed == 0)

    let secondResult = try await cache.decodeAsync(payload)
    #expect(secondResult.framebuffer == Self.solidFramebuffer(r: 20))
    #expect(cache.cached(for: key) == Self.solidFramebuffer(r: 20))
    #expect(cache.stats.entryCount == 1)
    #expect(callCount.withLock { $0 } == 2)
  }

  @Test("clear() during in-flight decode allows a fresh post-clear decode to populate cache")
  func clearAllowsFreshDecodeBeforeStaleCompletes() async throws {
    let firstStarted = ImageTestGate()
    let releaseFirst = ImageTestGate()
    let callCount = Mutex(0)

    let cache = ImageCache(maxBytes: 16_384) { _, _ in
      let attempt: Int = callCount.withLock { count in
        count += 1
        return count
      }
      if attempt == 1 {
        firstStarted.open()
        try await releaseFirst.wait()
        return Self.solidFramebuffer(r: 11)
      }
      return Self.solidFramebuffer(r: 99)
    }

    let payload = Array("image-clear-overlap".utf8)
    let key = ImageKey.from(bytes: payload)

    let staleTask = Task { try await cache.decodeAsync(payload) }
    try await firstStarted.wait()

    cache.clear()

    // Fresh decode completes and populates cache while the pre-clear decode is still in flight.
    let fresh = try await cache.decodeAsync(payload)
    #expect(fresh.framebuffer == Self.solidFramebuffer(r: 99))
    #expect(cache.cached(for: key) == Self.solidFramebuffer(r: 99))

    releaseFirst.open()
    let stale = try await staleTask.value
    #expect(stale.framebuffer == Self.solidFramebuffer(r: 11))

    // Stale completion must not overwrite the post-clear entry.
    #expect(cache.cached(for: key) == Self.solidFramebuffer(r: 99))
    #expect(callCount.withLock { $0 } == 2)
  }

  @Test("Cancelling one shared waiter returns promptly while remaining waiter still succeeds")
  func cancellingOneSharedWaiterPreservesDecodeForOtherWaiter() async throws {
    let started = ImageTestGate()
    let release = ImageTestGate()
    let decodeCount = Mutex(0)
    let decodeWasCancelled = Mutex(false)

    let cache = ImageCache(maxBytes: 16_384) { _, _ in
      decodeCount.withLock { $0 += 1 }
      started.open()
      do {
        try await release.wait()
      } catch is CancellationError {
        decodeWasCancelled.withLock { $0 = true }
        throw CancellationError()
      }
      return Self.solidFramebuffer(r: 77)
    }

    let payload = Array("shared-cancel-test".utf8)
    let waiter1 = Task { try await cache.decodeAsync(payload) }
    try await started.wait()

    let waiter2 = Task { try await cache.decodeAsync(payload) }
    while cache.stats.inFlightDeduplicatedCount < 1 {
      await Task.yield()
    }

    // Cancel waiter1 while decode is still blocked on `release`.
    // Waiter1 must fail promptly before `release.open()` is ever called.
    waiter1.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await waiter1.value
    }
    #expect(decodeWasCancelled.withLock { $0 } == false)

    release.open()
    let result2 = try await waiter2.value
    #expect(result2.framebuffer == Self.solidFramebuffer(r: 77))
    #expect(decodeCount.withLock { $0 } == 1)
    #expect(cache.cached(for: result2.key) == Self.solidFramebuffer(r: 77))
  }

  @Test("Cancelling the last waiter cancels the in-flight decode task cleanly")
  func cancellingLastWaiterCancelsDecodeTask() async throws {
    let started = ImageTestGate()
    let decodeCancelled = ImageTestGate()
    let release = ImageTestGate()
    let decodeCount = Mutex(0)

    let cache = ImageCache(maxBytes: 16_384) { _, _ in
      let attempt: Int = decodeCount.withLock { count in
        count += 1
        return count
      }
      if attempt == 1 {
        started.open()
        do {
          try await release.wait()
        } catch is CancellationError {
          decodeCancelled.open()
          throw CancellationError()
        }
        return Self.solidFramebuffer(r: 1)
      }
      return Self.solidFramebuffer(r: 2)
    }

    let payload = Array("last-waiter-cancel".utf8)
    let waiter = Task { try await cache.decodeAsync(payload) }
    try await started.wait()

    waiter.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await waiter.value
    }
    try await decodeCancelled.wait()
    #expect(cache.cached(for: ImageKey.from(bytes: payload)) == nil)

    // Subsequent decode starts fresh and populates the cache cleanly.
    let retry = try await cache.decodeAsync(payload)
    #expect(retry.framebuffer == Self.solidFramebuffer(r: 2))
    #expect(decodeCount.withLock { $0 } == 2)
  }

  @Test("Cancelling a detached generation leaves a newer flight for the same key joinable")
  func cancelInvalidatedDecodeDuringRetry() async throws {
    let first = ImageTestGate()
    let second = ImageTestGate()
    let release = ImageTestGate()
    let calls = Mutex(0)
    let cache = ImageCache { _, _ in
      let call = calls.withLock { count in
        count += 1
        return count
      }
      if call == 1 { first.open() } else { second.open() }
      try await release.wait()
      return Self.solidFramebuffer(r: UInt8(call))
    }
    let bytes: [UInt8] = [3, 2, 1]
    let stale = Task { try await cache.decodeAsync(bytes) }
    try await first.wait()
    cache.remove(for: ImageKey.from(bytes: bytes))
    let fresh = Task { try await cache.decodeAsync(bytes) }
    try await second.wait()
    stale.cancel()
    await #expect(throws: CancellationError.self) { _ = try await stale.value }
    let joined = Task { try await cache.decodeAsync(bytes) }
    while cache.stats.inFlightDeduplicatedCount == 0 && calls.withLock({ $0 }) == 2 {
      await Task.yield()
    }
    release.open()
    let result = try await fresh.value
    #expect(try await joined.value.framebuffer == result.framebuffer)
    #expect(calls.withLock { $0 } == 2)
    #expect(cache.cached(for: result.key) == Self.solidFramebuffer(r: 2))
  }

  @Test("Concurrent callers deduplicate to exactly one decode invocation")
  func concurrentCallersDecodeOnce() async throws {
    let started = ImageTestGate()
    let release = ImageTestGate()
    let decodeCount = Mutex(0)
    let callerCount = 16

    let cache = ImageCache(maxBytes: 16_384) { _, _ in
      decodeCount.withLock { $0 += 1 }
      started.open()
      try await release.wait()
      return Self.solidFramebuffer(r: 123)
    }

    let payload = Array("dedup-burst".utf8)
    let results = try await withThrowingTaskGroup(
      of: (key: ImageKey, framebuffer: RGBA8Framebuffer).self
    ) { group in
      for _ in 0..<callerCount {
        group.addTask {
          try await cache.decodeAsync(payload)
        }
      }
      try await started.wait()
      while cache.stats.inFlightDeduplicatedCount < callerCount - 1 {
        await Task.yield()
      }
      release.open()

      var collected: [(key: ImageKey, framebuffer: RGBA8Framebuffer)] = []
      for try await item in group {
        collected.append(item)
      }
      return collected
    }

    #expect(results.count == callerCount)
    #expect(decodeCount.withLock { $0 } == 1)
    #expect(cache.stats.decodeCount == 1)
    #expect(cache.stats.inFlightDeduplicatedCount == callerCount - 1)
    for item in results {
      #expect(item.framebuffer == Self.solidFramebuffer(r: 123))
    }
  }

  @Test("remove(for:) fences in-flight decode for that key and pre-cancelled callers skip decode")
  func removeFencesKeyAndPreCancelledSkipsDecode() async throws {
    let started = ImageTestGate()
    let release = ImageTestGate()
    let decodeCount = Mutex(0)

    let cache = ImageCache(maxBytes: 16_384) { _, _ in
      decodeCount.withLock { $0 += 1 }
      started.open()
      try await release.wait()
      return Self.solidFramebuffer(r: 55)
    }

    let payload = Array("remove-fence-key".utf8)
    let key = ImageKey.from(bytes: payload)

    let inFlight = Task { try await cache.decodeAsync(payload) }
    try await started.wait()
    cache.remove(for: key)
    release.open()

    let decoded = try await inFlight.value
    #expect(decoded.framebuffer == Self.solidFramebuffer(r: 55))
    #expect(cache.cached(for: key) == nil)
    #expect(decodeCount.withLock { $0 } == 1)

    let preCancelledGate = ImageTestGate()
    let preCancelled = Task {
      do { try await preCancelledGate.wait() } catch is CancellationError {}
      return try await cache.decodeAsync(Array("never-decoded".utf8))
    }
    preCancelled.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await preCancelled.value
    }
    #expect(decodeCount.withLock { $0 } == 1)
  }
}
