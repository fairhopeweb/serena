private import Logging
internal import SerenaA11y
internal import SerenaHost
internal import SerenaInspector
internal import ServiceLifecycle
private import Synchronization

internal final class LiveRedrawFlag: Sendable {
  private let pending = Mutex(false)

  internal func markNeeded() { pending.withLock { $0 = true } }

  internal func consume() -> Bool {
    pending.withLock { flag in
      let value = flag
      flag = false
      return value
    }
  }
}

internal final class LiveErrorBox: Sendable {
  private struct State: Sendable {
    var error: (any Error)?
    var teardownStarted: Bool = false
  }

  private let storage = Mutex(State())

  internal func markTeardownStarted() { storage.withLock { $0.teardownStarted = true } }

  internal func storeCallbackError(_ error: any Error) {
    if error is CancellationError { return }
    storage.withLock { current in
      guard !current.teardownStarted, current.error == nil else { return }
      current.error = error
    }
  }

  internal func take() -> (any Error)? {
    storage.withLock { current in
      let existing = current.error
      current.error = nil
      return existing
    }
  }
}

/// `ServiceLifecycle.Service` translating `ServiceGroup` graceful shutdown signals (`SIGINT` /
/// `SIGTERM`) into `LiveWindowController.requestStop()` so OS Thread 0 exits cleanly.
internal final class LiveShutdownBridgeService: Service, Sendable {
  private let controller: LiveWindowController

  internal init(controller: LiveWindowController) { self.controller = controller }

  internal func run() async throws {
    try? await gracefulShutdown()
    controller.requestStop()
  }
}

/// Thread-safe queue buffering incoming OS accessibility actions and waking its consumer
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
  internal static func submitAccessibilityTreeIfNeeded(
    _ tree: SemanticTree?,
    bridge: LiveAccessibilityBridge?,
    shellControls: ShellControlStore
  ) {
    guard let tree, let bridge else { return }
    if bridge.submit(tree) {
      shellControls.incrementA11yUpdatesSubmitted()
    }
  }

  internal static func startBackgroundServices(
    context: LoopContext,
    mutationWakeHandle: any WindowWakeHandle,
    hasExternalCallbacks: Bool,
    onServiceGroupReady: (@Sendable (ServiceGroup) -> Void)? = nil
  ) async throws -> BackgroundRuntime {
    var services: [any Service] = []
    var inspectorServers: [InspectorServer] = []

    if context.config.hasInspector,
      let baseTarget = context.driver.inspectorTarget
    {
      let driver = context.driver
      let elapsedSeconds = context.elapsedSeconds
      let wrappedTarget = WakeForwardingInspectorTarget(
        wrapped: baseTarget,
        wakeHandle: mutationWakeHandle,
        redrawFlag: context.redrawFlag,
        prepareCapturePNG: {
          try await driver.renderOffscreenSnapshotIfSurfaceAttached(at: elapsedSeconds())
        },
        hasUnobservedCommit: {
          await driver.hasUnobservedCommit()
        }
      )
      if let socketPath = context.config.inspectorSocketPath {
        let udsServer = InspectorServer(
          transport: .unixDomainSocket(path: socketPath),
          target: wrappedTarget,
          logger: context.logger
        )
        inspectorServers.append(udsServer)
        services.append(udsServer)
      }
      if let tcpPort = context.config.inspectorTCPPort {
        let tcpHost = context.config.inspectorTCPHost ?? "127.0.0.1"
        let tcpServer = InspectorServer(
          transport: .loopbackTCP(host: tcpHost, port: tcpPort),
          target: wrappedTarget,
          logger: context.logger
        )
        inspectorServers.append(tcpServer)
        services.append(tcpServer)
      }
    }
    let inspectorServer = inspectorServers.first

    if let hotTokensPath = context.config.hotTokensPath {
      let loader = TokenPatchLoader(path: hotTokensPath)
      let baseTheme = context.config.baseTheme ?? context.config.theme
      let driver = context.driver
      let redrawFlag = context.redrawFlag
      let watcher = HotTokenWatcherService(tokenPath: hotTokensPath, logger: context.logger) {
        if try await driver.applyHotTokens(loader: loader, baseTheme: baseTheme) {
          redrawFlag.markNeeded()
          mutationWakeHandle.wake()
        }
      }
      services.append(watcher)
    }

    services.append(LiveShutdownBridgeService(controller: context.controller))

    let shutdownSignals = hasExternalCallbacks ? [] : LifecycleSignals.gracefulShutdown
    let serviceGroup = withLogger(context.logger) { _ in
      ServiceGroup(services: services, gracefulShutdownSignals: shutdownSignals)
    }
    let groupTask = spawnServiceGroupTask(serviceGroup, logger: context.logger)
    if !inspectorServers.isEmpty {
      do {
        for server in inspectorServers {
          _ = try await server.waitUntilListening()
        }
      } catch {
        await serviceGroup.triggerGracefulShutdown()
        _ = try? await groupTask.value
        throw error
      }
    }
    onServiceGroupReady?(serviceGroup)
    return BackgroundRuntime(
      serviceGroup: serviceGroup, inspectorServer: inspectorServer, groupTask: groupTask
    )
  }

  private nonisolated static func spawnServiceGroupTask(
    _ serviceGroup: ServiceGroup,
    logger: Logger
  ) -> Task<Void, any Error> {
    Task.detached(priority: .userInitiated) {
      try await withLogger(logger) { _ in
        try await serviceGroup.run()
      }
    }
  }

  internal nonisolated static func launchReadyCallbackIfNeeded(
    controller: LiveWindowController,
    inspectorSocketPath: String?,
    background: BackgroundRuntime?,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?,
    onReady: ReadyCallback?,
    errorBox: LiveErrorBox
  ) -> Task<Void, Never>? {
    if let onInspectorReady, let server = background?.inspectorServer,
      let group = background?.serviceGroup
    {
      return Task.detached(priority: .userInitiated) {
        do {
          try await onInspectorReady(server, group)
        } catch {
          errorBox.storeCallbackError(error)
        }
        controller.requestStop()
      }
    }
    if let onReady {
      return Task.detached(priority: .userInitiated) {
        do {
          try await onReady(controller, inspectorSocketPath)
        } catch {
          errorBox.storeCallbackError(error)
          controller.requestStop()
        }
      }
    }
    return nil
  }

  internal static func stopBackgroundAndTasks(
    background: BackgroundRuntime?,
    callbackTask: Task<Void, Never>?
  ) async -> (any Error)? {
    var teardownError: (any Error)?
    if let background {
      await background.serviceGroup.triggerGracefulShutdown()
      do {
        try await background.groupTask.value
      } catch is CancellationError {
        // Expected on cancellation.
      } catch {
        teardownError = error
      }
    }
    if let callbackTask {
      await callbackTask.value
    }
    return teardownError
  }

  internal static func detachHostBeforeWindowClose(
    driver: any LiveAppHostDriver,
    controller: LiveWindowController
  ) async {
    await driver.clearWake()
    controller.detachWakeHandle()
    await driver.detachWindowSurface()
  }

  internal static func finishWindowClose(
    window: any LiveWindowHost,
    isTextInputActive: Bool
  ) {
    if isTextInputActive {
      window.stopTextInput()
    }
    window.close()
  }

  /// Coalesces consecutive incremental `.scroll` events with matching `position`, `modifiers`,
  /// `phase`, and `isPrecise` when their summed `delta` remains finite, keeping the latest
  /// `timestamp` and preserving exact ordering across panes, phases, and non-scroll events.
  internal static func coalesceScrollEvents(_ events: [HostEvent]) -> [HostEvent] {
    guard events.count > 1 else { return events }
    var coalesced: [HostEvent] = []
    coalesced.reserveCapacity(events.count)
    for event in events {
      if case .scroll(let next) = event,
        case .scroll(let previous)? = coalesced.last,
        Self.canCoalesceScroll(previous, with: next),
        let mergedDelta = Self.finiteScrollDeltaSum(previous.delta, next.delta)
      {
        coalesced[coalesced.count - 1] = .scroll(
          ScrollEvent(
            position: next.position, delta: mergedDelta, phase: next.phase,
            momentumPhase: next.momentumPhase, isPrecise: next.isPrecise,
            hasNativePhases: next.hasNativePhases, modifiers: next.modifiers,
            timestamp: next.timestamp
          )
        )
      } else {
        coalesced.append(event)
      }
    }
    return coalesced
  }

  private static func canCoalesceScroll(_ previous: ScrollEvent, with next: ScrollEvent) -> Bool {
    let isIncremental: Bool
    switch previous.phase {
    case .changed, .discrete: isIncremental = true
    case .momentum: isIncremental = previous.momentumPhase == .changed
    case .mayBegin, .began, .ended, .cancelled: isIncremental = false
    }
    return isIncremental && previous.position == next.position
      && previous.modifiers == next.modifiers && previous.phase == next.phase
      && previous.momentumPhase == next.momentumPhase
      && previous.isPrecise == next.isPrecise
      && previous.hasNativePhases == next.hasNativePhases
  }

  internal static func sanitizeDimension(_ value: Float, fallback: Int) -> Int {
    guard value.isFinite else { return min(max(fallback, 1), 16_384) }
    let rounded = value.rounded()
    if rounded <= 1.0 { return 1 }
    if rounded >= 16_384.0 { return 16_384 }
    return Int(rounded)
  }

  internal static func elapsedSeconds(
    since start: ContinuousClock.Instant,
    clock: ContinuousClock
  ) -> Double {
    let components = start.duration(to: clock.now).components
    let seconds = Double(components.seconds) + Double(components.attoseconds) * 1e-18
    return seconds.isFinite ? max(seconds, 0.0) : 0.0
  }

  private static func finiteScrollDeltaSum(
    _ lhs: SIMD2<Float>,
    _ rhs: SIMD2<Float>
  ) -> SIMD2<Float>? {
    guard lhs.x.isFinite, lhs.y.isFinite, rhs.x.isFinite, rhs.y.isFinite else { return nil }
    let sumX = lhs.x + rhs.x
    let sumY = lhs.y + rhs.y
    guard sumX.isFinite, sumY.isFinite else { return nil }
    return SIMD2(sumX, sumY)
  }
}
