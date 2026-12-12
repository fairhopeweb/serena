package import SerenaCore

/// The first change arms a fixed coalescing window, so sustained writes cannot starve readers.
package enum FileWatcherMachine: StateMachine {
  package enum State: Sendable, Equatable {
    case starting
    case watching(NativeFileWatcherBackend)
    case debouncing(NativeFileWatcherBackend, Attempt, until: ContinuousClock.Instant)
    case pollingFallback
    case stopped

    package var backend: NativeFileWatcherBackend {
      switch self {
      case .watching(let active), .debouncing(let active, _, _): return active
      case .starting, .pollingFallback, .stopped: return .polling
      }
    }

    package var isPollingFallbackActive: Bool { self == .pollingFallback }
    package var isStopped: Bool { self == .stopped }
  }

  package enum Event: Sendable, Equatable {
    case backendReady(NativeFileWatcherBackend)
    case changeDetected(until: ContinuousClock.Instant)
    case timerFired(Attempt, now: ContinuousClock.Instant)
    case fallbackToPolling
    case pollChanged
    case stopRequested
  }

  package enum Effect: Sendable, Equatable {
    case activateBackend(NativeFileWatcherBackend)
    case invalidate
    case enterPollingFallback
    case wakeAndStop
  }

  package static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.stopped, _):
      return .none
    case (_, .stopRequested):
      state = .stopped
      return .one(.wakeAndStop)
    case (.starting, .backendReady(.polling)), (.starting, .fallbackToPolling):
      state = .pollingFallback
      return .one(.enterPollingFallback)
    case (.starting, .backendReady(let backend)):
      state = .watching(backend)
      return .one(.activateBackend(backend))
    case (.watching(let backend), .changeDetected(let deadline)):
      state = .debouncing(backend, sequence.next(), until: deadline)
      return .none
    case (.debouncing(let backend, let active, let deadline), .timerFired(let timer, let now)):
      guard timer == active, now >= deadline else { return .none }
      state = .watching(backend)
      return .one(.invalidate)
    case (.watching, .fallbackToPolling), (.debouncing, .fallbackToPolling):
      state = .pollingFallback
      // A failed kernel wait may hide an edit. Establish the baseline before waking the reader.
      return .two(.enterPollingFallback, .invalidate)
    case (.pollingFallback, .pollChanged):
      return .one(.invalidate)
    default:
      return .none
    }
  }
}
