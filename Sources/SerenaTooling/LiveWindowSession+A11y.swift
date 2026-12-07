internal import SerenaA11y
internal import SerenaHost
private import Synchronization

/// Thread-safe queue buffering incoming OS accessibility actions and waking OS Thread 0
/// immediately outside the mutex on empty-to-non-empty transitions so lock inversion is impossible.
internal final class LiveA11yActionQueue: Sendable {
  private struct State: Sendable {
    var pending: [AccessKitIncomingAction] = []
    var wakeHandle: (any WindowWakeHandle)?
    var isClosed = false
  }

  internal static let maxPendingActions = 4_096
  private let state: Mutex<State>

  internal init(wakeHandle: any WindowWakeHandle) {
    self.state = Mutex(State(wakeHandle: wakeHandle))
  }

  internal var hasPending: Bool {
    state.withLock { !$0.isClosed && !$0.pending.isEmpty }
  }

  internal func enqueue(_ action: AccessKitIncomingAction) {
    let wakeHandle: (any WindowWakeHandle)? = state.withLock { current in
      guard !current.isClosed, current.pending.count < Self.maxPendingActions else {
        return nil
      }
      let wasEmpty = current.pending.isEmpty
      current.pending.append(action)
      return wasEmpty ? current.wakeHandle : nil
    }
    wakeHandle?.wake()
  }

  internal func drain() -> [AccessKitIncomingAction] {
    state.withLock { current in
      guard !current.isClosed, !current.pending.isEmpty else { return [] }
      var drained: [AccessKitIncomingAction] = []
      swap(&drained, &current.pending)
      return drained
    }
  }

  internal func close() {
    state.withLock { current in
      current.isClosed = true
      current.pending.removeAll(keepingCapacity: false)
      current.wakeHandle = nil
    }
  }
}

/// Thread-safe bridge pairing `AccessKitAdapter` incremental tree diffs with a
/// thread-safe `AccessKitLiveDriver` action callback queue and strict ordered teardown.
internal final class LiveAccessibilityBridge: Sendable {
  private struct State: Sendable {
    var adapter: AccessKitAdapter
    var isTornDown: Bool = false
  }

  private let driver: AccessKitLiveDriver
  private let ownsDriver: Bool
  private let actionQueue: LiveA11yActionQueue
  private let state: Mutex<State>

  internal init(
    driver: AccessKitLiveDriver,
    ownsDriver: Bool,
    wakeHandle: any WindowWakeHandle
  ) {
    let queue = LiveA11yActionQueue(wakeHandle: wakeHandle)
    self.driver = driver
    self.ownsDriver = ownsDriver
    self.actionQueue = queue
    let adapter = AccessKitAdapter(
      liveDriver: driver,
      onAction: { incoming in
        queue.enqueue(incoming)
      }
    )
    self.state = Mutex(State(adapter: adapter))
  }

  internal var hasPendingActions: Bool {
    let active = state.withLock { !$0.isTornDown }
    return active && actionQueue.hasPending
  }

  internal func drainPendingActions() -> [AccessKitIncomingAction] {
    let active = state.withLock { !$0.isTornDown }
    guard active else { return [] }
    return actionQueue.drain()
  }

  /// Submits a committed `SemanticTree` through `AccessKitAdapter`, returning `true` only when
  /// a non-nil incremental diff was emitted.
  @discardableResult
  internal func submit(_ tree: SemanticTree) -> Bool {
    state.withLock { current in
      guard !current.isTornDown else { return false }
      return current.adapter.submit(tree) != nil
    }
  }

  /// Clears callbacks, deactivates `AccessKitAdapter`, and closes an owned `AccessKitLiveDriver`
  /// (or detaches any native adapter on an injected driver). Must run strictly before
  /// `detachWindowSurface()` and `window.close()`.
  internal func teardown() {
    let shouldTeardown = state.withLock { current -> Bool in
      guard !current.isTornDown else { return false }
      current.isTornDown = true
      current.adapter.deactivate()
      return true
    }
    guard shouldTeardown else { return }
    actionQueue.close()
    state.withLock { current in
      current.adapter.onAction = nil
    }
    driver.clearActionCallback()
    if ownsDriver {
      driver.close()
    } else {
      driver.detachNativeAdapter()
    }
  }
}

extension LiveWindowSession {
  internal static func drainAccessibilityActions(
    context: LoopContext,
    counters: inout LoopCounters
  ) async {
    guard let bridge = context.a11yBridge else { return }
    let actions = bridge.drainPendingActions()
    guard !actions.isEmpty else { return }
    let dispatched = await context.driver.dispatchAccessibilityActions(actions)
    counters.a11yActionsDispatched += dispatched
  }

  internal static func drainAccessibilityActionsOnMainThread(
    context: LoopContext,
    counters: inout LoopCounters
  ) {
    guard let bridge = context.a11yBridge else { return }
    let actions = bridge.drainPendingActions()
    guard !actions.isEmpty else { return }
    let driver = context.driver
    let dispatched = MainThreadAwaiter.wait {
      await driver.dispatchAccessibilityActions(actions)
    }
    counters.a11yActionsDispatched += dispatched
  }

  internal static func submitAccessibilityTreeIfNeeded(
    _ tree: SemanticTree?,
    context: LoopContext,
    counters: inout LoopCounters
  ) {
    guard let tree, let bridge = context.a11yBridge else { return }
    if bridge.submit(tree) {
      counters.a11yUpdatesSubmitted += 1
    }
  }
}
