package import SerenaCore

/// A single flight shared by all callers, including the delay before its next connection.
package enum MCPConnectionMachine: StateMachine {
  package struct RetryPolicy: Sendable, Equatable {
    let attempts: Int
    let initial: Duration
    let maximum: Duration

    package init(attempts: Int, initial: Duration, maximum: Duration) {
      self.attempts = max(attempts, 1)
      self.initial = max(initial, .zero)
      self.maximum = max(maximum, self.initial)
    }

    /// Failure zero is the loss of a cached client, not a failed reconnect.
    func delay(after failures: Int) -> Duration? {
      guard failures < attempts else { return nil }
      guard failures > 0, initial > .zero else { return .zero }
      var delay = initial
      for _ in 1..<failures {
        guard delay < maximum - delay else { return maximum }
        delay += delay
      }
      return delay
    }
  }

  package enum State: Sendable, Equatable {
    case disconnected
    case connecting(Attempt, retryCount: Int)
    case backoff(Attempt, retryCount: Int)
    case connected(Attempt)
    case closed

    package var activeConnectAttempt: Attempt? {
      switch self {
      case .connecting(let attempt, _), .backoff(let attempt, _): return attempt
      case .disconnected, .connected, .closed: return nil
      }
    }
  }

  package enum Event: Sendable, Equatable {
    case connectRequested(delay: Duration = .zero)
    case backoffElapsed(Attempt)
    case connectSucceeded(attempt: Attempt)
    case connectFailed(attempt: Attempt, retry: RetryPolicy?)
    case connectionLost(attempt: Attempt)
    case allWaitersCancelled(attempt: Attempt)
    case close
  }

  package enum Effect: Sendable, Equatable {
    case startConnect(Attempt)
    case scheduleBackoff(Attempt, Duration)
    case cancelConnect(Attempt)
    case acceptClient(Attempt)
    case closeStaleClient(Attempt)
    case closeActiveClient
    case failWaiters
    case failWaitersClosed
  }

  package static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch event {
    case .connectRequested(let delay):
      if state == .closed { return .one(.failWaitersClosed) }
      guard state == .disconnected else { return .none }
      return begin(state: &state, sequence: &sequence, delay: delay, retryCount: 0)
    case .backoffElapsed(let timer):
      guard case .backoff(let current, let count) = state, timer == current else { return .none }
      return begin(state: &state, sequence: &sequence, delay: .zero, retryCount: count)
    case .connectSucceeded(let attempt):
      guard case .connecting(let current, _) = state, current == attempt else {
        return .one(.closeStaleClient(attempt))
      }
      state = .connected(attempt)
      return .one(.acceptClient(attempt))
    case .connectFailed(let attempt, let policy):
      guard case .connecting(let current, let count) = state, current == attempt else {
        return .none
      }
      guard count < Int.max, let delay = policy?.delay(after: count + 1) else {
        state = .disconnected
        return .one(.failWaiters)
      }
      return begin(state: &state, sequence: &sequence, delay: delay, retryCount: count + 1)
    case .connectionLost(let attempt):
      guard state == .connected(attempt) else { return .none }
      state = .disconnected
      return .one(.closeActiveClient)
    case .allWaitersCancelled(let attempt):
      guard state.activeConnectAttempt == attempt else { return .none }
      state = .disconnected
      return .one(.cancelConnect(attempt))
    case .close:
      defer { state = .closed }
      switch state {
      case .closed: return .none
      case .disconnected: return .one(.failWaitersClosed)
      case .connecting(let attempt, _), .backoff(let attempt, _):
        return .two(.cancelConnect(attempt), .failWaitersClosed)
      case .connected: return .two(.closeActiveClient, .failWaitersClosed)
      }
    }
  }

  private static func begin(
    state: inout State,
    sequence: inout AttemptSequence,
    delay: Duration,
    retryCount: Int
  ) -> Effects<Effect> {
    let attempt = sequence.next()
    if delay > .zero {
      state = .backoff(attempt, retryCount: retryCount)
      return .one(.scheduleBackoff(attempt, delay))
    }
    state = .connecting(attempt, retryCount: retryCount)
    return .one(.startConnect(attempt))
  }
}
