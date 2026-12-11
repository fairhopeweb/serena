internal import SerenaA11y
internal import SerenaHost
internal import SerenaLayout
internal import SerenaRender
private import Synchronization

/// Thread-safe wake proxy delegating wakes to whichever open window OS Thread 0 currently blocks
/// on, preserving any wake emitted before attachment or during primary-window failover.
internal final class ActiveWakeProxy: WindowWakeHandle, Sendable {
  private struct State: Sendable {
    var primary: (any WindowWakeHandle)?
    var pendingWakeBeforeAttach: Bool = false
  }

  private let state = Mutex(State())

  internal func setPrimary(_ handle: (any WindowWakeHandle)?) {
    let shouldWake = state.withLock { current -> Bool in
      current.primary = handle
      if handle != nil && current.pendingWakeBeforeAttach {
        current.pendingWakeBeforeAttach = false
        return true
      }
      return false
    }
    if shouldWake {
      handle?.wake()
    }
  }

  internal func wake() {
    let target = state.withLock { current -> (any WindowWakeHandle)? in
      if let primary = current.primary {
        return primary
      }
      current.pendingWakeBeforeAttach = true
      return nil
    }
    target?.wake()
  }
}

/// Compact per-window shell-control snapshot read in O(1) on OS Thread 0 without actor hops.
internal struct DesktopShellControlSnapshot: Sendable, Equatable {
  var revision: UInt64 = 0
  var activeTextInputRect: LayoutRect?
  var activeCursorStyle: CursorStyle = .default
  var windowDragRegions: [LayoutRect] = []
  var desiredContentSize: SIMD2<Float>?
  var nativeSurfacePlacements: [NativeSurfacePlacement] = []
  var isCloseRequested: Bool = false
  var hasSurfacePaused: Bool = false
  var pendingReconfigure: Bool = false
  var reconfigureRetryCount: Int = 0
  var bringToFrontGeneration: UInt64 = 0
}

internal struct DesktopShellWindowGeometry: Sendable {
  let pixelWidth: Int
  let pixelHeight: Int
  let scaleFactor: Float
  let isWindowOpen: Bool
  let hasSurfacePaused: Bool
}

internal struct DesktopPresentRecordOutcome: Sendable {
  let hitMaxFrames: Bool
  let shouldRetryReconfigure: Bool
  let retryCount: Int
}

internal struct DesktopShellSyncState: Sendable {
  var isTextInputActive: Bool = false
  var lastTextInputRect: LayoutRect?
  var lastCursorStyle: CursorStyle = .default
  var lastDragRegions: [LayoutRect] = []
  var lastRequestedContentSize: SIMD2<Float>?
  var lastBringToFrontGeneration: UInt64 = 0
}

/// Thread-safe O(1) per-window control store bridging OS Thread 0, `@AppActor`, and `@RenderActor`.
/// All wake signals execute strictly outside the internal mutex so lock inversion is impossible.
internal final class DesktopShellControlStore: Sendable {
  internal static let maxConsecutiveReconfigureRetries = 8

  private struct Storage: Sendable {
    var snapshot = DesktopShellControlSnapshot()
    var pendingSemanticTree: SemanticTree?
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
    initial.snapshot.hasSurfacePaused = DesktopWindowLoop.isSurfacePaused(initialWindowState)
    self.storage = Mutex(initial)
    self.wakeHandle = wakeHandle
  }

  internal var isCloseRequested: Bool {
    storage.withLock { $0.snapshot.isCloseRequested }
  }

  internal func geometrySnapshot() -> DesktopShellWindowGeometry {
    storage.withLock { current in
      DesktopShellWindowGeometry(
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
    let paused = DesktopWindowLoop.isSurfacePaused(ws)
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

  /// Updates cached pixel geometry immediately from a modal live-resize watch callback.
  internal func updateLiveResizeSize(logicalWidth: Float, logicalHeight: Float) {
    storage.withLock { current in
      let scale = current.scaleFactor
      let pxW = WindowConfig.pixelDimension(logicalWidth, scale: scale)
      let pxH = WindowConfig.pixelDimension(logicalHeight, scale: scale)
      current.pixelWidth = pxW
      current.pixelHeight = pxH
      current.snapshot.hasSurfacePaused = pxW < 1 || pxH < 1
    }
  }

  internal func publishAppControls(
    textInputRect: LayoutRect?,
    cursorStyle: CursorStyle,
    dragRegions: [LayoutRect] = [],
    desiredContentSize: SIMD2<Float>? = nil,
    nativeSurfacePlacements: [NativeSurfacePlacement] = [],
    closeRequested: Bool,
    semanticTree: SemanticTree?,
    suppressWake: Bool = false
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
      if current.snapshot.windowDragRegions != dragRegions {
        current.snapshot.windowDragRegions = dragRegions
        changed = true
      }
      if current.snapshot.desiredContentSize != desiredContentSize {
        current.snapshot.desiredContentSize = desiredContentSize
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
      return changed && !suppressWake
    }
    if shouldWake { wakeHandle.wake() }
  }

  internal func markCloseRequested(suppressWake: Bool = false) {
    let shouldWake = storage.withLock { current -> Bool in
      guard !current.snapshot.isCloseRequested else { return false }
      current.snapshot.isCloseRequested = true
      current.snapshot.revision &+= 1
      return !suppressWake
    }
    if shouldWake {
      wakeHandle.wake()
    }
  }

  internal func requestBringToFront(suppressWake: Bool = false) {
    storage.withLock { current in
      current.snapshot.bringToFrontGeneration &+= 1
      current.snapshot.revision &+= 1
    }
    if !suppressWake {
      wakeHandle.wake()
    }
  }

  internal func takeShellUpdate() -> (snapshot: DesktopShellControlSnapshot, tree: SemanticTree?) {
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
    statsStore: DesktopSessionStatsStore,
    maxFrames: Int?,
    suppressWake: Bool = false
  ) -> DesktopPresentRecordOutcome {
    switch status {
    case .presented, .suboptimalPresented:
      let hitMax = statsStore.recordPresentedFrame(maxFrames: maxFrames)
      storage.withLock { current in
        current.snapshot.reconfigureRetryCount = 0
        current.snapshot.pendingReconfigure = false
      }
      return DesktopPresentRecordOutcome(
        hitMaxFrames: hitMax, shouldRetryReconfigure: false, retryCount: 0
      )
    case .skippedOccluded:
      storage.withLock { current in
        current.snapshot.reconfigureRetryCount = 0
        current.snapshot.pendingReconfigure = false
      }
      return DesktopPresentRecordOutcome(
        hitMaxFrames: false, shouldRetryReconfigure: false, retryCount: 0
      )
    case .needsReconfigure:
      let (outcome, shouldWake) = storage.withLock {
        current -> (DesktopPresentRecordOutcome, Bool) in
        guard usedHardwareSurface,
          current.snapshot.reconfigureRetryCount < Self.maxConsecutiveReconfigureRetries
        else {
          current.snapshot.pendingReconfigure = false
          return (
            DesktopPresentRecordOutcome(
              hitMaxFrames: false, shouldRetryReconfigure: false, retryCount: 0
            ),
            false
          )
        }
        current.snapshot.reconfigureRetryCount += 1
        current.snapshot.pendingReconfigure = true
        current.snapshot.revision &+= 1
        return (
          DesktopPresentRecordOutcome(
            hitMaxFrames: false,
            shouldRetryReconfigure: true,
            retryCount: current.snapshot.reconfigureRetryCount
          ),
          !suppressWake
        )
      }
      if shouldWake {
        wakeHandle.wake()
      }
      return outcome
    }
  }
}

/// Shared multi-window telemetry counter store aggregated into `DesktopWindowStats`.
internal final class DesktopSessionStatsStore: Sendable {
  private struct State: Sendable {
    var windowsOpened: Int
    var framesPresented: Int = 0
    var eventsDispatched: Int = 0
    var idleWaits: Int = 0
    var usedHardwareSurface: Bool = false
    var videoDriver: String
  }

  private let state: Mutex<State>

  internal init(windowsOpened: Int, videoDriver: String) {
    self.state = Mutex(State(windowsOpened: windowsOpened, videoDriver: videoDriver))
  }

  internal var framesPresented: Int {
    state.withLock { $0.framesPresented }
  }

  internal func markUsedHardwareSurface() {
    state.withLock { $0.usedHardwareSurface = true }
  }

  internal func incrementWindowsOpened() {
    state.withLock { $0.windowsOpened += 1 }
  }

  internal func recordPresentedFrame(maxFrames: Int?) -> Bool {
    state.withLock { current in
      current.framesPresented += 1
      return maxFrames.map { current.framesPresented >= $0 } ?? false
    }
  }

  internal func addEventsDispatched(_ count: Int) {
    guard count > 0 else { return }
    state.withLock { $0.eventsDispatched += count }
  }

  internal func incrementIdleWaits() {
    state.withLock { $0.idleWaits += 1 }
  }

  internal func makeStats() -> DesktopWindowStats {
    state.withLock { current in
      DesktopWindowStats(
        windowsOpened: current.windowsOpened,
        framesPresented: current.framesPresented,
        eventsDispatched: current.eventsDispatched,
        idleWaits: current.idleWaits,
        usedHardwareSurface: current.usedHardwareSurface,
        videoDriver: current.videoDriver
      )
    }
  }
}

// MARK: - Coalescing Channels & Error Capture

internal protocol DesktopCoalescingPayload: Sendable {
  init()
  var isEmpty: Bool { get }
}

/// Coalescing signal channel backed by `AsyncStream<Void>` (`bufferingNewest(1)`).
/// Yields strictly outside its internal mutex so lock inversion and lost wakeups are impossible.
internal final class DesktopCoalescingChannel<Payload: DesktopCoalescingPayload>: Sendable {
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

internal struct DesktopAppWorkBatch: DesktopCoalescingPayload {
  var events: [HostEvent] = []
  var dirtyObserved: Bool = false
  var a11yActionsPending: Bool = false
  var virtualScrollSyncNeeded: Bool = false
  var motionCompletionsPending: Bool = false
  var keyframeStepNeeded: Bool = false
  var windowUnpaused: Bool = false

  var isEmpty: Bool {
    events.isEmpty && !dirtyObserved && !a11yActionsPending && !virtualScrollSyncNeeded
      && !motionCompletionsPending && !keyframeStepNeeded && !windowUnpaused
  }
}

internal typealias DesktopAppWorkChannel = DesktopCoalescingChannel<DesktopAppWorkBatch>

extension DesktopAppWorkChannel {
  internal func pushEvents(_ events: [HostEvent]) {
    guard !events.isEmpty else { return }
    update { $0.events.append(contentsOf: events) }
  }
  internal func signalDirty() { update { $0.dirtyObserved = true } }
  internal func signalA11yActions() { update { $0.a11yActionsPending = true } }
  internal func signalVirtualScrollSync() { update { $0.virtualScrollSyncNeeded = true } }
  internal func signalMotionCompletions() { update { $0.motionCompletionsPending = true } }
  internal func signalKeyframeStep() { update { $0.keyframeStepNeeded = true } }
  internal func signalWindowUnpaused() { update { $0.windowUnpaused = true } }
}

internal struct DesktopRenderTrigger: DesktopCoalescingPayload {
  var presentRequested: Bool = false
  var liveValueChanged: Bool = false
  var pendingResize: (width: Int, height: Int)?
  var clearReconfigureRetry: Bool = false
  var pendingPresentsWithTransaction: Bool?

  var isEmpty: Bool {
    !presentRequested && !liveValueChanged && pendingResize == nil && !clearReconfigureRetry
      && pendingPresentsWithTransaction == nil
  }
}

internal typealias DesktopRenderSignalChannel = DesktopCoalescingChannel<DesktopRenderTrigger>

extension DesktopRenderSignalChannel {
  internal func requestPresent() { update { $0.presentRequested = true } }
  internal func signalLiveValueChanged() { update { $0.liveValueChanged = true } }
  internal func setPresentsWithTransaction(_ enabled: Bool) {
    update { $0.pendingPresentsWithTransaction = enabled }
  }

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

internal final class DesktopChannelRegistry: Sendable {
  private struct Entry: Sendable {
    let appChannel: DesktopAppWorkChannel
    let renderChannel: DesktopRenderSignalChannel
  }

  private let entries = Mutex<[String: Entry]>([:])

  internal func register(
    windowID: String,
    appChannel: DesktopAppWorkChannel,
    renderChannel: DesktopRenderSignalChannel
  ) {
    entries.withLock {
      $0[windowID] = Entry(appChannel: appChannel, renderChannel: renderChannel)
    }
  }

  internal func unregister(windowID: String) {
    entries.withLock { _ = $0.removeValue(forKey: windowID) }
  }

  internal func finishAll() {
    let snapshot = entries.withLock { Array($0.values) }
    for entry in snapshot {
      entry.appChannel.finish()
      entry.renderChannel.finish()
    }
  }
}

internal final class DesktopErrorBox: Sendable {
  private struct State: Sendable {
    var error: (any Error)?
    var teardownStarted: Bool = false
  }

  private let storage = Mutex(State())

  internal func markTeardownStarted() {
    storage.withLock { $0.teardownStarted = true }
  }

  internal func storeError(_ error: any Error) {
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
