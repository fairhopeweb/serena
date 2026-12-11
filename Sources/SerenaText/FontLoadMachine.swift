package import SerenaCore

/// A drained asynchronous system font request stamped with its monotonic `Attempt` fencing token.
package struct FontLoadTicket: Sendable, Equatable, Hashable {
  package let attempt: Attempt
  package let request: SystemFontLoadRequest

  package init(attempt: Attempt, request: SystemFontLoadRequest) {
    self.attempt = attempt
    self.request = request
  }
}

/// Deterministic `Attempt`-fenced state machine managing deduplicated async system font loads,
/// per-script coalescing, bounded negative-miss memoization, and policy/catalog/locale
/// epoch resets.
package enum FontLoadMachine: StateMachine {
  internal enum EntryState: Sendable, Equatable {
    case pending
    case inFlight(Attempt)
  }

  internal enum ScriptState: Sendable, Equatable {
    case pending(suppressed: Bool)
    case inFlight(Attempt, suppressed: Bool)

    var suppressed: Bool {
      get {
        switch self {
        case .pending(let suppressed), .inFlight(_, let suppressed):
          return suppressed
        }
      }
      set {
        switch self {
        case .pending:
          self = .pending(suppressed: newValue)
        case .inFlight(let attempt, _):
          self = .inFlight(attempt, suppressed: newValue)
        }
      }
    }
  }

  package static let defaultMaxTrackedEntries: Int = 4_096
  /// Limit automatic re-commits without progress, independent of either negative cache.
  internal static let maxAutomaticRetriesPerScript = 8

  package struct State: Sendable, Equatable {
    /// Current policy/catalog/locale epoch token; completions with an older `Attempt` are stale.
    package internal(set) var epochAttempt: Attempt
    /// Deduplicated requests queued for the next drain batch.
    package internal(set) var pendingRequests: [SystemFontLoadRequest]
    internal var entries: [NormalizedSystemFontKey: EntryState]
    internal var scripts: [InFlightScriptKey: ScriptState]
    internal var automaticRetries: [UnicodeScript: Int] = [:]
    internal var resolvedFamilyKeys: Set<NormalizedSystemFontKey>
    internal var failedKeys: Set<NormalizedSystemFontKey>
    package let maxTrackedEntries: Int

    package init(
      epochAttempt: Attempt = Attempt(rawValue: 0),
      maxTrackedEntries: Int = FontLoadMachine.defaultMaxTrackedEntries
    ) {
      self.epochAttempt = epochAttempt
      self.pendingRequests = []
      self.entries = [:]
      self.scripts = [:]
      self.resolvedFamilyKeys = []
      self.failedKeys = []
      self.maxTrackedEntries = max(maxTrackedEntries, 1)
    }

    /// Returns the active in-flight `Attempt` for `request`, or `nil` when not currently in flight.
    package func activeAttempt(for request: SystemFontLoadRequest) -> Attempt? {
      let key = NormalizedSystemFontKey(request)
      if case .inFlight(let attempt) = entries[key] {
        return attempt
      }
      return nil
    }

    internal func hasFailedOrResolvedFamily(_ key: NormalizedSystemFontKey) -> Bool {
      failedKeys.contains(key) || resolvedFamilyKeys.contains(key)
    }

    internal mutating func recordFailedKey(_ key: NormalizedSystemFontKey) {
      if failedKeys.count >= maxTrackedEntries && !failedKeys.contains(key) {
        Self.pruneQuarter(&failedKeys)
      }
      failedKeys.insert(key)
    }

    internal mutating func recordResolvedFamilyKey(_ key: NormalizedSystemFontKey) {
      if resolvedFamilyKeys.count >= maxTrackedEntries && !resolvedFamilyKeys.contains(key) {
        Self.pruneQuarter(&resolvedFamilyKeys)
      }
      resolvedFamilyKeys.insert(key)
    }

    private static func pruneQuarter<T: Hashable>(_ set: inout Set<T>) {
      let dropCount = max(1, set.count / 4)
      for key in set.prefix(dropCount) {
        set.remove(key)
      }
    }
  }

  package enum Event: Sendable, Equatable {
    case enqueue(SystemFontLoadRequest)
    case drainPending
    case complete(request: SystemFontLoadRequest, attempt: Attempt, succeeded: Bool)
    case recordResolvedFamily(SystemFontLoadRequest)
    case recordFailed(SystemFontLoadRequest)
    case clearResolvedFamilies
    case resetEpoch
  }

  package enum Effect: Sendable, Equatable {
    case dispatch([FontLoadTicket])
    case install(request: SystemFontLoadRequest, attempt: Attempt)
    case invalidateCachesAfterSuppressedMiss
    case ignoreStaleCompletion(request: SystemFontLoadRequest, attempt: Attempt)
  }

  package static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch event {
    case .enqueue(let request):
      return handleEnqueue(request, state: &state)
    case .drainPending:
      return handleDrainPending(state: &state, sequence: &sequence)
    case .complete(let request, let attempt, let succeeded):
      return handleComplete(request: request, attempt: attempt, succeeded: succeeded, state: &state)
    case .recordResolvedFamily(let request):
      state.recordResolvedFamilyKey(NormalizedSystemFontKey(request))
      return .none
    case .recordFailed(let request):
      state.recordFailedKey(NormalizedSystemFontKey(request))
      return .none
    case .clearResolvedFamilies:
      state.resolvedFamilyKeys.removeAll(keepingCapacity: true)
      return .none
    case .resetEpoch:
      state.epochAttempt = sequence.next()
      state.pendingRequests.removeAll(keepingCapacity: true)
      state.entries.removeAll(keepingCapacity: true)
      state.scripts.removeAll(keepingCapacity: true)
      state.automaticRetries.removeAll(keepingCapacity: true)
      state.resolvedFamilyKeys.removeAll(keepingCapacity: true)
      state.failedKeys.removeAll(keepingCapacity: true)
      return .none
    }
  }

  private static func handleEnqueue(
    _ request: SystemFontLoadRequest,
    state: inout State
  ) -> Effects<Effect> {
    let key = NormalizedSystemFontKey(request)
    guard !state.failedKeys.contains(key), state.entries[key] == nil else {
      return .none
    }
    if let scriptKey = scriptKey(for: request) {
      if var existing = state.scripts[scriptKey] {
        existing.suppressed = true
        state.scripts[scriptKey] = existing
        return .none
      }
      state.scripts[scriptKey] = .pending(suppressed: false)
    }
    state.entries[key] = .pending
    state.pendingRequests.append(request)
    return .none
  }

  private static func handleDrainPending(
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    guard !state.pendingRequests.isEmpty else { return .none }
    let drained = state.pendingRequests
    state.pendingRequests.removeAll(keepingCapacity: true)

    let batchAttempt = sequence.next()
    var tickets: [FontLoadTicket] = []
    tickets.reserveCapacity(drained.count)
    for request in drained {
      let key = NormalizedSystemFontKey(request)
      state.entries[key] = .inFlight(batchAttempt)
      if let scriptKey = scriptKey(for: request) {
        let suppressed = state.scripts[scriptKey]?.suppressed ?? false
        state.scripts[scriptKey] = .inFlight(batchAttempt, suppressed: suppressed)
      }
      tickets.append(FontLoadTicket(attempt: batchAttempt, request: request))
    }
    return .one(.dispatch(tickets))
  }

  private static func handleComplete(
    request: SystemFontLoadRequest,
    attempt: Attempt,
    succeeded: Bool,
    state: inout State
  ) -> Effects<Effect> {
    guard attempt >= state.epochAttempt else {
      return .one(.ignoreStaleCompletion(request: request, attempt: attempt))
    }
    let key = NormalizedSystemFontKey(request)
    guard case .inFlight(let activeAttempt) = state.entries[key], activeAttempt == attempt else {
      return .one(.ignoreStaleCompletion(request: request, attempt: attempt))
    }
    state.entries.removeValue(forKey: key)

    var hadSuppressedSibling = false
    if let scriptKey = scriptKey(for: request),
      case .inFlight(let scriptAttempt, let suppressed) = state.scripts[scriptKey],
      scriptAttempt == attempt
    {
      state.scripts.removeValue(forKey: scriptKey)
      hadSuppressedSibling = suppressed
      if succeeded { state.automaticRetries[scriptKey.script] = nil }
    }

    guard succeeded else {
      state.recordFailedKey(key)
      guard hadSuppressedSibling, case .scriptFallback(_, let script, _, _) = request,
        state.automaticRetries[script, default: 0] < maxAutomaticRetriesPerScript
      else { return .none }
      state.automaticRetries[script, default: 0] += 1
      return .one(.invalidateCachesAfterSuppressedMiss)
    }

    if case .family = request {
      state.recordResolvedFamilyKey(key)
    }
    return .one(.install(request: request, attempt: attempt))
  }

  private static func scriptKey(for request: SystemFontLoadRequest) -> InFlightScriptKey? {
    guard case .scriptFallback(_, let script, let locale, let weight) = request else {
      return nil
    }
    return InFlightScriptKey(
      script: script,
      locale: SystemFontCatalog.normalizeLocale(locale),
      weight: weight
    )
  }
}
