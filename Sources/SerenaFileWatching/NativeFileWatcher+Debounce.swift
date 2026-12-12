private import SerenaCore
private import Synchronization

extension WatcherCore {
  /// Kernel waits round up so the timeout never expires before the reducer's deadline.
  var debounceTimeoutMs: Int32? {
    control.withLock { state in
      guard case .debouncing(_, _, let deadline) = state.lifecycle else { return nil }
      let remaining = ContinuousClock.now.duration(to: deadline)
      if remaining <= .zero { return 0 }
      let components = remaining.components
      let ms =
        components.seconds * 1_000
        + (components.attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
      return Int32(clamping: ms)
    }
  }

  func recordChange() {
    control.withLock { state in
      _ = state.step(.changeDetected(until: .now + .milliseconds(debounceMs)))
    }
  }

  func flushIfDue() {
    let shouldEmit = control.withLock { state in
      guard case .debouncing(_, let timer, _) = state.lifecycle else { return false }
      return state.step(.timerFired(timer, now: .now)) == .one(.invalidate)
    }
    if shouldEmit { continuation.yield(()) }
  }
}
