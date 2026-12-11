private import SerenaA11y
public import SerenaCore
public import SerenaHost
public import SerenaLayout
public import SerenaRender
public import SerenaRuntime

extension SerenaAppHost {
  /// Registers a thread-safe wake callback invoked whenever tracked `@Observable` properties
  /// mutate or host state changes (`setTheme`, `invalidateAllSubtrees`, `dispatch`, or
  /// `invokeSemanticAction`) so a parked OS Thread 0 window event loop wakes immediately.
  public func setOnWakeNeeded(_ handler: (@Sendable () -> Void)?) {
    onWakeNeeded = handler
    subtreeCache.tracker.setOnDirty(handler)
  }

  /// Applies scene-level `.environment(...)` overrides to the host's root `EnvironmentValues`
  /// while preserving host-owned viewport dimensions and synchronizing canvas clear color.
  package func applySceneEnvironment(_ mutate: @Sendable (inout EnvironmentValues) -> Void) {
    let savedViewport = environment.viewportSize
    let previous = environment
    var updated = environment
    mutate(&updated)
    updated.viewportSize = savedViewport
    guard updated != previous else { return }
    environment = updated
    session.clearColor = isTransparent ? .clear : updated.theme.palette.canvas
    if updated.fontResolutionPolicy != previous.fontResolutionPolicy {
      session.fontResolutionPolicy =
        updated.fontResolutionPolicy ?? defaultFontResolutionPolicy
    }
    subtreeCache.tracker.markRootDirty()
  }

  /// Attaches a live OS swapchain surface to the underlying `@RenderActor RenderPipeline`.
  public func attachWindowSurface(
    _ descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false
  ) async throws {
    try await session.attachSurface(
      descriptor,
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: transparent
    )
  }

  /// Reconfigures the attached swapchain surface dimensions on `@RenderActor`.
  public func resizeWindowSurface(width: Int, height: Int) async throws {
    try await session.resizeSurface(width: width, height: height)
  }

  /// Detaches and releases the attached swapchain surface synchronously on `@RenderActor`.
  /// Must be called strictly before closing the owning native OS window.
  public func detachWindowSurface() async {
    await session.detachSurface()
  }

  /// Whether a live OS swapchain surface is currently attached to the render pipeline.
  public var hasAttachedWindowSurface: Bool {
    get async {
      await session.hasAttachedSurface
    }
  }

  /// Whether `MotionScene`, `ScrollPhysics`, or `KeyframeAnimator` still require continuous pacing.
  public var hasActiveAnimations: Bool {
    get async {
      if hasActiveKeyframeAnimators { return true }
      return await session.hasActiveAnimations
    }
  }

  /// Whether the underlying `SerenaGPUBackend` is executing on a real `wgpu-native` hardware GPU.
  public var isUsingHardwareGPU: Bool {
    get async {
      await session.isUsingHardwareGPU
    }
  }

  /// Commits dirty `@Observable` view state if `needsCommit`, then advances animations and
  /// presents one frame directly to the attached swapchain surface (or offscreen when detached).
  @discardableResult
  public func presentCurrentFrame(
    at timestamp: Double,
    recordTrace: Bool = false
  ) async throws -> (stats: FrameStats, status: SurfaceFrameStatus) {
    let resolvedTime = resolveTimestamp(timestamp)
    await stepActiveKeyframesIfNeeded(at: resolvedTime)
    if needsCommit {
      _ = await commit(at: resolvedTime)
    }
    needsPresent = false
    let outcome = try await session.renderAndPresentFrame(
      at: resolvedTime,
      recordTrace: recordTrace
    )
    await drainMotionCompletions()
    await syncVirtualScrollOffsetsIfNeeded()
    let hasBoundScrollPositions = subtreeCache.scrollHost.scrollRegistrations.values.contains {
      !$0.isIndexedList && $0.positionBinding != nil
    }
    if hasBoundScrollPositions {
      await syncScrollState()
    }
    await refreshNativeSurfaceScrollPlacementsIfNeeded()
    return outcome
  }

  /// Synchronizes live 120 Hz `ScrollPhysics` offsets back into mounted virtualized `List` models
  /// whenever coasting crosses the row-window threshold or settles at rest.
  package func syncVirtualScrollOffsetsIfNeeded() async {
    var virtualNodeIDs: [NodeID] = []
    for (nodeID, record) in actionsByNodeID where record.onVirtualScroll != nil {
      virtualNodeIDs.append(nodeID)
    }
    guard !virtualNodeIDs.isEmpty else {
      return
    }
    let snapshots = await session.pipeline.virtualScrollSyncSnapshot(for: virtualNodeIDs)
    for entry in snapshots {
      guard let record = actionsByNodeID[entry.nodeID],
        let virtualScroll = record.onVirtualScroll
      else {
        continue
      }
      let clampedMax = entry.maxY.isFinite ? max(entry.maxY, 0.0) : 0.0
      let rawY = entry.offsetY.isFinite ? entry.offsetY : 0.0
      let targetY = min(max(rawY, 0.0), clampedMax)
      let referenceY = lastVirtualSyncTargetByNodeID[entry.nodeID] ?? record.virtualScrollBaseOffset
      let delta = targetY - referenceY
      let threshold = max(record.virtualScrollRowHeight, 16.0)
      let shouldSync = abs(delta) >= threshold || (!entry.isActive && abs(delta) > 0.25)
      guard shouldSync else {
        continue
      }
      lastVirtualSyncTargetByNodeID[entry.nodeID] = targetY
      await session.pipeline.markVirtualScrollSynced(nodeID: entry.nodeID, offset: targetY)
      ScrollDirtyScope.$isActive.withValue(true) {
        virtualScroll(Float(delta))
      }
      if subtreeCache.scrollHost.scrollRegistrations[entry.nodeID]?.positionBinding != nil {
        await syncUserScrollPosition(for: entry.nodeID)
      }
    }
  }

  /// Row-window sync thresholds (`max(rowHeight, 16.0)`) for currently mounted virtualized `List`
  /// containers so `@RenderActor` matches `syncVirtualScrollOffsetsIfNeeded()` exactly.
  package var virtualScrollSyncThresholds: [NodeID: Double] {
    var thresholds: [NodeID: Double] = [:]
    for (nodeID, record) in actionsByNodeID where record.onVirtualScroll != nil {
      thresholds[nodeID] = max(record.virtualScrollRowHeight, 16.0)
    }
    return thresholds
  }

  /// Immediately synchronizes a single virtualized `List` scroll offset for headless runs.
  internal func syncVirtualScrollNodeImmediate(nodeID: NodeID) async {
    let snapshots = await session.pipeline.virtualScrollSyncSnapshot(for: [nodeID])
    guard let entry = snapshots.first,
      let record = actionsByNodeID[nodeID],
      let virtualScroll = record.onVirtualScroll
    else {
      return
    }
    let clampedMax = entry.maxY.isFinite ? max(entry.maxY, 0.0) : 0.0
    let rawY = entry.offsetY.isFinite ? entry.offsetY : 0.0
    let targetY = min(max(rawY, 0.0), clampedMax)
    let referenceY = lastVirtualSyncTargetByNodeID[nodeID] ?? record.virtualScrollBaseOffset
    let delta = targetY - referenceY
    guard abs(delta) > 1e-6 else {
      return
    }
    lastVirtualSyncTargetByNodeID[nodeID] = targetY
    await session.pipeline.markVirtualScrollSynced(nodeID: nodeID, offset: targetY)
    ScrollDirtyScope.$isActive.withValue(true) {
      virtualScroll(Float(delta))
    }
    if subtreeCache.scrollHost.scrollRegistrations[nodeID]?.positionBinding != nil {
      await syncUserScrollPosition(for: nodeID)
    }
  }

  /// Layout rectangle of the currently focused interactive text input in logical points, or `nil`
  /// when no writable text field is focused. Used to anchor OS IME candidate windows.
  public var activeTextInputRect: LayoutRect? {
    guard let focusedSemID = focusState.focusedNodeID,
      isEffectivelyInteractive(focusedSemID),
      let semNode = semanticTree.node(for: focusedSemID),
      !semNode.states.contains(.readOnly)
    else {
      return nil
    }
    let nodeID = NodeID(focusedSemID.rawValue)
    let record = actionsByNodeID[nodeID]
    guard record?.disabled != true else {
      return nil
    }
    guard
      record?.textEditBinding != nil || semNode.role == .textField
        || semNode.role == .multilineTextField
    else {
      return nil
    }
    return session.lastLayoutRect(for: nodeID)
  }

  /// Post-layout absolute rectangles (in logical window coordinates) for all currently mounted,
  /// visible views marked with `.windowDragRegion()`, gated on active modal scope, clamped to
  /// viewport bounds, and subtracting overlapping interactive controls.
  public func windowDragRegions() -> [LayoutRect] {
    guard !orderedWindowDragRegionNodeIDs.isEmpty else {
      return []
    }
    let viewport = environment.viewportSize
    var parentByID: [SemanticNodeID: SemanticNodeID] = [:]
    var cutouts: [(semID: SemanticNodeID, rect: LayoutRect)] = []
    semanticTree.traversePreOrder(skipHiddenSubtrees: true) { semNode, _ in
      for child in semNode.children { parentByID[child] = semNode.id }
      let nodeID = NodeID(semNode.id.rawValue)
      guard Self.isInteractiveDragCutout(semNode: semNode, record: actionsByNodeID[nodeID]),
        let rawRect = session.lastLayoutRect(for: nodeID),
        let rect = WindowDragRegionMath.clampToViewport(rawRect, viewport: viewport)
      else {
        return
      }
      cutouts.append((semID: semNode.id, rect: rect))
    }

    var rects: [LayoutRect] = []
    rects.reserveCapacity(orderedWindowDragRegionNodeIDs.count)
    for nodeID in orderedWindowDragRegionNodeIDs {
      guard cachedLiveNodeIDs.contains(nodeID),
        actionsByNodeID[nodeID]?.isWindowDragRegion == true
      else {
        continue
      }
      let semID = SemanticNodeID(nodeID.rawValue)
      guard semanticTree.isVisible(semID),
        isWithinActiveModalScope(semID),
        let rawRect = session.lastLayoutRect(for: nodeID),
        let baseRect = WindowDragRegionMath.clampToViewport(rawRect, viewport: viewport)
      else {
        continue
      }
      var excluded: Set<SemanticNodeID> = [semID]
      var cursor = parentByID[semID]
      while let anc = cursor, excluded.insert(anc).inserted { cursor = parentByID[anc] }
      let applicable = cutouts.compactMap { excluded.contains($0.semID) ? nil : $0.rect }
      rects.append(contentsOf: WindowDragRegionMath.subtract(applicable, from: baseRect))
    }
    return rects
  }

  private static func isInteractiveDragCutout(
    semNode: SemanticNode,
    record: ActionRecord?
  ) -> Bool {
    if record?.isWindowDragRegion == true {
      let hasControl =
        record?.onPress != nil || record?.onPointer != nil || record?.multiTap != nil
        || record?.textEditBinding != nil || record?.onIncrement != nil
        || record?.onDecrement != nil || !(record?.gestures.isEmpty ?? true)
      if !hasControl { return false }
    }
    switch semNode.role {
    case .button, .switchControl, .checkbox, .radio, .slider, .textField,
      .multilineTextField, .link, .tab, .menuItem:
      return true
    default:
      break
    }
    guard let record else { return false }
    return record.onPress != nil || record.onPointer != nil || record.multiTap != nil
      || record.textEditBinding != nil || record.onIncrement != nil
      || record.onDecrement != nil || record.scrollEnabled
      || !record.gestures.isEmpty || record.draggable != nil
      || record.isTextSelectable || !record.textLinkRanges.isEmpty
  }

  /// Semantic OS cursor style for the topmost hovered interactive node under the pointer.
  public var activeCursorStyle: CursorStyle {
    for nodeID in lastHoverHitNodeIDs {
      let semID = SemanticNodeID(nodeID.rawValue)
      guard let semNode = semanticTree.node(for: semID) else {
        continue
      }
      guard isEffectivelyInteractive(semID) else {
        break
      }
      let record = actionsByNodeID[nodeID]
      if record?.disabled == true {
        break
      }
      if let explicitCursor = record?.cursorStyle {
        return explicitCursor
      }
      if record?.textEditBinding != nil || semNode.role == .textField
        || semNode.role == .multilineTextField
      {
        return .text
      }
      if semNode.role == .button || semNode.role == .switchControl
        || (semNode.role == .link && (record?.textLinkRanges.isEmpty ?? true))
        || (record?.onPress != nil && semNode.isFocusable)
      {
        return .pointer
      }
      if let record, !record.textLinkRanges.isEmpty {
        if let pointerPos = lastPointerPosition,
          inlineLink(at: pointerPos, in: nodeID, hits: lastHoverHits) != nil
        {
          return .pointer
        }
        if record.isTextSelectable {
          return .text
        }
      } else if record?.isTextSelectable == true {
        return .text
      }
      if record?.onPress != nil {
        return .pointer
      }
      if semNode.isModalScope {
        break
      }
    }
    return .default
  }

  internal func notifyWakeNeeded() {
    onWakeNeeded?()
  }
}

// MARK: - Scroll Gesture & Native Momentum Routing

extension SerenaAppHost {
  internal func handleScroll(_ scroll: ScrollEvent, at timestamp: Double) async throws {
    let isZeroDeltaIgnorable =
      (scroll.phase == .changed || scroll.phase == .discrete
        || (scroll.phase == .momentum
          && (scroll.momentumPhase == .changed || scroll.momentumPhase == .none)))
      && scroll.delta.x == 0 && scroll.delta.y == 0
    if isZeroDeltaIgnorable {
      return
    }
    if await handleSwipeScrollIfNeeded(scroll) {
      needsPresent = true
      return
    }
    guard let targetNodeID = await resolveScrollTarget(for: scroll, at: timestamp),
      let record = actionsByNodeID[targetNodeID],
      record.scrollEnabled
    else {
      return
    }

    let changed = await session.pipeline.handleScrollGesture(
      nodeID: targetNodeID,
      delta: SIMD2(Double(scroll.delta.x), Double(scroll.delta.y)),
      phase: Self.mapScrollPhase(scroll.phase),
      momentumPhase: Self.mapMomentumPhase(scroll.momentumPhase),
      isPrecise: scroll.isPrecise,
      hasNativePhases: scroll.hasNativePhases,
      timestamp: timestamp
    )
    if changed {
      needsPresent = true
    }

    await applyScrollSnapIfNeeded(
      for: targetNodeID,
      phase: scroll.phase,
      momentumPhase: scroll.momentumPhase,
      hasNativePhases: scroll.hasNativePhases
    )

    if !(await hasAttachedWindowSurface) {
      if record.onVirtualScroll != nil {
        await syncVirtualScrollNodeImmediate(nodeID: targetNodeID)
      }
      if changed {
        _ = try await session.pipeline.renderFrame(at: timestamp, recordTrace: false)
      }
    }

    if changed && subtreeCache.scrollHost.scrollRegistrations[targetNodeID]?.positionBinding != nil
    {
      await syncUserScrollPosition(for: targetNodeID)
    }
    if changed {
      await refreshNativeSurfaceScrollPlacementsIfNeeded()
    }
  }

  internal func cancelCapturedScrollGesture(nodeID: NodeID, at timestamp: Double) async {
    let changed = await session.pipeline.handleScrollGesture(
      nodeID: nodeID, delta: .zero, phase: .cancelled, isPrecise: true, timestamp: timestamp
    )
    if changed { needsPresent = true }
  }

  internal func cancelActiveMomentumScroll(nodeID: NodeID, at timestamp: Double) async {
    let changed = await session.pipeline.handleScrollGesture(
      nodeID: nodeID, delta: .zero, phase: .momentum, momentumPhase: .cancelled,
      isPrecise: true, hasNativePhases: true, timestamp: timestamp
    )
    if changed { needsPresent = true }
  }

  private func resolveScrollTarget(
    for scroll: ScrollEvent,
    at timestamp: Double
  ) async -> NodeID? {
    let bucket = subtreeCache.scrollHost
    switch scroll.phase {
    case .mayBegin, .began, .discrete:
      let previousMomentum = bucket.activeMomentumScrollNodeID
      bucket.activeMomentumScrollNodeID = nil
      var hitID = await findScrollableNodeID(at: scroll.position)
      if scroll.phase == .mayBegin, hitID == nil, let previousMomentum,
        isScrollableAndInteractive(previousMomentum)
      {
        hitID = previousMomentum
      }
      if let previous = activeScrollGestureNodeID, previous != hitID {
        await cancelCapturedScrollGesture(nodeID: previous, at: timestamp)
      }
      if let previousMomentum, previousMomentum != hitID {
        await cancelActiveMomentumScroll(nodeID: previousMomentum, at: timestamp)
      }
      activeScrollGestureNodeID = scroll.phase == .discrete ? nil : hitID
      return hitID
    case .ended, .cancelled:
      let previousMomentum = bucket.activeMomentumScrollNodeID
      let target = await resolveActiveOrHitScrollTarget(
        at: scroll.position, clearCapture: true, timestamp: timestamp
      )
      if let previousMomentum, previousMomentum != target {
        await cancelActiveMomentumScroll(nodeID: previousMomentum, at: timestamp)
      }
      if scroll.phase == .ended && scroll.hasNativePhases, let target {
        bucket.activeMomentumScrollNodeID = target
      } else {
        bucket.activeMomentumScrollNodeID = nil
      }
      return target
    case .changed:
      let previousMomentum = bucket.activeMomentumScrollNodeID
      bucket.activeMomentumScrollNodeID = nil
      let target = await resolveActiveOrHitScrollTarget(
        at: scroll.position, clearCapture: false, timestamp: timestamp
      )
      if let previousMomentum, previousMomentum != target {
        await cancelActiveMomentumScroll(nodeID: previousMomentum, at: timestamp)
      }
      return target
    case .momentum:
      if !scroll.hasNativePhases {
        return await resolveActiveOrHitScrollTarget(
          at: scroll.position, clearCapture: false, timestamp: timestamp
        )
      }
      let target: NodeID?
      if let momID = bucket.activeMomentumScrollNodeID {
        if isScrollableAndInteractive(momID) {
          target = momID
        } else {
          bucket.activeMomentumScrollNodeID = nil
          await cancelActiveMomentumScroll(nodeID: momID, at: timestamp)
          target = await resolveActiveOrHitScrollTarget(
            at: scroll.position, clearCapture: false, timestamp: timestamp
          )
        }
      } else {
        target = await resolveActiveOrHitScrollTarget(
          at: scroll.position, clearCapture: false, timestamp: timestamp
        )
      }
      if scroll.momentumPhase == .ended || scroll.momentumPhase == .cancelled {
        bucket.activeMomentumScrollNodeID = nil
      } else if let target {
        bucket.activeMomentumScrollNodeID = target
      }
      return target
    }
  }

  private func resolveActiveOrHitScrollTarget(
    at position: SIMD2<Float>,
    clearCapture: Bool,
    timestamp: Double
  ) async -> NodeID? {
    if let captured = activeScrollGestureNodeID {
      if clearCapture { activeScrollGestureNodeID = nil }
      if isScrollableAndInteractive(captured) { return captured }
      activeScrollGestureNodeID = nil
      await cancelCapturedScrollGesture(nodeID: captured, at: timestamp)
    }
    return await findScrollableNodeID(at: position)
  }

  private func findScrollableNodeID(at position: SIMD2<Float>) async -> NodeID? {
    let result = await session.pipeline.pick(at: position)
    return effectiveHits(from: result.hits).first { isScrollableAndInteractive($0.nodeID) }?.nodeID
  }

  private func isScrollableAndInteractive(_ nodeID: NodeID) -> Bool {
    guard isEffectivelyInteractive(SemanticNodeID(nodeID.rawValue)),
      let record = actionsByNodeID[nodeID],
      record.scrollEnabled, !record.disabled
    else { return false }
    return true
  }

  private static func mapScrollPhase(_ phase: ScrollPhase) -> ScrollGesturePhase {
    switch phase {
    case .began: return .began
    case .changed: return .changed
    case .ended: return .ended
    case .momentum: return .momentum
    case .cancelled: return .cancelled
    case .discrete: return .discrete
    case .mayBegin: return .mayBegin
    }
  }

  private static func mapMomentumPhase(_ phase: ScrollMomentumPhase) -> ScrollGestureMomentumPhase {
    switch phase {
    case .none: return .none
    case .began: return .began
    case .changed: return .changed
    case .ended: return .ended
    case .cancelled: return .cancelled
    }
  }
}
