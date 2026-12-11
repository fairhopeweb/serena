internal import SerenaA11y
internal import SerenaCore
internal import SerenaHost
internal import SerenaLayout
internal import SerenaUI
private import Synchronization

// MARK: - Per-Window Accessibility Bridge

internal struct DesktopChannelWakeHandle: WindowWakeHandle, Sendable {
  let onWake: @Sendable () -> Void
  func wake() { onWake() }
}

internal final class DesktopA11yActionQueue: Sendable {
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
      guard !current.isClosed, current.pending.count < Self.maxPendingActions else { return nil }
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

/// Thread-safe per-window bridge pairing `AccessKitAdapter` incremental diffs with
/// `AccessKitLiveDriver` action delivery and ordered teardown before `window.close()`.
internal final class DesktopAccessibilityBridge: Sendable {
  private struct State: Sendable {
    var adapter: AccessKitAdapter
    var isTornDown: Bool = false
  }

  private let driver: AccessKitLiveDriver
  private let ownsDriver: Bool
  private let actionQueue: DesktopA11yActionQueue
  private let state: Mutex<State>

  internal init(
    driver: AccessKitLiveDriver,
    ownsDriver: Bool,
    wakeHandle: any WindowWakeHandle
  ) {
    let queue = DesktopA11yActionQueue(wakeHandle: wakeHandle)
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

  @discardableResult
  internal func submit(_ tree: SemanticTree) -> Bool {
    state.withLock { current in
      guard !current.isTornDown else { return false }
      return current.adapter.submit(tree) != nil
    }
  }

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

// MARK: - Shell Control Sync, Event Coalescing, Geometry, & Timing Utilities

extension DesktopWindowLoop {
  internal static func validateOptions(_ options: DesktopLaunchOptions) throws {
    if let maxFrames = options.maxFrames, maxFrames < 0 {
      throw DesktopAppError.invalidConfiguration("maxFrames must be non-negative")
    }
    if let maxDuration = options.maxDurationSeconds, !maxDuration.isFinite || maxDuration <= 0.0 {
      throw DesktopAppError.invalidConfiguration("maxDurationSeconds must be positive and finite")
    }
  }

  internal static func selectWindowDescriptors(
    from catalog: SceneCatalog
  ) throws -> [WindowSceneDescriptor] {
    if !catalog.windows.isEmpty {
      let autoOpen = catalog.windows.filter { $0.autoOpenOnLaunch && $0.makeRootForValue == nil }
      if !autoOpen.isEmpty {
        return autoOpen
      }
      if catalog.runsAsDaemon {
        return []
      }
      throw DesktopAppError.noScenesDeclared
    }
    if catalog.runsAsDaemon {
      return []
    }
    if let first = catalog.namedScenes.first {
      let resolvedName = first.name.isEmpty ? "Serena" : first.name
      let resolvedID = first.name.isEmpty ? "main" : first.name
      let synthesized = WindowSceneDescriptor(
        id: resolvedID,
        title: resolvedName,
        width: first.width ?? 1280,
        height: first.height ?? 800,
        isGroup: false,
        presentMode: first.presentMode,
        explicitTheme: first.explicitTheme,
        colorScheme: first.colorScheme,
        themePreference: first.themePreference,
        provenance: first.provenance,
        makeRoot: first.makeRoot,
        applyEnvironment: first.applyEnvironment
      )
      return [synthesized]
    }
    throw DesktopAppError.noScenesDeclared
  }

  internal static func allocateUniqueWindowID(
    _ declared: String,
    used: inout Set<String>
  ) -> String {
    let base = declared.isEmpty ? "main" : declared
    if used.insert(base).inserted {
      return base
    }
    var suffix = 2
    while true {
      let candidate = "\(base)#\(suffix)"
      if used.insert(candidate).inserted {
        return candidate
      }
      suffix += 1
    }
  }

  internal static func drainPeerEvents(_ host: any LiveWindowHost) -> [HostEvent] {
    if let buffered = host as? any BufferedMultiWindowHost {
      return buffered.drainBufferedEvents()
    }
    return host.pollEvents()
  }

  internal static func hasBufferedEvents(in slots: [DesktopWindowSlot]) -> Bool {
    for slot in slots {
      if let buffered = slot.context.host as? any BufferedMultiWindowHost,
        buffered.hasBufferedEvents
      {
        return true
      }
    }
    return false
  }

  internal static func flushAllShellUpdates(slots: inout [DesktopWindowSlot]) {
    for index in slots.indices {
      _ = Self.applyPendingShellUpdates(slot: &slots[index])
    }
  }

  @discardableResult
  internal static func applyPendingShellUpdates(
    slot: inout DesktopWindowSlot
  ) -> DesktopShellControlSnapshot {
    let (snapshot, pendingTree) = slot.context.shellControls.takeShellUpdate()
    let hasPendingNativeCommands = slot.context.nativeSurfaceReconciler.hasPendingCommands
    if snapshot.revision != slot.lastAppliedRevision || pendingTree != nil
      || hasPendingNativeCommands
    {
      slot.lastAppliedRevision = snapshot.revision
      Self.applyShellControls(
        textInputRect: snapshot.activeTextInputRect,
        cursorStyle: snapshot.activeCursorStyle,
        dragRegions: snapshot.windowDragRegions,
        to: slot.context.host,
        state: &slot.shellSync
      )
      slot.context.nativeSurfaceReconciler.reconcile(snapshot.nativeSurfacePlacements)
      if let desiredSize = snapshot.desiredContentSize,
        slot.context.descriptor.contentSizing != .none
      {
        Self.applyContentSizingIfNeeded(desiredSize, slot: &slot)
      }
      if snapshot.bringToFrontGeneration != slot.shellSync.lastBringToFrontGeneration {
        slot.shellSync.lastBringToFrontGeneration = snapshot.bringToFrontGeneration
        slot.context.host.raise()
        if slot.context.host.videoDriverName == "cocoa" {
          MacOpenURLBridge.bringAppToFront()
        }
      }
      if let tree = pendingTree, slot.context.a11yBridge?.submit(tree) == true {
        slot.context.statsStore.incrementA11yUpdatesSubmitted()
      }
    }
    return snapshot
  }

  private static func applyContentSizingIfNeeded(
    _ desiredSize: SIMD2<Float>,
    slot: inout DesktopWindowSlot
  ) {
    if let lastRequested = slot.shellSync.lastRequestedContentSize,
      abs(desiredSize.x - lastRequested.x) <= 0.5 && abs(desiredSize.y - lastRequested.y) <= 0.5
    {
      return
    }
    let ctx = slot.context
    let ws = ctx.host.windowState
    slot.shellSync.lastRequestedContentSize = desiredSize
    guard abs(desiredSize.x - ws.width) > 0.5 || abs(desiredSize.y - ws.height) > 0.5 else {
      return
    }
    let currentFrame = ctx.host.windowFrame()
    let nextFrame = LayoutRect(
      x: currentFrame.x,
      y: currentFrame.y,
      width: desiredSize.x,
      height: desiredSize.y
    )
    ctx.host.setFrame(nextFrame)
    let updatedWS = ctx.host.windowState
    _ = ctx.shellControls.updateWindowGeometry(updatedWS)
    if !Self.isSurfacePaused(updatedWS) {
      ctx.renderChannel.requestResizeAndPresent(
        width: updatedWS.pixelWidth,
        height: updatedWS.pixelHeight,
        clearReconfigureRetry: true
      )
    }
  }

  private static func applyShellControls(
    textInputRect: LayoutRect?,
    cursorStyle: CursorStyle,
    dragRegions: [LayoutRect],
    to window: any LiveWindowHost,
    state: inout DesktopShellSyncState
  ) {
    if let rect = textInputRect {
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
    if cursorStyle != state.lastCursorStyle {
      window.setCursor(cursorStyle)
      state.lastCursorStyle = cursorStyle
    }
    if dragRegions != state.lastDragRegions {
      window.setDragRegions(dragRegions)
      state.lastDragRegions = dragRegions
    }
  }

  internal static func forwardPendingReconfigureIfNeeded(
    snapshot: DesktopShellControlSnapshot,
    context: DesktopWindowContext
  ) {
    guard snapshot.pendingReconfigure else { return }
    let ws = context.host.windowState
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
    slot: inout DesktopWindowSlot
  ) {
    let ctx = slot.context
    let ws = ctx.host.windowState
    let wasPaused = ctx.shellControls.updateWindowGeometry(ws)
    let isNowPaused = Self.isSurfacePaused(ws)
    if wasPaused && !isNowPaused {
      ctx.appChannel.signalWindowUnpaused()
      ctx.renderChannel.requestPresent()
    }
    if !events.isEmpty {
      var latestLiveResize: Bool?
      for event in events {
        if case .liveResizeChange(let active) = event {
          latestLiveResize = active
        }
      }
      if let latestLiveResize {
        ctx.renderChannel.setPresentsWithTransaction(latestLiveResize)
      }
      ctx.appChannel.pushEvents(events)
    }
    if ws.needsRedraw && !isNowPaused {
      if !slot.lastForwardedWindowRedraw || events.isEmpty {
        slot.lastForwardedWindowRedraw = true
        ctx.renderChannel.requestPresent()
      }
    } else {
      slot.lastForwardedWindowRedraw = false
    }
  }

  internal static func extractNativeSurfaceOrNil(
    window: any LiveWindowHost
  ) -> NativeSurfaceDescriptor? {
    try? window.extractNativeSurface()
  }

  internal static func isSurfacePaused(_ ws: WindowState) -> Bool {
    ws.pixelWidth < 1 || ws.pixelHeight < 1
  }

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
            position: next.position,
            delta: mergedDelta,
            phase: next.phase,
            momentumPhase: next.momentumPhase,
            isPrecise: next.isPrecise,
            hasNativePhases: next.hasNativePhases,
            modifiers: next.modifiers,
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
    case .changed, .discrete:
      isIncremental = true
    case .momentum:
      isIncremental = previous.momentumPhase == .changed
    case .mayBegin, .began, .ended, .cancelled:
      isIncremental = false
    }
    return isIncremental && previous.position == next.position
      && previous.modifiers == next.modifiers && previous.phase == next.phase
      && previous.momentumPhase == next.momentumPhase
      && previous.isPrecise == next.isPrecise
      && previous.hasNativePhases == next.hasNativePhases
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
}
