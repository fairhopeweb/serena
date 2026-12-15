import Synchronization

/// Identifies a wake observer within the binding that issued the token.
@frozen
package struct LiveWakeToken: BitwiseCopyable, Sendable, Equatable, Hashable {
  package let rawValue: UInt64

  @inlinable
  package init(rawValue: UInt64) {
    self.rawValue = rawValue
  }
}

/// Inline observer storage shared by live bindings. Only registration and removal mutate the
/// array; steady-state notifications share its buffer without allocating.
package struct LiveWakeObservers: ~Copyable, Sendable {
  struct Observer: Sendable {
    let token: LiveWakeToken
    let handler: @Sendable () -> Void
  }

  struct State: Sendable {
    var nextToken: UInt64 = 0
    var observers: [Observer] = []
  }

  private let hasObservers = Atomic<Bool>(false)
  private let state = Mutex(State())

  package init(_ onWake: (@Sendable () -> Void)?) {
    if let onWake {
      _ = add(onWake)
    }
  }

  package func add(_ handler: @escaping @Sendable () -> Void) -> LiveWakeToken {
    state.withLock { current in
      current.nextToken &+= 1
      let token = LiveWakeToken(rawValue: current.nextToken)
      current.observers.append(Observer(token: token, handler: handler))
      hasObservers.store(true, ordering: .sequentiallyConsistent)
      return token
    }
  }

  package func remove(_ token: LiveWakeToken) {
    let removed = state.withLock { current -> Observer? in
      guard let index = current.observers.firstIndex(where: { $0.token == token }) else {
        return nil
      }
      let observer = current.observers.remove(at: index)
      if current.observers.isEmpty {
        hasObservers.store(false, ordering: .sequentiallyConsistent)
      }
      return observer
    }
    // Releasing captures can reenter the binding through a deinitializer.
    withExtendedLifetime(removed) {}
  }

  /// Call after publishing and releasing any payload lock. Changes to the observer list affect
  /// subsequent notifications (including nested ones), not a snapshot already in flight.
  package func notify() {
    guard hasObservers.load(ordering: .sequentiallyConsistent) else { return }
    let snapshot = state.withLock { $0.observers }
    var index = 0
    while index < snapshot.count {
      snapshot[index].handler()
      index += 1
    }
  }
}
