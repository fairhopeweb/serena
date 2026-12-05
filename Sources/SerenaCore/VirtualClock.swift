import Synchronization

/// Deterministic virtual clock conforming to Swift's standard `Clock` protocol.
///
/// Drives headless snapshots, motion traces, scripted input replay, and `Swift Testing` suites
/// with exact virtual timestamps while sharing the same `Clock` abstraction as live wall time.
public final class VirtualClock: Clock, @unchecked Sendable {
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

  private struct Waiter {
    let id: UInt64
    let deadline: Instant
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct CountObserver {
    let targetCount: Int
    let continuation: CheckedContinuation<Void, Never>
  }

  private struct State {
    var now: Instant
    var nextWaiterID: UInt64 = 0
    var waiters: [Waiter] = []
    var countObservers: [CountObserver] = []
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
  public var waiterCount: Int {
    state.withLock { $0.waiters.count }
  }

  /// Suspends until at least `count` sleepers are registered on this virtual clock.
  ///
  /// Eliminates `Task.yield()` flakiness in deterministic headless and unit tests.
  public func waitForWaiters(count: Int) async {
    await withCheckedContinuation { continuation in
      let satisfied: Bool = state.withLock { current in
        if current.waiters.count >= count {
          return true
        }
        current.countObservers.append(
          CountObserver(targetCount: count, continuation: continuation)
        )
        return false
      }
      if satisfied {
        continuation.resume()
      }
    }
  }

  /// Advances the virtual clock by `duration` and resumes any tasks whose deadline has been met.
  public func advance(by duration: Duration) {
    precondition(duration >= .zero, "VirtualClock cannot move backward")
    let target = state.withLock { $0.now.advanced(by: duration) }
    advance(to: target)
  }

  /// Advances the virtual clock to `deadline` and resumes all due waiters in deadline order.
  public func advance(to deadline: Instant) {
    let dueWaiters: [Waiter] = state.withLock { current in
      guard deadline >= current.now else {
        preconditionFailure("VirtualClock cannot move backward")
      }
      current.now = deadline
      var ready: [Waiter] = []
      var remaining: [Waiter] = []
      for waiter in current.waiters {
        if waiter.deadline <= deadline {
          ready.append(waiter)
        } else {
          remaining.append(waiter)
        }
      }
      current.waiters = remaining
      ready.sort { lhs, rhs in
        if lhs.deadline != rhs.deadline {
          return lhs.deadline < rhs.deadline
        }
        return lhs.id < rhs.id
      }
      return ready
    }

    for waiter in dueWaiters {
      waiter.continuation.resume()
    }
  }

  public func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
    try Task.checkCancellation()
    let waiterID: UInt64 = state.withLock { current in
      current.nextWaiterID &+= 1
      return current.nextWaiterID
    }

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let (shouldResumeImmediately, satisfiedObservers): (Bool, [CountObserver]) =
          state.withLock { current in
            if current.now >= deadline {
              return (true, [])
            }
            current.waiters.append(
              Waiter(id: waiterID, deadline: deadline, continuation: continuation)
            )
            var readyObservers: [CountObserver] = []
            var pendingObservers: [CountObserver] = []
            for observer in current.countObservers {
              if current.waiters.count >= observer.targetCount {
                readyObservers.append(observer)
              } else {
                pendingObservers.append(observer)
              }
            }
            current.countObservers = pendingObservers
            return (false, readyObservers)
          }
        for observer in satisfiedObservers {
          observer.continuation.resume()
        }
        if shouldResumeImmediately {
          continuation.resume()
        }
      }
    } onCancel: {
      let cancelled: CheckedContinuation<Void, any Error>? = state.withLock { current in
        guard let index = current.waiters.firstIndex(where: { $0.id == waiterID }) else {
          return nil
        }
        return current.waiters.remove(at: index).continuation
      }
      cancelled?.resume(throwing: CancellationError())
    }
  }
}
