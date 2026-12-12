private import Synchronization

/// One producer per key, with independent cancellation for every caller. The owner's cache lives
/// under the same lock so a miss, joining a flight and publishing a result are atomic with respect
/// to invalidation. A flight's first waiter ID doubles as its generation token.
package final class ImageCacheFlights<Key: Hashable & Sendable, Value: Sendable, Cache: Sendable>:
  Sendable
{
  private typealias Waiter = CheckedContinuation<Value, any Error>

  private struct Flight: Sendable {
    let task: Task<Void, Never>
    var waiters: [UInt64: Waiter]
  }

  private struct State: Sendable {
    var cache: Cache
    var current: [Key: UInt64] = [:]
    var running: [UInt64: Flight] = [:]
    var flightForWaiter: [UInt64: UInt64] = [:]
  }

  private let nextID = Atomic<UInt64>(1)
  private let state: Mutex<State>

  package init(cache: Cache) {
    state = Mutex(State(cache: cache))
  }

  package func withCache<T: Sendable>(_ body: (inout Cache) -> T) -> T {
    state.withLock { body(&$0.cache) }
  }

  /// Detach one key or all keys. Existing waiters still receive their producer's result, but
  /// subsequent requests can't join it and completion can no longer publish into the cache.
  package func invalidate(_ key: Key? = nil, remove: (inout Cache) -> Void) {
    state.withLock { s in
      if let key {
        s.current[key] = nil
      } else {
        s.current.removeAll(keepingCapacity: true)
      }
      remove(&s.cache)
    }
  }

  package func value(
    for key: Key,
    cached: (inout Cache) -> Value? = { _ in nil },
    joined: (inout Cache) -> Void = { _ in },
    completed: @escaping @Sendable (inout Cache, Value, _ isCurrent: Bool) -> Void = { _, _, _ in },
    operation: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    let id = nextID.wrappingAdd(1, ordering: .relaxed).oldValue
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let immediate: Result<Value, any Error>? = state.withLock { s in
          // Register the continuation and producer in one transaction. Cancellation either
          // precedes this check or finds the waiter; completion never sees a partial registration.
          guard !Task.isCancelled else { return .failure(CancellationError()) }
          if let hit = cached(&s.cache) { return .success(hit) }
          if let flightID = s.current[key] {
            s.flightForWaiter[id] = flightID
            s.running[flightID]?.waiters[id] = continuation
            joined(&s.cache)
          } else {
            let task = Task {
              let result: Result<Value, any Error>
              do {
                try Task.checkCancellation()
                result = .success(try await operation())
              } catch {
                result = .failure(error)
              }
              finish(key, id: id, result: result, completed: completed)
            }
            s.current[key] = id
            s.flightForWaiter[id] = id
            s.running[id] = Flight(task: task, waiters: [id: continuation])
          }
          return nil
        }
        if let immediate { continuation.resume(with: immediate) }
      }
    } onCancel: {
      self.cancel(key, waiter: id)
    }
  }

  private func cancel(_ key: Key, waiter id: UInt64) {
    let (waiter, task): (Waiter?, Task<Void, Never>?) = state.withLock { s in
      guard let flightID = s.flightForWaiter.removeValue(forKey: id) else { return (nil, nil) }
      let waiter = s.running[flightID]?.waiters.removeValue(forKey: id)
      guard s.running[flightID]?.waiters.isEmpty == true else { return (waiter, nil) }
      if s.current[key] == flightID { s.current[key] = nil }
      return (waiter, s.running.removeValue(forKey: flightID)?.task)
    }
    waiter?.resume(throwing: CancellationError())
    task?.cancel()
  }

  private func finish(
    _ key: Key, id: UInt64, result: Result<Value, any Error>,
    completed: (inout Cache, Value, Bool) -> Void
  ) {
    let flight = state.withLock { s -> Flight? in
      guard let flight = s.running.removeValue(forKey: id) else { return nil }
      let isCurrent = s.current[key] == id
      if isCurrent { s.current[key] = nil }
      for waiter in flight.waiters.keys { s.flightForWaiter[waiter] = nil }
      if case .success(let value) = result { completed(&s.cache, value, isCurrent) }
      return flight
    }
    guard let flight else { return }
    for waiter in flight.waiters.values { waiter.resume(with: result) }
  }
}
