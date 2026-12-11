import Synchronization

/// Deterministic virtual clock conforming to Swift's standard `Clock` protocol.
///
/// Drives headless snapshots, motion traces, scripted input replay, and `Swift Testing` suites
/// with exact virtual timestamps while sharing the same `Clock` abstraction as live wall time.
public final class VirtualClock: Clock, Sendable {
  @frozen
  public struct Instant: InstantProtocol, BitwiseCopyable, Sendable, Hashable {
    public let offset: Duration

    @inlinable
    public init(offset: Duration) {
      self.offset = offset
    }

    /// Time in fractional seconds since epoch `0`.
    @inlinable
    public var seconds: Double {
      let components = offset.components
      return Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }

    @inlinable
    public func advanced(by duration: Duration) -> Instant {
      Instant(offset: offset + duration)
    }

    @inlinable
    public func duration(to other: Instant) -> Duration {
      other.offset - offset
    }

    @inlinable
    public static func < (lhs: Instant, rhs: Instant) -> Bool {
      lhs.offset < rhs.offset
    }
  }

  private struct Waiter: ~Copyable, Sendable {
    let id: UInt64
    let deadline: Instant
    var continuation: Continuation<Void, any Error>

    consuming func resume() {
      continuation.resume()
    }

    consuming func resume(throwing error: any Error) {
      continuation.resume(throwing: error)
    }
  }

  private struct CountObserver: ~Copyable, Sendable {
    let id: UInt64
    let targetCount: Int
    var continuation: Continuation<Void, Never>

    consuming func resume() {
      continuation.resume()
    }
  }

  private struct State: ~Copyable, Sendable {
    var now: Instant
    var nextID: UInt64 = 0
    /// IDs allocated before entering `withTaskCancellationHandler` whose continuation registration
    /// has not yet acquired the lock. If `onCancel` runs first, it removes the ID here so the
    /// registration step observes cancellation immediately without hanging or leaking IDs.
    var pendingRegistrationIDs: Set<UInt64> = []
    var waiters = UniqueArray<Waiter>()
    var countObservers = UniqueArray<CountObserver>()
  }

  private enum SleepRegistration: ~Copyable {
    case suspended(UniqueArray<CountObserver>)
    case resumeNow(Continuation<Void, any Error>)
    case cancelNow(Continuation<Void, any Error>)
  }

  private let state: Mutex<State>

  public init(start: Instant = Instant(offset: .zero)) {
    self.state = Mutex(State(now: start))
  }

  public var now: Instant {
    state.withLock { $0.now }
  }

  public var minimumResolution: Duration {
    .nanoseconds(1)
  }

  /// Number of tasks currently suspended waiting for this virtual clock to advance.
  package var waiterCount: Int {
    state.withLock { $0.waiters.count }
  }

  /// Suspends until at least `count` sleepers are registered on this virtual clock, or until
  /// the calling task is cancelled.
  ///
  /// Eliminates `Task.yield()` flakiness in deterministic headless and unit tests.
  package func waitForWaiters(count: Int) async {
    if count <= 0 || Task.isCancelled {
      return
    }
    let observerID: UInt64? = state.withLock { current in
      if current.waiters.count >= count {
        return nil
      }
      current.nextID &+= 1
      let id = current.nextID
      current.pendingRegistrationIDs.insert(id)
      return id
    }
    guard let observerID else {
      return
    }

    await withTaskCancellationHandler {
      await withContinuation { continuation in
        var slot: Continuation<Void, Never>? = continuation
        let immediate: Continuation<Void, Never>? = state.withLock { current in
          guard let cont = slot.take() else {
            return nil
          }
          let stillPending = current.pendingRegistrationIDs.remove(observerID) != nil
          if !stillPending || Task.isCancelled || current.waiters.count >= count {
            return cont
          }
          current.countObservers.append(
            CountObserver(id: observerID, targetCount: count, continuation: cont)
          )
          return nil
        }
        if let immediate = consume immediate {
          immediate.resume()
        }
      }
    } onCancel: {
      let cancelled: CountObserver? = state.withLock { current in
        for index in 0..<current.countObservers.count {
          if current.countObservers[index].id == observerID {
            return current.countObservers.remove(at: index)
          }
        }
        current.pendingRegistrationIDs.remove(observerID)
        return nil
      }
      if let cancelled = consume cancelled {
        cancelled.resume()
      }
    }
  }

  /// Advances the virtual clock by `duration` and resumes any tasks whose deadline has been met.
  public func advance(by duration: Duration) {
    precondition(duration >= .zero, "VirtualClock cannot move backward")
    let dueWaiters: UniqueArray<Waiter> = state.withLock { current in
      let target = current.now.advanced(by: duration)
      return Self.collectDueWaiters(upTo: target, state: &current)
    }
    Self.resumeWaiters(dueWaiters)
  }

  /// Advances the virtual clock to `deadline` and resumes all due waiters in deadline order.
  public func advance(to deadline: Instant) {
    let dueWaiters: UniqueArray<Waiter> = state.withLock { current in
      Self.collectDueWaiters(upTo: deadline, state: &current)
    }
    Self.resumeWaiters(dueWaiters)
  }

  public func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
    try Task.checkCancellation()
    let waiterID: UInt64 = state.withLock { current in
      current.nextID &+= 1
      let id = current.nextID
      current.pendingRegistrationIDs.insert(id)
      return id
    }

    try await withTaskCancellationHandler {
      try await withContinuation(throwing: (any Error).self) { continuation in
        let result = registerWaiter(
          id: waiterID,
          deadline: deadline,
          continuation: continuation
        )
        switch consume result {
        case .suspended(let observers):
          Self.resumeObservers(observers)
        case .resumeNow(let ready):
          ready.resume()
        case .cancelNow(let cancelled):
          cancelled.resume(throwing: CancellationError())
        }
      }
    } onCancel: {
      let cancelled: Waiter? = state.withLock { current in
        for index in 0..<current.waiters.count {
          if current.waiters[index].id == waiterID {
            return current.waiters.remove(at: index)
          }
        }
        current.pendingRegistrationIDs.remove(waiterID)
        return nil
      }
      if let cancelled = consume cancelled {
        cancelled.resume(throwing: CancellationError())
      }
    }
  }

  private func registerWaiter(
    id waiterID: UInt64,
    deadline: Instant,
    continuation: consuming Continuation<Void, any Error>
  ) -> SleepRegistration {
    var slot: Continuation<Void, any Error>? = continuation
    return state.withLock { current in
      guard let cont = slot.take() else {
        preconditionFailure("VirtualClock registration closure invoked more than once")
      }
      let stillPending = current.pendingRegistrationIDs.remove(waiterID) != nil
      if !stillPending || Task.isCancelled {
        return .cancelNow(cont)
      }
      if current.now >= deadline {
        return .resumeNow(cont)
      }
      current.waiters.append(
        Waiter(id: waiterID, deadline: deadline, continuation: cont)
      )
      guard !current.countObservers.isEmpty else {
        return .suspended(UniqueArray<CountObserver>())
      }
      var ready = UniqueArray<CountObserver>()
      var pending = UniqueArray<CountObserver>()
      var existing = UniqueArray<CountObserver>()
      swap(&existing, &current.countObservers)
      while let observer = existing.popLast() {
        if current.waiters.count >= observer.targetCount {
          ready.append(observer)
        } else {
          pending.append(observer)
        }
      }
      current.countObservers = pending
      return .suspended(ready)
    }
  }

  private static func collectDueWaiters(
    upTo deadline: Instant,
    state current: inout State
  ) -> UniqueArray<Waiter> {
    guard deadline >= current.now else {
      preconditionFailure("VirtualClock cannot move backward")
    }
    current.now = deadline
    guard !current.waiters.isEmpty else {
      return UniqueArray<Waiter>()
    }

    var ready = UniqueArray<Waiter>()
    var remaining = UniqueArray<Waiter>()
    var existing = UniqueArray<Waiter>()
    swap(&existing, &current.waiters)

    while let waiter = existing.popLast() {
      if waiter.deadline <= deadline {
        insertSortedDescending(waiter, into: &ready)
      } else {
        remaining.append(waiter)
      }
    }
    current.waiters = remaining
    return ready
  }

  private static func insertSortedDescending(
    _ waiter: consuming Waiter,
    into list: inout UniqueArray<Waiter>
  ) {
    var index = list.count
    for i in 0..<list.count {
      let existingDeadline = list[i].deadline
      if waiter.deadline > existingDeadline
        || (waiter.deadline == existingDeadline && waiter.id > list[i].id)
      {
        index = i
        break
      }
    }
    list.insert(waiter, at: index)
  }

  private static func resumeWaiters(_ waiters: consuming UniqueArray<Waiter>) {
    var pending = consume waiters
    while let waiter = pending.popLast() {
      waiter.resume()
    }
  }

  private static func resumeObservers(_ observers: consuming UniqueArray<CountObserver>) {
    var pending = consume observers
    while let observer = pending.popLast() {
      observer.resume()
    }
  }
}
