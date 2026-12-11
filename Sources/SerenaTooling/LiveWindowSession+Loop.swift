internal import SerenaA11y
internal import SerenaHost
internal import SerenaLayout
internal import SerenaRender
internal import SerenaUI
private import Synchronization

/// Compact shell-control state read in O(1) on OS Thread 0 without actor hops or task spawns.
internal struct ShellControlSnapshot: Sendable, Equatable {
  var revision: UInt64 = 0
  var activeTextInputRect: LayoutRect?
  var activeCursorStyle: CursorStyle = .default
  var nativeSurfacePlacements: [NativeSurfacePlacement] = []
  var isCloseRequested: Bool = false
  var hasSurfacePaused: Bool = false
  var pendingReconfigure: Bool = false
  var reconfigureRetryCount: Int = 0
}

internal struct ShellWindowGeometry: Sendable {
  let pixelWidth: Int
  let pixelHeight: Int
  let scaleFactor: Float
  let isWindowOpen: Bool
  let hasSurfacePaused: Bool
}

internal struct PresentRecordOutcome: Sendable {
  let hitMaxFrames: Bool
  let shouldRetryReconfigure: Bool
  let retryCount: Int
}

/// Thread-safe O(1) snapshot store bridging OS Thread 0 shell controls, `@AppActor` state,
/// `@RenderActor` surface status, and session telemetry. All wake signals run outside the mutex.
internal final class ShellControlStore: Sendable {
  private struct Storage: Sendable {
    var snapshot = ShellControlSnapshot()
    var pendingSemanticTree: SemanticTree?
    var framesPresented: Int = 0
    var idleWaits: Int = 0
    var eventsDispatched: Int = 0
    var a11yUpdatesSubmitted: Int = 0
    var a11yActionsDispatched: Int = 0
    var pixelWidth: Int
    var pixelHeight: Int
    var scaleFactor: Float
    var isWindowOpen: Bool
  }

  private let storage: Mutex<Storage>
  private let wakeHandle: any WindowWakeHandle

  internal init(initialWindowState: WindowState, wakeHandle: any WindowWakeHandle) {
    var initial = Storage(
      pixelWidth: initialWindowState.pixelWidth,
      pixelHeight: initialWindowState.pixelHeight,
      scaleFactor: initialWindowState.scaleFactor,
      isWindowOpen: initialWindowState.isOpen
    )
    initial.snapshot.hasSurfacePaused = LiveWindowSession.isSurfacePaused(initialWindowState)
    self.storage = Mutex(initial)
    self.wakeHandle = wakeHandle
  }

  internal var framesPresented: Int { storage.withLock { $0.framesPresented } }
  internal var isCloseRequested: Bool { storage.withLock { $0.snapshot.isCloseRequested } }

  internal func geometrySnapshot() -> ShellWindowGeometry {
    storage.withLock { current in
      ShellWindowGeometry(
        pixelWidth: current.pixelWidth,
        pixelHeight: current.pixelHeight,
        scaleFactor: current.scaleFactor,
        isWindowOpen: current.isWindowOpen,
        hasSurfacePaused: current.snapshot.hasSurfacePaused
      )
    }
  }

  /// Updates window geometry and open state from Thread 0; returns `true` if previously paused.
  @discardableResult
  internal func updateWindowGeometry(_ ws: WindowState) -> Bool {
    let paused = LiveWindowSession.isSurfacePaused(ws)
    return storage.withLock { current in
      let wasPaused = current.snapshot.hasSurfacePaused
      current.pixelWidth = ws.pixelWidth
      current.pixelHeight = ws.pixelHeight
      current.scaleFactor = ws.scaleFactor
      current.isWindowOpen = ws.isOpen
      current.snapshot.hasSurfacePaused = paused
      return wasPaused
    }
  }

  internal func publishAppControls(
    textInputRect: LayoutRect?,
    cursorStyle: CursorStyle,
    nativeSurfacePlacements: [NativeSurfacePlacement] = [],
    closeRequested: Bool,
    semanticTree: SemanticTree?
  ) {
    let shouldWake = storage.withLock { current -> Bool in
      var changed = false
      if current.snapshot.activeTextInputRect != textInputRect {
        current.snapshot.activeTextInputRect = textInputRect
        changed = true
      }
      if current.snapshot.activeCursorStyle != cursorStyle {
        current.snapshot.activeCursorStyle = cursorStyle
        changed = true
      }
      if current.snapshot.nativeSurfacePlacements != nativeSurfacePlacements {
        current.snapshot.nativeSurfacePlacements = nativeSurfacePlacements
        changed = true
      }
      if closeRequested && !current.snapshot.isCloseRequested {
        current.snapshot.isCloseRequested = true
        changed = true
      }
      if let tree = semanticTree {
        current.pendingSemanticTree = tree
        changed = true
      }
      if changed { current.snapshot.revision &+= 1 }
      return changed
    }
    if shouldWake { wakeHandle.wake() }
  }

  internal func markCloseRequested() {
    let shouldWake = storage.withLock { current -> Bool in
      guard !current.snapshot.isCloseRequested else { return false }
      current.snapshot.isCloseRequested = true
      current.snapshot.revision &+= 1
      return true
    }
    if shouldWake { wakeHandle.wake() }
  }

  internal func takeShellUpdate() -> (snapshot: ShellControlSnapshot, tree: SemanticTree?) {
    storage.withLock { current in
      let tree = current.pendingSemanticTree
      current.pendingSemanticTree = nil
      return (current.snapshot, tree)
    }
  }

  internal func clearPendingReconfigure() {
    storage.withLock { $0.snapshot.pendingReconfigure = false }
  }

  internal func resetReconfigureRetries() {
    storage.withLock { current in
      current.snapshot.reconfigureRetryCount = 0
      current.snapshot.pendingReconfigure = false
    }
  }

  internal func recordPresentStatus(
    _ status: SurfaceFrameStatus,
    usedHardwareSurface: Bool,
    maxFrames: Int?
  ) -> PresentRecordOutcome {
    let result = storage.withLock { current -> (PresentRecordOutcome, Bool) in
      switch status {
      case .presented, .suboptimalPresented:
        current.framesPresented += 1
        current.snapshot.reconfigureRetryCount = 0
        current.snapshot.pendingReconfigure = false
        let hitMax = maxFrames.map { current.framesPresented >= $0 } ?? false
        return (
          PresentRecordOutcome(hitMaxFrames: hitMax, shouldRetryReconfigure: false, retryCount: 0),
          false
        )
      case .skippedOccluded:
        current.snapshot.reconfigureRetryCount = 0
        current.snapshot.pendingReconfigure = false
        return (
          PresentRecordOutcome(hitMaxFrames: false, shouldRetryReconfigure: false, retryCount: 0),
          false
        )
      case .needsReconfigure:
        guard usedHardwareSurface,
          current.snapshot.reconfigureRetryCount
            < LiveWindowSession.maxConsecutiveReconfigureRetries
        else {
          current.snapshot.pendingReconfigure = false
          return (
            PresentRecordOutcome(hitMaxFrames: false, shouldRetryReconfigure: false, retryCount: 0),
            false
          )
        }
        current.snapshot.reconfigureRetryCount += 1
        current.snapshot.pendingReconfigure = true
        current.snapshot.revision &+= 1
        return (
          PresentRecordOutcome(
            hitMaxFrames: false,
            shouldRetryReconfigure: true,
            retryCount: current.snapshot.reconfigureRetryCount
          ),
          true
        )
      }
    }
    if result.1 { wakeHandle.wake() }
    return result.0
  }

  internal func incrementIdleWaits() { storage.withLock { $0.idleWaits += 1 } }
  internal func addEventsDispatched(_ count: Int) {
    storage.withLock { $0.eventsDispatched += count }
  }
  internal func incrementA11yUpdatesSubmitted() {
    storage.withLock { $0.a11yUpdatesSubmitted += 1 }
  }
  internal func addA11yActionsDispatched(_ count: Int) {
    storage.withLock { $0.a11yActionsDispatched += count }
  }

  internal func makeStats(usedHardwareSurface: Bool, videoDriver: String) -> LiveWindowStats {
    storage.withLock { current in
      LiveWindowStats(
        framesPresented: current.framesPresented,
        idleWaits: current.idleWaits,
        eventsDispatched: current.eventsDispatched,
        usedHardwareSurface: usedHardwareSurface,
        videoDriver: videoDriver,
        a11yUpdatesSubmitted: current.a11yUpdatesSubmitted,
        a11yActionsDispatched: current.a11yActionsDispatched
      )
    }
  }
}

internal protocol CoalescingPayload: Sendable {
  init()
  var isEmpty: Bool { get }
}

/// Lock-free-signal coalescing channel backed by a single `bufferingNewest(1)` `AsyncStream<Void>`.
/// Yields strictly outside its internal mutex so lock inversion and lost wakeups are impossible.
internal final class CoalescingSignalChannel<Payload: CoalescingPayload>: Sendable {
  private struct State: Sendable {
    var pending = Payload()
    var hasPendingSignal: Bool = false
    var isFinished: Bool = false
  }

  private let state = Mutex(State())
  internal let signals: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation

  internal init() {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    self.signals = stream
    self.continuation = continuation
  }

  internal var hasPendingWork: Bool {
    state.withLock { !$0.isFinished && !$0.pending.isEmpty }
  }

  internal func update(_ body: (inout Payload) -> Void) {
    let shouldYield = state.withLock { current -> Bool in
      guard !current.isFinished else { return false }
      body(&current.pending)
      if current.hasPendingSignal { return false }
      current.hasPendingSignal = true
      return true
    }
    if shouldYield {
      continuation.yield(())
    }
  }

  internal func drainPending() -> Payload? {
    state.withLock { current in
      current.hasPendingSignal = false
      guard !current.pending.isEmpty else { return nil }
      var drained = Payload()
      swap(&drained, &current.pending)
      return drained
    }
  }

  internal func finish() {
    let shouldFinish = state.withLock { current -> Bool in
      guard !current.isFinished else { return false }
      current.isFinished = true
      return true
    }
    if shouldFinish {
      continuation.finish()
    }
  }
}

/// Coalesced work batch delivered from Thread 0 and background producers to `@AppActor`.
internal struct AppWorkBatch: CoalescingPayload {
  var events: [HostEvent] = []
  var dirtyObserved: Bool = false
  var a11yActionsPending: Bool = false
  var externalMutation: Bool = false
  var virtualScrollSyncNeeded: Bool = false
  var windowUnpaused: Bool = false

  var isEmpty: Bool {
    events.isEmpty && !dirtyObserved && !a11yActionsPending && !externalMutation
      && !virtualScrollSyncNeeded && !windowUnpaused
  }
}

internal typealias AppWorkChannel = CoalescingSignalChannel<AppWorkBatch>

extension AppWorkChannel {
  internal func pushEvents(_ events: [HostEvent]) {
    guard !events.isEmpty else { return }
    update { $0.events.append(contentsOf: events) }
  }
  internal func signalDirty() { update { $0.dirtyObserved = true } }
  internal func signalA11yActions() { update { $0.a11yActionsPending = true } }
  internal func signalExternalMutation() { update { $0.externalMutation = true } }
  internal func signalVirtualScrollSync() { update { $0.virtualScrollSyncNeeded = true } }
  internal func signalWindowUnpaused() { update { $0.windowUnpaused = true } }
}

/// Coalesced presentation and resize triggers delivered to the `@RenderActor` pacing task.
internal struct RenderTrigger: CoalescingPayload {
  var presentRequested: Bool = false
  var liveValueChanged: Bool = false
  var pendingResize: (width: Int, height: Int)?
  var clearReconfigureRetry: Bool = false

  var isEmpty: Bool {
    !presentRequested && !liveValueChanged && pendingResize == nil && !clearReconfigureRetry
  }
}

internal typealias RenderSignalChannel = CoalescingSignalChannel<RenderTrigger>

extension RenderSignalChannel {
  internal func requestPresent() { update { $0.presentRequested = true } }
  internal func signalLiveValueChanged() { update { $0.liveValueChanged = true } }

  internal func requestResizeAndPresent(
    width: Int,
    height: Int,
    clearReconfigureRetry: Bool
  ) {
    update { trigger in
      trigger.pendingResize = (width, height)
      trigger.presentRequested = true
      if clearReconfigureRetry { trigger.clearReconfigureRetry = true }
    }
  }
}

internal struct ChannelWakeHandle: WindowWakeHandle, Sendable {
  let onWake: @Sendable () -> Void
  func wake() { onWake() }
}

extension LiveWindowSession {
  internal static let offscreenAnimationPaceMilliseconds: Int32 = 8
  private static let reconfigureRetryBaseMilliseconds: Int32 = 16
  private static let maxReconfigureRetryMilliseconds: Int32 = 64
  internal static let maxConsecutiveReconfigureRetries = 8

  internal static func reconfigureRetryDelayMilliseconds(retryCount: Int) -> Int32 {
    let step = Int32(max(retryCount, 1))
    return min(Self.reconfigureRetryBaseMilliseconds * step, Self.maxReconfigureRetryMilliseconds)
  }

  internal static func isSurfacePaused(_ ws: WindowState) -> Bool {
    ws.pixelWidth < 1 || ws.pixelHeight < 1
  }

  internal static func shouldStopSession(context: LoopContext) -> Bool {
    if context.controller.isStopRequested || context.shellControls.isCloseRequested {
      return true
    }
    if let maxFrames = context.config.maxFrames,
      context.shellControls.framesPresented >= maxFrames
    {
      return true
    }
    if let maxDuration = context.config.maxDurationSeconds,
      context.elapsedSeconds() >= maxDuration
    {
      return true
    }
    return !context.window.windowState.isOpen
  }

  /// Unified OS Thread 0 / dedicated-pump event loop. Reads shell controls in O(1) from
  /// `ShellControlStore`, streams non-empty `[HostEvent]` batches to `@AppActor` without blocking,
  /// and parks indefinitely in `waitEvents(timeoutMilliseconds: -1)` when idle.
  internal static func runShellPumpLoop(
    context: LoopContext,
    shellSync: inout ShellSyncState
  ) {
    var lastAppliedRevision: UInt64 = 0
    var lastForwardedWindowRedraw = false

    _ = Self.applyPendingShellUpdates(
      context: context, shellSync: &shellSync, lastAppliedRevision: &lastAppliedRevision
    )

    while !Self.shouldStopSession(context: context) {
      let snapshot = Self.applyPendingShellUpdates(
        context: context, shellSync: &shellSync, lastAppliedRevision: &lastAppliedRevision
      )
      if snapshot.isCloseRequested || Self.shouldStopSession(context: context) {
        break
      }
      Self.forwardPendingReconfigureIfNeeded(snapshot: snapshot, context: context)
      guard let timeoutMs = Self.resolveWaitTimeout(context: context) else {
        context.controller.requestStop()
        break
      }
      context.shellControls.incrementIdleWaits()
      let events = context.window.waitEvents(timeoutMilliseconds: timeoutMs)
      Self.forwardPumpedEventsAndState(
        events: events,
        context: context,
        lastForwardedWindowRedraw: &lastForwardedWindowRedraw
      )
    }

    _ = Self.applyPendingShellUpdates(
      context: context, shellSync: &shellSync, lastAppliedRevision: &lastAppliedRevision
    )
  }

  private static func resolveWaitTimeout(context: LoopContext) -> Int32? {
    guard let maxDuration = context.config.maxDurationSeconds else { return -1 }
    let remaining = maxDuration - context.elapsedSeconds()
    guard remaining > 0 else { return nil }
    let millis = min(max(Int64((remaining * 1000.0).rounded(.up)), 1), Int64(Int32.max))
    return Int32(millis)
  }

  internal static func forwardPendingReconfigureIfNeeded(
    snapshot: ShellControlSnapshot,
    context: LoopContext
  ) {
    guard snapshot.pendingReconfigure else { return }
    let ws = context.window.windowState
    _ = context.shellControls.updateWindowGeometry(ws)
    context.shellControls.clearPendingReconfigure()
    if !Self.isSurfacePaused(ws) && context.usedHardwareSurface {
      context.renderChannel.requestResizeAndPresent(
        width: ws.pixelWidth, height: ws.pixelHeight, clearReconfigureRetry: false
      )
    }
  }

  internal static func forwardPumpedEventsAndState(
    events: [HostEvent],
    context: LoopContext,
    lastForwardedWindowRedraw: inout Bool
  ) {
    let ws = context.window.windowState
    let wasPaused = context.shellControls.updateWindowGeometry(ws)
    let isNowPaused = Self.isSurfacePaused(ws)
    if wasPaused && !isNowPaused {
      context.appChannel.signalWindowUnpaused()
      context.renderChannel.requestPresent()
    }
    if !events.isEmpty {
      context.appChannel.pushEvents(events)
    }
    if ws.needsRedraw && !isNowPaused {
      if !lastForwardedWindowRedraw || events.isEmpty {
        lastForwardedWindowRedraw = true
        context.renderChannel.requestPresent()
      }
    } else {
      lastForwardedWindowRedraw = false
    }
  }

  @discardableResult
  internal static func applyPendingShellUpdates(
    context: LoopContext,
    shellSync: inout ShellSyncState,
    lastAppliedRevision: inout UInt64
  ) -> ShellControlSnapshot {
    let (snapshot, pendingTree) = context.shellControls.takeShellUpdate()
    let hasPendingNativeCommands = context.nativeSurfaceReconciler.hasPendingCommands
    if snapshot.revision != lastAppliedRevision || pendingTree != nil || hasPendingNativeCommands {
      lastAppliedRevision = snapshot.revision
      Self.applyShellControls(
        LiveShellControls(
          activeTextInputRect: snapshot.activeTextInputRect,
          activeCursorStyle: snapshot.activeCursorStyle,
          nativeSurfacePlacements: snapshot.nativeSurfacePlacements
        ),
        to: context.window,
        state: &shellSync
      )
      context.nativeSurfaceReconciler.reconcile(snapshot.nativeSurfacePlacements)
      Self.submitAccessibilityTreeIfNeeded(
        pendingTree, bridge: context.a11yBridge, shellControls: context.shellControls
      )
    }
    return snapshot
  }

  internal static func applyShellControls(
    _ controls: LiveShellControls,
    to window: any LiveWindowHost,
    state: inout ShellSyncState
  ) {
    if let rect = controls.activeTextInputRect {
      if state.lastTextInputRect != rect {
        window.setTextInputArea(rect: rect, cursorOffset: 0)
        state.lastTextInputRect = rect
      }
      if !state.isTextInputActive {
        window.startTextInput()
        state.isTextInputActive = true
      }
    } else if state.isTextInputActive {
      window.stopTextInput()
      state.isTextInputActive = false
      state.lastTextInputRect = nil
    }
    if controls.activeCursorStyle != state.lastCursorStyle {
      window.setCursor(controls.activeCursorStyle)
      state.lastCursorStyle = controls.activeCursorStyle
    }
  }
}
