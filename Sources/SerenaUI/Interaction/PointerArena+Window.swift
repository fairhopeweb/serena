internal import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Collaborator Window Query & Scroll Target Extensions

extension CommitTableIndex {
  internal func windowDragRegions(
    semanticTree: SemanticTree,
    viewport: SIMD2<Float>,
    session: AppSession,
    isWithinActiveModalScope: (SemanticNodeID) -> Bool
  ) -> [LayoutRect] {
    guard !orderedWindowDragRegionNodeIDs.isEmpty else { return [] }
    // Input and presentation signals can request shell controls several times per frame.
    // Drag cutouts belong to the committed layout and change with scope or viewport.
    let scope = focusState.activeScopeID
    if let dragRegions, dragRegions.scope == scope, dragRegions.viewport == viewport {
      return dragRegions.rects
    }
    var parentByID: [SemanticNodeID: SemanticNodeID] = [:]
    var cutouts: [(semID: SemanticNodeID, rect: LayoutRect)] = []
    semanticTree.traversePreOrder(skipHiddenSubtrees: true) { semNode, _ in
      for child in semNode.children { parentByID[child] = semNode.id }
      let nodeID = NodeID(semNode.id.rawValue)
      guard Self.isInteractiveDragCutout(semNode: semNode, record: actionsByNodeID[nodeID]),
        let rawRect = session.lastLayoutRect(for: nodeID),
        let rect = WindowDragRegionMath.clampToViewport(rawRect, viewport: viewport)
      else { return }
      cutouts.append((semID: semNode.id, rect: rect))
    }

    var rects: [LayoutRect] = []
    rects.reserveCapacity(orderedWindowDragRegionNodeIDs.count)
    for nodeID in orderedWindowDragRegionNodeIDs {
      guard cachedLiveNodeIDs.contains(nodeID),
        actionsByNodeID[nodeID]?.isWindowDragRegion == true
      else { continue }
      let semID = SemanticNodeID(nodeID.rawValue)
      guard semanticTree.isVisible(semID),
        isWithinActiveModalScope(semID),
        let rawRect = session.lastLayoutRect(for: nodeID),
        let baseRect = WindowDragRegionMath.clampToViewport(rawRect, viewport: viewport)
      else { continue }
      var excluded: Set<SemanticNodeID> = [semID]
      var cursor = parentByID[semID]
      while let anc = cursor, excluded.insert(anc).inserted { cursor = parentByID[anc] }
      let applicable = cutouts.compactMap { excluded.contains($0.semID) ? nil : $0.rect }
      rects.append(contentsOf: WindowDragRegionMath.subtract(applicable, from: baseRect))
    }
    dragRegions = (scope, viewport, rects)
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
    default: break
    }
    guard let record else { return false }
    return record.onPress != nil || record.onPointer != nil || record.multiTap != nil
      || record.textEditBinding != nil || record.onIncrement != nil
      || record.onDecrement != nil || record.scrollEnabled
      || !record.gestures.isEmpty || record.draggable != nil
      || record.isTextSelectable || !record.textLinkRanges.isEmpty
  }
}

extension ScrollHostBucket {
  internal func syncVirtualScrollOffsetsIfNeeded(
    tables: CommitTableIndex,
    session: AppSession
  ) async {
    guard !tables.virtualScrollNodeIDs.isEmpty else { return }
    let snapshots = await session.pipeline.virtualScrollSyncSnapshot(
      for: tables.virtualScrollNodeIDs)
    for entry in snapshots {
      guard let record = tables.actionsByNodeID[entry.nodeID],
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
      guard abs(delta) >= threshold || (!entry.isActive && abs(delta) > 0.25) else { continue }
      lastVirtualSyncTargetByNodeID[entry.nodeID] = targetY
      ScrollDirtyScope.$isActive.withValue(true) { virtualScroll(Float(delta)) }
      await session.pipeline.markVirtualScrollSynced(nodeID: entry.nodeID, offset: targetY)
      if scrollRegistrations[entry.nodeID]?.positionBinding != nil {
        await syncUserScrollPosition(for: entry.nodeID, session: session)
      }
    }
  }

  internal func syncVirtualScrollNodeImmediate(
    nodeID: NodeID,
    tables: CommitTableIndex,
    session: AppSession
  ) async {
    let snapshots = await session.pipeline.virtualScrollSyncSnapshot(for: [nodeID])
    guard let entry = snapshots.first, let record = tables.actionsByNodeID[nodeID],
      let virtualScroll = record.onVirtualScroll
    else { return }
    let clampedMax = entry.maxY.isFinite ? max(entry.maxY, 0.0) : 0.0
    let rawY = entry.offsetY.isFinite ? entry.offsetY : 0.0
    let targetY = min(max(rawY, 0.0), clampedMax)
    let referenceY = lastVirtualSyncTargetByNodeID[nodeID] ?? record.virtualScrollBaseOffset
    let delta = targetY - referenceY
    guard abs(delta) > 1e-6 else { return }
    lastVirtualSyncTargetByNodeID[nodeID] = targetY
    ScrollDirtyScope.$isActive.withValue(true) { virtualScroll(Float(delta)) }
    await session.pipeline.markVirtualScrollSynced(nodeID: nodeID, offset: targetY)
    if scrollRegistrations[nodeID]?.positionBinding != nil {
      await syncUserScrollPosition(for: nodeID, session: session)
    }
  }
}

extension PointerArena {
  internal func activeCursorStyle(
    semanticTree: SemanticTree,
    actions: [NodeID: ActionRecord],
    textSelection: TextSelectionCoordinator,
    session: AppSession,
    isInteractive: (SemanticNodeID) -> Bool
  ) -> CursorStyle {
    for nodeID in lastHoverHitNodeIDs {
      let semID = SemanticNodeID(nodeID.rawValue)
      guard let semNode = semanticTree.node(for: semID) else { continue }
      guard isInteractive(semID) else { break }
      let record = actions[nodeID]
      if record?.disabled == true { break }
      if let explicitCursor = record?.cursorStyle { return explicitCursor }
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
          textSelection.inlineLink(
            at: pointerPos, in: nodeID, hits: lastHoverHits, actions: actions, session: session
          ) != nil
        {
          return .pointer
        }
        if record.isTextSelectable { return .text }
      } else if record?.isTextSelectable == true {
        return .text
      }
      if record?.onPress != nil { return .pointer }
      if semNode.isModalScope { break }
    }
    return .default
  }

  internal func resolveScrollTarget(
    for scroll: ScrollEvent,
    at timestamp: Double,
    scrollBucket: ScrollHostBucket,
    tables: CommitTableIndex,
    session: AppSession,
    isInteractive: (SemanticNodeID) -> Bool,
    effectiveHits: ([PickHit]) -> [PickHit],
    markNeedsPresent: () -> Void
  ) async -> NodeID? {
    func isScrollable(_ id: NodeID) -> Bool {
      guard let r = tables.actionsByNodeID[id], r.scrollEnabled, !r.disabled,
        isInteractive(SemanticNodeID(id.rawValue))
      else { return false }
      return true
    }
    func resolveActive(_ position: SIMD2<Float>, _ clearCapture: Bool) async -> NodeID? {
      await self.resolveActiveOrHitScrollTarget(
        at: position, delta: scroll.delta, clearCapture: clearCapture,
        timestamp: timestamp, session: session, tables: tables,
        isScrollable: isScrollable, effectiveHits: effectiveHits, markNeedsPresent: markNeedsPresent
      )
    }

    switch scroll.phase {
    case .mayBegin, .began, .discrete:
      let previousMomentum = scrollBucket.activeMomentumScrollNodeID
      scrollBucket.activeMomentumScrollNodeID = nil
      var hit = await startScrollTarget(
        for: scroll, session: session, tables: tables, isScrollable: isScrollable,
        effectiveHits: effectiveHits)
      if scroll.phase == .mayBegin, hit == nil, let previousMomentum,
        isScrollable(previousMomentum)
      {
        hit = ScrollTargets(previousMomentum)
      }
      let hitID = hit?.primary
      if let previous = activeScrollGesture?.primary, previous != hitID {
        await cancelScrollGesture(
          nodeID: previous, momentum: false, at: timestamp,
          session: session, markNeedsPresent: markNeedsPresent
        )
      }
      if let previousMomentum, previousMomentum != hitID {
        await cancelScrollGesture(
          nodeID: previousMomentum, momentum: true, at: timestamp,
          session: session, markNeedsPresent: markNeedsPresent
        )
      }
      activeScrollGesture = hit.flatMap {
        if scroll.phase == .discrete { return nil }
        return scroll.phase == .mayBegin ? .tracking($0) : .dragging($0)
      }
      return hitID
    case .ended, .cancelled:
      let previousMomentum = scrollBucket.activeMomentumScrollNodeID
      let target = await resolveActive(scroll.position, true)
      if let previousMomentum, previousMomentum != target {
        await cancelScrollGesture(
          nodeID: previousMomentum, momentum: true, at: timestamp,
          session: session, markNeedsPresent: markNeedsPresent
        )
      }
      scrollBucket.activeMomentumScrollNodeID =
        (scroll.phase == .ended && scroll.hasNativePhases) ? target : nil
      return target
    case .changed:
      let previousMomentum = scrollBucket.activeMomentumScrollNodeID
      scrollBucket.activeMomentumScrollNodeID = nil
      let target = await resolveActive(scroll.position, false)
      if let previousMomentum, previousMomentum != target {
        await cancelScrollGesture(
          nodeID: previousMomentum, momentum: true, at: timestamp,
          session: session, markNeedsPresent: markNeedsPresent
        )
      }
      return target
    case .momentum:
      return await resolveMomentumScrollTarget(
        scroll, at: timestamp, scrollBucket: scrollBucket, session: session,
        isScrollable: isScrollable, resolveActive: resolveActive, markNeedsPresent: markNeedsPresent
      )
    }
  }

  private func resolveMomentumScrollTarget(
    _ scroll: ScrollEvent,
    at timestamp: Double,
    scrollBucket: ScrollHostBucket,
    session: AppSession,
    isScrollable: (NodeID) -> Bool,
    resolveActive: (SIMD2<Float>, Bool) async -> NodeID?,
    markNeedsPresent: () -> Void
  ) async -> NodeID? {
    if !scroll.hasNativePhases {
      return await resolveActive(scroll.position, false)
    }
    let target: NodeID?
    if let momID = scrollBucket.activeMomentumScrollNodeID {
      if isScrollable(momID) {
        target = momID
      } else {
        scrollBucket.activeMomentumScrollNodeID = nil
        await cancelScrollGesture(
          nodeID: momID, momentum: true, at: timestamp,
          session: session, markNeedsPresent: markNeedsPresent
        )
        target = await resolveActive(scroll.position, false)
      }
    } else {
      target = await resolveActive(scroll.position, false)
    }
    if scroll.momentumPhase == .ended || scroll.momentumPhase == .cancelled {
      scrollBucket.activeMomentumScrollNodeID = nil
    } else if let target {
      scrollBucket.activeMomentumScrollNodeID = target
    }
    return target
  }

  private func resolveActiveOrHitScrollTarget(
    at position: SIMD2<Float>,
    delta: SIMD2<Float>,
    clearCapture: Bool,
    timestamp: Double,
    session: AppSession,
    tables: CommitTableIndex,
    isScrollable: (NodeID) -> Bool,
    effectiveHits: ([PickHit]) -> [PickHit],
    markNeedsPresent: () -> Void
  ) async -> NodeID? {
    if let capture = activeScrollGesture?.targets {
      let target = clearCapture ? capture : capture.resolved(for: delta)
      let valid = isScrollable(target.primary)
      activeScrollGesture = clearCapture || !valid ? nil : .dragging(target)
      if !valid || capture.primary != target.primary {
        await cancelScrollGesture(
          nodeID: capture.primary, momentum: false, at: timestamp,
          session: session, markNeedsPresent: markNeedsPresent
        )
      }
      if valid { return target.primary }
    }
    return await pickScrollTarget(
      at: position, delta: delta, session: session, tables: tables,
      effectiveHits: effectiveHits
    )?.primary
  }

  private func startScrollTarget(
    for scroll: ScrollEvent, session: AppSession, tables: CommitTableIndex,
    isScrollable: (NodeID) -> Bool, effectiveHits: ([PickHit]) -> [PickHit]
  ) async -> ScrollTargets? {
    if scroll.phase == .began, case .tracking(let pending) = activeScrollGesture {
      let target = pending.resolved(for: scroll.delta)
      if isScrollable(target.primary) { return target }
    }
    return await pickScrollTarget(
      at: scroll.position, delta: scroll.delta, session: session, tables: tables,
      effectiveHits: effectiveHits
    )
  }

  private func pickScrollTarget(
    at position: SIMD2<Float>, delta: SIMD2<Float>, session: AppSession,
    tables: CommitTableIndex, effectiveHits: ([PickHit]) -> [PickHit]
  ) async -> ScrollTargets? {
    let result = await session.pipeline.pick(at: position)
    let hits = effectiveHits(result.hits).compactMap { hit -> NodeID? in
      guard let action = tables.actionsByNodeID[hit.nodeID], action.scrollEnabled,
        !action.disabled
      else { return nil }
      return hit.nodeID
    }
    guard let first = hits.first else { return nil }
    guard hits.count > 1 else { return ScrollTargets(first) }
    return await session.pipeline.nestedScrollTargets(first: first, hits: hits).resolved(for: delta)
  }

  private func cancelScrollGesture(
    nodeID: NodeID,
    momentum: Bool,
    at timestamp: Double,
    session: AppSession,
    markNeedsPresent: () -> Void
  ) async {
    let changed: Bool
    if momentum {
      changed = await session.pipeline.handleScrollGesture(
        nodeID: nodeID, delta: .zero, phase: .momentum, momentumPhase: .cancelled,
        isPrecise: true, hasNativePhases: true, timestamp: timestamp
      )
    } else {
      changed = await session.pipeline.handleScrollGesture(
        nodeID: nodeID, delta: .zero, phase: .cancelled, isPrecise: true, timestamp: timestamp
      )
    }
    if changed { markNeedsPresent() }
  }

  internal func cancelSwipeScroll(
    _ id: NodeID, at timestamp: Double, tables: CommitTableIndex, session: AppSession
  ) -> Bool {
    guard let handler = tables.actionsByNodeID[id]?.onScrollSwipe else { return false }
    let cancel = ScrollEvent(
      position: lastPointerPosition ?? .zero, delta: .zero, phase: .cancelled, timestamp: timestamp
    )
    return handler(cancel, session.lastLayoutRect(for: id) ?? .zero)
  }

  internal func handleSwipeScrollIfNeeded(
    _ scroll: ScrollEvent,
    tables: CommitTableIndex,
    session: AppSession,
    timestamp: Double,
    isInteractive: (SemanticNodeID) -> Bool,
    effectiveHits: ([PickHit]) -> [PickHit],
    cancelScrollGesture: (NodeID, Double) async -> Void
  ) async -> Bool {
    guard scroll.delta.x.isFinite && scroll.delta.y.isFinite && scroll.position.x.isFinite else {
      return false
    }
    if let captured = activeSwipeScrollNodeID {
      let clearCapture =
        scroll.phase == .ended || scroll.phase == .cancelled
        || (scroll.phase == .momentum
          && (scroll.momentumPhase == .ended || scroll.momentumPhase == .cancelled))
      if clearCapture { activeSwipeScrollNodeID = nil }
      if isInteractive(SemanticNodeID(captured.rawValue)),
        let record = tables.actionsByNodeID[captured], !record.disabled,
        let handler = record.onScrollSwipe
      {
        let rect = session.lastLayoutRect(for: captured) ?? .zero
        return handler(scroll, rect)
      }
      activeSwipeScrollNodeID = nil
      return cancelSwipeScroll(captured, at: timestamp, tables: tables, session: session)
    }
    guard tables.hasSwipeHandlers, scroll.phase != .momentum,
      abs(scroll.delta.x) > abs(scroll.delta.y)
    else {
      return false
    }
    let result = await session.pipeline.pick(at: scroll.position)
    for hit in effectiveHits(result.hits) {
      guard let record = tables.actionsByNodeID[hit.nodeID], !record.disabled,
        let handler = record.onScrollSwipe
      else { continue }
      if handler(scroll, hit.rect) {
        if scroll.phase == .began || scroll.phase == .mayBegin || scroll.phase == .changed {
          activeSwipeScrollNodeID = hit.nodeID
        }
        if let pendingVertical = activeScrollGesture?.primary {
          activeScrollGesture = nil
          await cancelScrollGesture(pendingVertical, timestamp)
        }
        return true
      }
    }
    return false
  }

  internal static func mapScrollPhase(_ phase: ScrollInputPhase) -> ScrollGesturePhase {
    switch phase {
    case .began: .began
    case .changed: .changed
    case .ended: .ended
    case .momentum: .momentum
    case .cancelled: .cancelled
    case .discrete: .discrete
    case .mayBegin: .mayBegin
    }
  }

  internal static func mapMomentumPhase(_ phase: ScrollMomentumPhase) -> ScrollGestureMomentumPhase
  {
    switch phase {
    case .none: .none
    case .began: .began
    case .changed: .changed
    case .ended: .ended
    case .cancelled: .cancelled
    }
  }
}
