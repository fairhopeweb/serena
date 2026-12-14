internal import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaUI
private import Synchronization

extension WindowState {
  internal var isSurfacePaused: Bool { pixelWidth < 1 || pixelHeight < 1 }
}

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
  var textInputActive = false
  var textInputArea: TextInputArea?
  var activeCursorStyle: CursorStyle = .default
  var windowDragRegions: [LayoutRect] = []
  var desiredContentSize: SIMD2<Float>?
  var nativeSurfacePlacements: [NativeSurfacePlacement] = []
  var isCloseRequested: Bool = false
  var surface = SurfaceLifecycleMachine.State.window(paused: false, recovery: .idle)
  var pendingReconfigure: Bool { surface.pendingReconfigure }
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

/// Thread-safe O(1) per-window control store bridging OS Thread 0, `@AppActor`, and `@RenderActor`.
/// All wake signals execute strictly outside the internal mutex so lock inversion is impossible.
internal final class DesktopShellControlStore: Sendable {
  private struct Storage: Sendable {
    var snapshot = DesktopShellControlSnapshot()
    var presentation = StateMachineRunner<ScenePhaseMachine>(initialState: .init())
    var pendingSemanticTree: SemanticTree?
    var textInputAnchor: TextInputAnchor?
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
    initial.snapshot.surface.send(
      .visibility(paused: initialWindowState.isSurfacePaused)
    )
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
        hasSurfacePaused: current.snapshot.surface.isPaused
          || current.presentation.state.currentPhase == .background
      )
    }
  }

  /// Positive pixel dimensions survive minimization and panel hiding. A resize alone cannot
  /// restore visibility: both the scene and its panel must become visible again.
  internal func updateRenderVisibility(_ event: ScenePhaseMachine.Event) -> Bool {
    storage.withLock { current in
      let previous = current.presentation.state.currentPhase
      current.presentation.send(event)
      return current.presentation.state.currentPhase != previous
    }
  }

  /// Updates window geometry and open state from Thread 0; returns `true` if previously paused.
  @discardableResult
  internal func updateWindowGeometry(_ ws: WindowState) -> Bool {
    let paused = ws.isSurfacePaused
    return storage.withLock { current in
      let wasPaused = current.snapshot.surface.isPaused
      current.pixelWidth = ws.pixelWidth
      current.pixelHeight = ws.pixelHeight
      current.scaleFactor = ws.scaleFactor
      current.isWindowOpen = ws.isOpen
      current.snapshot.surface.send(.visibility(paused: paused))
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
      current.snapshot.surface.send(.visibility(paused: pxW < 1 || pxH < 1))
    }
  }

  /// Never publish an unscrolled layout position between an app commit and its presentation.
  /// Sampling hits outside the lock also keeps the shell's critical section constant-time.
  @RenderActor
  internal func publishPresentedTextInput(
    in pipeline: RenderPipeline, status: SurfaceFrameStatus, suppressWake: Bool = false
  ) {
    guard status == .presented || status == .suboptimalPresented,
      let anchor = storage.withLock({ $0.textInputAnchor }),
      anchor.commitID == pipeline.lastCommitID
    else { return }
    let area = anchor.presented(in: pipeline)
    let shouldWake = storage.withLock { current -> Bool in
      guard current.snapshot.textInputActive, current.textInputAnchor == anchor,
        current.snapshot.textInputArea != area
      else { return false }
      current.snapshot.textInputArea = area
      current.snapshot.revision &+= 1
      return !suppressWake
    }
    if shouldWake { wakeHandle.wake() }
  }

  internal func publishAppControls(
    textInput: TextInputSessionState,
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
      func update<T: Equatable>(_ target: inout T, _ value: T) {
        if target != value {
          target = value
          changed = true
        }
      }
      let previousField = current.textInputAnchor?.fieldNodeID
      current.textInputAnchor = textInput.anchor
      let activeChanged = current.snapshot.textInputActive != textInput.isActive
      let staleArea =
        current.snapshot.textInputArea != nil
        && (textInput.anchor == nil
          || (previousField != nil && previousField != textInput.anchor?.fieldNodeID))
      if activeChanged || staleArea {
        current.snapshot.textInputActive = textInput.isActive
        current.snapshot.textInputArea = nil
        changed = true
      }
      update(&current.snapshot.activeCursorStyle, cursorStyle)
      update(&current.snapshot.windowDragRegions, dragRegions)
      update(&current.snapshot.desiredContentSize, desiredContentSize)
      update(&current.snapshot.nativeSurfacePlacements, nativeSurfacePlacements)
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
    if shouldWake { wakeHandle.wake() }
  }

  internal func requestBringToFront(suppressWake: Bool = false) {
    storage.withLock { current in
      current.snapshot.bringToFrontGeneration &+= 1
      current.snapshot.revision &+= 1
    }
    if !suppressWake { wakeHandle.wake() }
  }

  /// Thread 0 installs accessibility before applying any controls that can focus the window.
  internal func takeBootstrapTree() -> SemanticTree? {
    storage.withLock { current in
      defer { current.pendingSemanticTree = nil }
      return current.pendingSemanticTree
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
    storage.withLock { current in
      _ = current.snapshot.surface.send(.reconfigureConsumed)
    }
  }

  internal func resetReconfigureRetries() {
    storage.withLock { current in
      _ = current.snapshot.surface.send(.resetRetries)
    }
  }

  internal func recordPresentStatus(
    _ status: SurfaceFrameStatus,
    usedHardwareSurface: Bool,
    statsStore: DesktopSessionStatsStore,
    maxFrames: Int?,
    suppressWake: Bool = false
  ) -> DesktopPresentRecordOutcome {
    let retry = storage.withLock { current -> Int? in
      let effects = current.snapshot.surface.send(.frame(status, hardware: usedHardwareSurface))
      guard case .one(.retryReconfigure(let count)) = effects else { return nil }
      current.snapshot.revision &+= 1
      return count
    }
    if retry != nil && !suppressWake { wakeHandle.wake() }
    let presented = status == .presented || status == .suboptimalPresented
    return DesktopPresentRecordOutcome(
      hitMaxFrames: presented && statsStore.recordPresentedFrame(maxFrames: maxFrames),
      shouldRetryReconfigure: retry != nil,
      retryCount: retry ?? 0
    )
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
    var a11yUpdatesSubmitted: Int = 0
    var a11yHeadlessDeliveries: Int = 0
    var a11yNativeDeliveries: Int = 0
    var a11yActionsDispatched: Int = 0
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

  internal func incrementA11yUpdatesSubmitted() {
    state.withLock { $0.a11yUpdatesSubmitted += 1 }
  }

  internal func addAccessibilityDeliveries(_ totals: AccessKitDeliveryStats) {
    state.withLock { current in
      current.a11yHeadlessDeliveries += Int(clamping: totals.headlessDeliveries)
      current.a11yNativeDeliveries += Int(clamping: totals.nativeDeliveries)
    }
  }

  internal func addA11yActionsDispatched(_ count: Int) {
    guard count > 0 else { return }
    state.withLock { $0.a11yActionsDispatched += count }
  }

  internal func makeStats() -> DesktopWindowStats {
    state.withLock { current in
      DesktopWindowStats(
        windowsOpened: current.windowsOpened,
        framesPresented: current.framesPresented,
        eventsDispatched: current.eventsDispatched,
        idleWaits: current.idleWaits,
        usedHardwareSurface: current.usedHardwareSurface,
        videoDriver: current.videoDriver,
        a11yUpdatesSubmitted: current.a11yUpdatesSubmitted,
        a11yHeadlessDeliveries: current.a11yHeadlessDeliveries,
        a11yNativeDeliveries: current.a11yNativeDeliveries,
        a11yActionsDispatched: current.a11yActionsDispatched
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
