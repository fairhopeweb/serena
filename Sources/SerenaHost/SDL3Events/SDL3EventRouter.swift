import Synchronization

/// Routing classification for a decoded SDL3 event.
internal enum SDL3EventRouteTarget: Sendable, Equatable {
  case window(UInt32)
  case broadcast
  case ignore
}

extension SDL3DecodedEvent {
  internal var routeTarget: SDL3EventRouteTarget {
    switch self {
    case .quit, .appWillEnterBackground, .appDidEnterForeground, .systemThemeChanged,
      .clipboardUpdate:
      return .broadcast
    case .ignored:
      return .ignore
    case .finger(let wid, _, _, _, _):
      return wid != 0 ? .window(wid) : .broadcast
    case .windowCloseRequested(let wid),
      .windowResized(let wid, _, _),
      .windowPixelSizeChanged(let wid, _, _),
      .metalViewResized(let wid),
      .windowDisplayScaleChanged(let wid),
      .windowFocusGained(let wid),
      .windowFocusLost(let wid),
      .windowMinimized(let wid),
      .windowHidden(let wid),
      .windowOccluded(let wid),
      .windowExposed(let wid),
      .windowRestored(let wid),
      .windowShown(let wid),
      .windowMouseEnter(let wid, _),
      .windowMouseLeave(let wid, _),
      .mouseMotion(let wid, _, _, _),
      .mouseButton(let wid, _, _, _, _, _, _),
      .pinch(let wid, _, _, _),
      .mouseWheel(let wid, _, _, _, _, _, _),
      .key(let wid, _, _, _, _, _, _),
      .textInput(let wid, _, _),
      .textEditing(let wid, _, _, _, _),
      .dropBegin(let wid),
      .dropFile(let wid, _, _, _),
      .dropText(let wid, _, _, _),
      .dropPosition(let wid, _, _),
      .dropComplete(let wid),
      .user(_, let wid, _):
      return wid != 0 ? .window(wid) : .ignore
    }
  }
}

/// Process-wide `windowID`-keyed SDL3 event router preventing multi-window event queue starvation.
///
/// Because SDL3 exposes a single OS event queue per process, any `SDL3WindowHost` pumping
/// `SDL_PollEvent` / `SDL_WaitEventTimeout` can dequeue events belonging to peer windows.
/// `SDL3EventRouter` decodes each event once, returns events matching the calling window directly,
/// queues peer-window events into bounded per-window inboxes, and fans global events (`quit`,
/// `systemThemeChanged`) out to every registered window.
@safe
internal final class SDL3EventRouter: Sendable {
  static let shared = SDL3EventRouter()
  static let defaultMaxInboxPerWindow = 4_096
  static let defaultMaxDrainBatch = 4_096

  internal typealias EvictionDispatch = (@Sendable (SDL3DecodedEvent) -> Void, SDL3DecodedEvent)

  private struct WindowEntry: Sendable {
    var inbox: [SDL3DecodedEvent] = []
    var headIndex = 0
    var overflowQuit: SDL3DecodedEvent?
    var overflowCloseRequested: SDL3DecodedEvent?
    var onWake: (@Sendable () -> Void)?
    var onEvict: (@Sendable (SDL3DecodedEvent) -> Void)?

    var stickyCount: Int {
      (overflowQuit != nil ? 1 : 0) + (overflowCloseRequested != nil ? 1 : 0)
    }

    var count: Int {
      stickyCount + (inbox.count - headIndex)
    }

    var isEmpty: Bool {
      overflowQuit == nil && overflowCloseRequested == nil && headIndex >= inbox.count
    }

    mutating func enqueue(
      _ event: SDL3DecodedEvent,
      maxCapacity: Int,
      evictions: inout [EvictionDispatch]
    ) {
      guard maxCapacity > 0 else { return }
      while (inbox.count - headIndex) + stickyCount >= maxCapacity && headIndex < inbox.count {
        let evicted = inbox[headIndex]
        headIndex += 1
        if !preserveIfCritical(evicted), let onEvict {
          evictions.append((onEvict, evicted))
        }
      }
      if (inbox.count - headIndex) + stickyCount >= maxCapacity {
        if !preserveIfCritical(event), let onEvict {
          evictions.append((onEvict, event))
        }
        return
      }
      inbox.append(event)
      if headIndex >= maxCapacity || (headIndex >= 64 && headIndex * 2 >= inbox.count) {
        inbox.removeFirst(headIndex)
        headIndex = 0
      }
    }

    mutating func drain(maxCount: Int) -> [SDL3DecodedEvent] {
      guard maxCount > 0, !isEmpty else { return [] }
      var output: [SDL3DecodedEvent] = []
      output.reserveCapacity(min(maxCount, count))
      if let quit = overflowQuit, output.count < maxCount {
        output.append(quit)
        overflowQuit = nil
      }
      if let closeReq = overflowCloseRequested, output.count < maxCount {
        output.append(closeReq)
        overflowCloseRequested = nil
      }
      let remaining = maxCount - output.count
      if remaining > 0 && headIndex < inbox.count {
        let take = min(remaining, inbox.count - headIndex)
        output.append(contentsOf: inbox[headIndex..<(headIndex + take)])
        headIndex += take
        if headIndex >= inbox.count {
          inbox.removeAll(keepingCapacity: true)
          headIndex = 0
        } else if headIndex >= 64 && headIndex * 2 >= inbox.count {
          inbox.removeFirst(headIndex)
          headIndex = 0
        }
      }
      return output
    }

    @discardableResult
    private mutating func preserveIfCritical(_ event: SDL3DecodedEvent) -> Bool {
      switch event {
      case .quit:
        if overflowQuit == nil {
          overflowQuit = event
          return true
        }
        return false
      case .windowCloseRequested:
        if overflowCloseRequested == nil {
          overflowCloseRequested = event
          return true
        }
        return false
      default:
        return false
      }
    }
  }

  private struct RouterState: Sendable {
    var entries: [UInt32: WindowEntry] = [:]
  }

  let maxInboxPerWindow: Int
  private let state: Mutex<RouterState>

  init(maxInboxPerWindow: Int = defaultMaxInboxPerWindow) {
    self.maxInboxPerWindow = max(maxInboxPerWindow, 1)
    self.state = Mutex(RouterState())
  }

  /// Registers a live SDL3 window ID with a bounded inbox and optional peer-wake / eviction
  /// callbacks invoked strictly outside the router lock.
  func register(
    windowID: UInt32,
    onWake: (@Sendable () -> Void)? = nil,
    onEvict: (@Sendable (SDL3DecodedEvent) -> Void)? = nil
  ) {
    guard windowID != 0 else { return }
    state.withLock { current in
      current.entries[windowID] = WindowEntry(onWake: onWake, onEvict: onEvict)
    }
  }

  /// Removes a closed SDL3 window ID and discards any remaining buffered events for it.
  func unregister(windowID: UInt32) {
    guard windowID != 0 else { return }
    state.withLock { current in
      _ = current.entries.removeValue(forKey: windowID)
    }
  }

  func isRegistered(windowID: UInt32) -> Bool {
    state.withLock { $0.entries[windowID] != nil }
  }

  var registeredWindowCount: Int {
    state.withLock { $0.entries.count }
  }

  func inboxCount(forWindowID windowID: UInt32) -> Int {
    state.withLock { $0.entries[windowID]?.count ?? 0 }
  }

  /// Returns whether any registered window (optionally excluding `excludedWindowID`) currently
  /// has buffered events in its router inbox.
  func hasAnyBufferedEvents(excluding excludedWindowID: UInt32 = 0) -> Bool {
    state.withLock { current in
      current.entries.contains { id, entry in
        id != excludedWindowID && !entry.isEmpty
      }
    }
  }

  /// Drains up to `maxCount` previously routed events from `windowID`'s inbox in FIFO order.
  func drainInbox(
    forWindowID windowID: UInt32,
    maxCount: Int = defaultMaxInboxPerWindow
  ) -> [SDL3DecodedEvent] {
    guard windowID != 0, maxCount > 0 else { return [] }
    return state.withLock { current in
      current.entries[windowID]?.drain(maxCount: maxCount) ?? []
    }
  }

  /// Routes a single decoded event into the matching window inbox (or all live inboxes for global
  /// events) and invokes affected windows' eviction and `onWake` callbacks outside the lock.
  func routeDecoded(_ event: SDL3DecodedEvent) {
    let (wakes, evictions) = state.withLock {
      current -> ([@Sendable () -> Void], [EvictionDispatch]) in
      var wokenIDs: Set<UInt32> = []
      var callbacks: [@Sendable () -> Void] = []
      var dropped: [EvictionDispatch] = []
      switch event.routeTarget {
      case .ignore:
        return ([], [])
      case .broadcast:
        let allIDs = Array(current.entries.keys)
        for targetID in allIDs {
          Self.enqueue(
            event,
            forWindowID: targetID,
            maxInboxPerWindow: maxInboxPerWindow,
            wokenIDs: &wokenIDs,
            wakes: &callbacks,
            evictions: &dropped,
            state: &current
          )
        }
      case .window(let targetID):
        if current.entries[targetID] != nil {
          Self.enqueue(
            event,
            forWindowID: targetID,
            maxInboxPerWindow: maxInboxPerWindow,
            wokenIDs: &wokenIDs,
            wakes: &callbacks,
            evictions: &dropped,
            state: &current
          )
        }
      }
      return (callbacks, dropped)
    }
    for (onEvict, evicted) in evictions {
      onEvict(evicted)
    }
    for wake in wakes {
      wake()
    }
  }
}

extension SDL3EventRouter {
  /// Drains `pollEvent` up to `maxBatch` (optionally preceded by `firstEvent`), routes events
  /// across registered windows, and returns both the events targeting `forWindowID` and the
  /// exact count of raw events drained (including peer-routed, ignored, and sentinel events).
  func drainAndRouteCounted(
    forWindowID windowID: UInt32,
    firstEvent: SDL3DecodedEvent? = nil,
    maxBatch: Int = defaultMaxDrainBatch,
    shouldContinue: () -> Bool = { true },
    pollEvent: () -> SDL3DecodedEvent?
  ) -> (events: [SDL3DecodedEvent], rawDrained: Int) {
    var polled: [SDL3DecodedEvent] = []
    if let firstEvent {
      polled.append(firstEvent)
    }
    let limit = max(maxBatch, 0)
    while polled.count < limit && shouldContinue(), let next = pollEvent() {
      polled.append(next)
    }
    let routed = routePolledBatch(polled, forWindowID: windowID)
    return (events: routed, rawDrained: polled.count)
  }

  /// Drains `SDL_PollEvent` up to `maxBatch` (optionally preceded by `firstEvent`), routes events
  /// across registered windows, and returns both the events targeting `forWindowID` and the exact
  /// raw SDL event count drained.
  func drainAndRouteCounted(
    driver: SDL3Driver,
    forWindowID windowID: UInt32,
    firstEvent: SDL3DecodedEvent? = nil,
    maxBatch: Int = defaultMaxDrainBatch,
    shouldContinue: () -> Bool = { true }
  ) -> (events: [SDL3DecodedEvent], rawDrained: Int) {
    drainAndRouteCounted(
      forWindowID: windowID,
      firstEvent: firstEvent,
      maxBatch: maxBatch,
      shouldContinue: shouldContinue,
      pollEvent: { driver.pollEvent() }
    )
  }

  /// Drains `SDL_PollEvent` once (optionally preceded by `firstEvent` from `SDL_WaitEventTimeout`),
  /// returns events targeting `forWindowID` directly, queues peer-window events into their bounded
  /// inboxes, and fans global events out to all registered windows.
  func drainAndRoute(
    driver: SDL3Driver,
    forWindowID windowID: UInt32,
    firstEvent: SDL3DecodedEvent? = nil,
    maxBatch: Int = defaultMaxDrainBatch,
    shouldContinue: () -> Bool = { true }
  ) -> [SDL3DecodedEvent] {
    drainAndRouteCounted(
      driver: driver,
      forWindowID: windowID,
      firstEvent: firstEvent,
      maxBatch: maxBatch,
      shouldContinue: shouldContinue
    ).events
  }

  /// Routes a pre-decoded batch as if drained on behalf of `windowID`, returning events for
  /// `windowID` directly (after any already-buffered inbox events) and queuing peer events.
  internal func routePolledBatch(
    _ polled: [SDL3DecodedEvent],
    forWindowID windowID: UInt32
  ) -> [SDL3DecodedEvent] {
    let (result, wakes, evictions) = state.withLock {
      current -> ([SDL3DecodedEvent], [@Sendable () -> Void], [EvictionDispatch]) in
      var direct: [SDL3DecodedEvent] = []
      var wokenIDs: Set<UInt32> = []
      var callbacks: [@Sendable () -> Void] = []
      var dropped: [EvictionDispatch] = []
      let callerRegistered = current.entries[windowID] != nil
      if callerRegistered {
        let pendingCount = current.entries[windowID]?.count ?? 0
        direct =
          current.entries[windowID]?.drain(maxCount: max(maxInboxPerWindow, pendingCount)) ?? []
      }
      for event in polled {
        Self.dispatch(
          event,
          forWindowID: windowID,
          callerRegistered: callerRegistered,
          maxInboxPerWindow: maxInboxPerWindow,
          direct: &direct,
          wokenIDs: &wokenIDs,
          wakes: &callbacks,
          evictions: &dropped,
          state: &current
        )
      }
      return (direct, callbacks, dropped)
    }
    for (onEvict, evicted) in evictions {
      onEvict(evicted)
    }
    for wake in wakes {
      wake()
    }
    return result
  }

  private static func dispatch(
    _ event: SDL3DecodedEvent,
    forWindowID callerID: UInt32,
    callerRegistered: Bool,
    maxInboxPerWindow: Int,
    direct: inout [SDL3DecodedEvent],
    wokenIDs: inout Set<UInt32>,
    wakes: inout [@Sendable () -> Void],
    evictions: inout [EvictionDispatch],
    state: inout RouterState
  ) {
    switch event.routeTarget {
    case .ignore:
      return
    case .broadcast:
      if callerRegistered {
        direct.append(event)
      }
      let peerIDs = state.entries.keys.filter { $0 != callerID }
      for peerID in peerIDs {
        enqueue(
          event,
          forWindowID: peerID,
          maxInboxPerWindow: maxInboxPerWindow,
          wokenIDs: &wokenIDs,
          wakes: &wakes,
          evictions: &evictions,
          state: &state
        )
      }
    case .window(let targetID):
      if targetID == callerID {
        if callerRegistered {
          direct.append(event)
        }
      } else if state.entries[targetID] != nil {
        enqueue(
          event,
          forWindowID: targetID,
          maxInboxPerWindow: maxInboxPerWindow,
          wokenIDs: &wokenIDs,
          wakes: &wakes,
          evictions: &evictions,
          state: &state
        )
      }
    }
  }

  private static func enqueue(
    _ event: SDL3DecodedEvent,
    forWindowID targetID: UInt32,
    maxInboxPerWindow: Int,
    wokenIDs: inout Set<UInt32>,
    wakes: inout [@Sendable () -> Void],
    evictions: inout [EvictionDispatch],
    state: inout RouterState
  ) {
    state.entries[targetID]?.enqueue(
      event,
      maxCapacity: maxInboxPerWindow,
      evictions: &evictions
    )
    if wokenIDs.insert(targetID).inserted, let cb = state.entries[targetID]?.onWake {
      wakes.append(cb)
    }
  }
}
