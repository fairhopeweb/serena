private import SerenaCore
private import Synchronization

internal struct PendingWatchBatch: Sendable {
  var rootPath = ""
  var paths: Set<String> = []
  var kind: NativeFileWatchEventKind = .modified
}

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

  func recordChange(
    path: String, rootPath: String, kind: NativeFileWatchEventKind, overrideKind: Bool = false
  ) {
    let effects = control.withLock {
      $0.step(.changeDetected(until: .now + .milliseconds(debounceMs)))
    }
    guard case .one(.collectChange) = effects else { return }
    if pending.paths.isEmpty {
      pending.rootPath = rootPath
      pending.kind = kind
    } else if overrideKind || kind == .created || kind == .deleted || kind == .renamed {
      pending.kind = kind
    }
    pending.paths.insert(path)
  }

  func flushIfDue() {
    let shouldEmit = control.withLock { state in
      guard case .debouncing(_, let timer, _) = state.lifecycle else { return false }
      return state.step(.timerFired(timer, now: .now)) == .one(.emitBatch)
    }
    if shouldEmit { emitBatch() }
  }

  func emitBatch() {
    let event = NativeFileWatchEvent(
      rootPath: pending.rootPath, paths: pending.paths.sorted(), kind: pending.kind
    )
    pending.paths.removeAll(keepingCapacity: true)
    continuation.yield(event)
  }
}
