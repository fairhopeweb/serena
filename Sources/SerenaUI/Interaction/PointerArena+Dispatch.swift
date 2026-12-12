internal import SerenaA11y
internal import SerenaCore
internal import SerenaEdit
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Pointer & Scroll Orchestration on PointerArena

extension PointerArena {
  internal func handlePointer(
    _ pointer: PointerEvent,
    at timestamp: Double,
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    accentColor: Color,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void
  ) async {
    if pointer.phase == .exited || pointer.phase == .cancelled {
      lastPointerPosition = nil
    } else if pointer.position.x.isFinite && pointer.position.y.isFinite {
      lastPointerPosition = pointer.position
    }
    let needsPresentation =
      pointer.phase == .down
      || (pointer.phase == .moved && textSelection.editableDragState != .idle)
    let (result, presented) = await session.pipeline.pickPointer(
      at: pointer.position, lastPosition: lastPointerPosition,
      includePresentation: needsPresentation
    )
    let activeHits = tables.effectiveHits(
      from: result.hits, session: session, subtreeCache: subtreeCache
    )
    updateHoverState(for: pointer.phase, hits: activeHits, actions: tables.actionsByNodeID)

    switch pointer.phase {
    case .down:
      handleGesturesPointer(
        pointer, hits: activeHits, at: timestamp, actions: tables.actionsByNodeID, session: session
      )
      handlePointerDownTargets(
        pointer,
        hits: activeHits, presented: presented,
        tables: tables,
        textSelection: textSelection,
        accentColor: accentColor,
        session: session,
        subtreeCache: subtreeCache,
        markNeedsPresent: markNeedsPresent
      )
      beginPointerDown(
        pointer, hits: activeHits, actions: tables.actionsByNodeID,
        session: session, timestamp: timestamp
      )
    case .moved:
      await handlePointerMoved(
        pointer, presented: presented,
        rawHits: result.hits,
        activeHits: activeHits,
        at: timestamp,
        tables: tables,
        textSelection: textSelection,
        accentColor: accentColor,
        session: session,
        subtreeCache: subtreeCache,
        markNeedsPresent: markNeedsPresent
      )
    case .up:
      handlePointerUp(
        pointer,
        rawHits: result.hits,
        activeHits: activeHits,
        at: timestamp,
        tables: tables,
        textSelection: textSelection,
        session: session,
        subtreeCache: subtreeCache
      )
    case .cancelled:
      handlePointerCancelled(
        pointer,
        rawHits: result.hits,
        activeHits: activeHits,
        at: timestamp,
        tables: tables,
        textSelection: textSelection,
        session: session,
        subtreeCache: subtreeCache
      )
    case .entered, .exited:
      break
    }
  }

  internal func handleWindowFocusLost(
    at resolvedTime: Double,
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void
  ) async {
    let prevPressed = activePressedNodeID
    stepMachine(
      .cancel,
      actions: tables.actionsByNodeID,
      session: session,
      timestamp: resolvedTime,
      onCancelTextSelection: { textSelection.cancelAllDrags() }
    )
    markPressedSubtreeDirtyIfChanged(from: prevPressed, subtreeCache: subtreeCache)
    if let id = activeSwipeScrollNodeID {
      activeSwipeScrollNodeID = nil
      if cancelSwipeScroll(id, at: resolvedTime, tables: tables, session: session) {
        markNeedsPresent()
      }
    }
    let scrollBucket = subtreeCache.scrollHost
    let previousMomentum = scrollBucket.activeMomentumScrollNodeID
    scrollBucket.activeMomentumScrollNodeID = nil
    if let activeScroll = activeScrollGestureNodeID {
      activeScrollGestureNodeID = nil
      await cancelCapturedScrollGesture(
        nodeID: activeScroll, at: resolvedTime, session: session, markNeedsPresent: markNeedsPresent
      )
    }
    if let previousMomentum {
      await cancelActiveMomentumScroll(
        nodeID: previousMomentum, at: resolvedTime,
        session: session, markNeedsPresent: markNeedsPresent
      )
    }
    stepMachine(
      .pruneTapTracker(keeping: nil),
      actions: tables.actionsByNodeID,
      session: session,
      timestamp: resolvedTime
    )
    gestureHost.cancelAll(actions: tables.actionsByNodeID)
    clearHoverState(actions: tables.actionsByNodeID)
    tables.stepFocus(
      .blur, session: session, subtreeCache: subtreeCache, textSelection: textSelection
    )
  }

  internal func handleScroll(
    _ scroll: ScrollEvent,
    at timestamp: Double,
    tables: CommitTableIndex,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void,
    refreshNativeSurfaces: () async -> Void
  ) async throws {
    let isZeroDeltaIgnorable =
      (scroll.phase == .changed || scroll.phase == .discrete
        || (scroll.phase == .momentum
          && (scroll.momentumPhase == .changed || scroll.momentumPhase == .none)))
      && scroll.delta.x == 0 && scroll.delta.y == 0
    if isZeroDeltaIgnorable { return }

    let isInteractive: (SemanticNodeID) -> Bool = {
      tables.isEffectivelyInteractive($0, session: session, subtreeCache: subtreeCache)
    }
    let filterHits: ([PickHit]) -> [PickHit] = {
      tables.effectiveHits(from: $0, session: session, subtreeCache: subtreeCache)
    }
    let swiped = await handleSwipeScrollIfNeeded(
      scroll,
      tables: tables,
      session: session,
      timestamp: timestamp,
      isInteractive: isInteractive,
      effectiveHits: filterHits,
      cancelScrollGesture: { nodeID, ts in
        await self.cancelCapturedScrollGesture(
          nodeID: nodeID, at: ts, session: session, markNeedsPresent: markNeedsPresent
        )
      }
    )
    if swiped {
      markNeedsPresent()
      return
    }
    guard
      let targetNodeID = await resolveScrollTarget(
        for: scroll,
        at: timestamp,
        scrollBucket: subtreeCache.scrollHost,
        tables: tables,
        session: session,
        isInteractive: isInteractive,
        effectiveHits: filterHits,
        markNeedsPresent: markNeedsPresent
      ),
      tables.actionsByNodeID[targetNodeID]?.scrollEnabled == true,
      tables.actionsByNodeID[targetNodeID]?.disabled == false,
      isInteractive(SemanticNodeID(targetNodeID.rawValue))
    else { return }

    let changed = await session.pipeline.handleScrollGesture(
      nodeID: targetNodeID,
      delta: SIMD2(Double(scroll.delta.x), Double(scroll.delta.y)),
      phase: Self.mapScrollPhase(scroll.phase),
      momentumPhase: Self.mapMomentumPhase(scroll.momentumPhase),
      isPrecise: scroll.isPrecise,
      hasNativePhases: scroll.hasNativePhases,
      timestamp: timestamp
    )
    guard changed else { return }
    markNeedsPresent()
    try await finalizeScrollPostGesture(
      targetNodeID: targetNodeID,
      scroll: scroll,
      at: timestamp,
      tables: tables,
      session: session,
      subtreeCache: subtreeCache,
      markNeedsPresent: markNeedsPresent,
      refreshNativeSurfaces: refreshNativeSurfaces
    )
  }

  private func finalizeScrollPostGesture(
    targetNodeID: NodeID,
    scroll: ScrollEvent,
    at timestamp: Double,
    tables: CommitTableIndex,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void,
    refreshNativeSurfaces: () async -> Void
  ) async throws {
    await subtreeCache.scrollHost.applyScrollSnapIfNeeded(
      for: targetNodeID,
      phase: scroll.phase,
      momentumPhase: scroll.momentumPhase,
      hasNativePhases: scroll.hasNativePhases,
      session: session,
      markNeedsPresent: markNeedsPresent
    )

    if !(await session.hasAttachedSurface) {
      if tables.actionsByNodeID[targetNodeID]?.onVirtualScroll != nil {
        await subtreeCache.scrollHost.syncVirtualScrollNodeImmediate(
          nodeID: targetNodeID,
          tables: tables,
          session: session
        )
      }
      _ = try await session.pipeline.renderFrame(at: timestamp, recordTrace: false)
    }

    if subtreeCache.scrollHost.scrollRegistrations[targetNodeID]?.positionBinding != nil {
      await subtreeCache.scrollHost.syncUserScrollPosition(for: targetNodeID, session: session)
    }
    await refreshNativeSurfaces()
  }

  private func cancelCapturedScrollGesture(
    nodeID: NodeID,
    at timestamp: Double,
    session: AppSession,
    markNeedsPresent: () -> Void
  ) async {
    let changed = await session.pipeline.handleScrollGesture(
      nodeID: nodeID, delta: .zero, phase: .cancelled, isPrecise: true, timestamp: timestamp
    )
    if changed { markNeedsPresent() }
  }

  private func cancelActiveMomentumScroll(
    nodeID: NodeID,
    at timestamp: Double,
    session: AppSession,
    markNeedsPresent: () -> Void
  ) async {
    let changed = await session.pipeline.handleScrollGesture(
      nodeID: nodeID, delta: .zero, phase: .momentum, momentumPhase: .cancelled,
      isPrecise: true, hasNativePhases: true, timestamp: timestamp
    )
    if changed { markNeedsPresent() }
  }

  private func handlePointerMoved(
    _ pointer: PointerEvent, presented: [HitEntry],
    rawHits: [PickHit],
    activeHits: [PickHit],
    at timestamp: Double,
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    accentColor: Color,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void
  ) async {
    let prevPressed = activePressedNodeID
    if handleSwipePointerMove(
      pointer, hits: rawHits, actions: tables.actionsByNodeID,
      session: session, textSelection: textSelection, timestamp: timestamp
    ) {
      markPressedSubtreeDirtyIfChanged(from: prevPressed, subtreeCache: subtreeCache)
      return
    }
    handleGesturesPointer(
      pointer, hits: activeHits, at: timestamp, actions: tables.actionsByNodeID, session: session
    )
    forwardCapturedPointer(
      pointer, hits: rawHits, releaseAfter: false, actions: tables.actionsByNodeID, session: session
    )
    _ = DragMachine.step(
      state: &dragState,
      sequence: &dragSequence,
      event: .pointerMove(position: pointer.position)
    )
    textSelection.handleEditablePointerMove(
      pointer, presented: presented,
      hits: activeHits,
      tables: tables,
      session: session,
      subtreeCache: subtreeCache
    )
    await textSelection.handleReadOnlyPointerMove(
      pointer,
      hits: activeHits,
      tables: tables,
      accentColor: accentColor,
      session: session,
      markHighlightChanged: {
        subtreeCache.tracker.markRootDirty()
        markNeedsPresent()
      }
    )
  }

  private func handlePointerDownTargets(
    _ pointer: PointerEvent,
    hits: [PickHit], presented: [HitEntry],
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    accentColor: Color,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void
  ) {
    textSelection.editableDragState = .idle
    let tree =
      hits.isEmpty
      ? tables.storedSemanticTree
      : tables.semanticTree(session: session, subtreeCache: subtreeCache)
    let targets = Self.resolvePointerDownTargets(hits: hits, tables: tables, tree: tree)

    if let focusTarget = targets.focus {
      tables.stepFocus(
        .focus(SemanticNodeID(focusTarget.rawValue)),
        session: session, subtreeCache: subtreeCache, textSelection: textSelection
      )
    } else if tables.focusState.activeScopeID == nil, tables.effectiveFocusedNodeID != nil {
      tables.stepFocus(
        .blur, session: session, subtreeCache: subtreeCache, textSelection: textSelection
      )
    }

    let button = pointer.button ?? .primary
    let isInteractiveControl =
      targets.press.map { Self.isInteractiveControlPressTarget($0, tables: tables, tree: tree) }
      ?? false
    let markChanged: () -> Void = {
      subtreeCache.tracker.markRootDirty()
      markNeedsPresent()
    }
    if let textEditTarget = targets.textEdit, button == .primary {
      textSelection.clearReadOnlySelection(session: session, markChanged: markChanged)
      textSelection.pendingInlineLink = nil
      textSelection.handleEditablePointerDown(
        pointer, fieldNodeID: textEditTarget, hits: hits, presented: presented,
        actions: tables.actionsByNodeID, session: session,
        mutateTextEdit: { binding, nodeID, notify, body in
          TextSelectionCoordinator.mutateTextEdit(
            binding: binding, nodeID: nodeID, notifyOnChange: notify,
            tables: tables, subtreeCache: subtreeCache, mutate: body
          )
        }
      )
    } else if isInteractiveControl, button == .primary {
      textSelection.clearReadOnlySelection(session: session, markChanged: markChanged)
      textSelection.pendingInlineLink = nil
    } else if button == .primary {
      _ = textSelection.handleReadOnlyAndLinkPointerDown(
        pointer, hits: hits, actions: tables.actionsByNodeID,
        orderedSelectableNodeIDs: tables.orderedSelectableTextNodeIDs,
        accentColor: accentColor, session: session, markHighlightChanged: markChanged
      )
    }
    if let pressTarget = targets.press {
      let prevPressed = activePressedNodeID
      _ = DragMachine.step(
        state: &dragState,
        sequence: &dragSequence,
        event: .pointerDown(nodeID: pressTarget, position: pointer.position, button: button)
      )
      markPressedSubtreeDirtyIfChanged(from: prevPressed, subtreeCache: subtreeCache)
    }
  }

  private static func resolvePointerDownTargets(
    hits: [PickHit],
    tables: CommitTableIndex,
    tree: SemanticTree
  ) -> (focus: NodeID?, press: NodeID?, textEdit: NodeID?) {
    var focusTarget: NodeID?
    var pressTarget: NodeID?
    var textEditTarget: NodeID?
    for hit in hits {
      let semID = SemanticNodeID(hit.nodeID.rawValue)
      guard let semNode = tree.node(for: semID) else { continue }
      if focusTarget == nil && semNode.isFocusable { focusTarget = hit.nodeID }
      if let record = tables.actionsByNodeID[hit.nodeID], !record.disabled {
        if pressTarget == nil && (record.onPress != nil || record.multiTap != nil) {
          pressTarget = hit.nodeID
        }
        if textEditTarget == nil && record.textEditBinding != nil { textEditTarget = hit.nodeID }
      }
      if textEditTarget != nil || (focusTarget != nil && pressTarget != nil) { break }
    }
    return (focusTarget, pressTarget, textEditTarget)
  }

  private func handlePointerUp(
    _ pointer: PointerEvent,
    rawHits: [PickHit],
    activeHits: [PickHit],
    at timestamp: Double,
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) {
    handleGesturesPointer(
      pointer, hits: activeHits, at: timestamp, actions: tables.actionsByNodeID, session: session
    )
    let swiped = handleSwipePointerEnd(
      pointer, hits: rawHits, tables: tables, subtreeCache: subtreeCache, session: session
    )
    forwardCapturedPointer(
      pointer, hits: rawHits, releaseAfter: true, actions: tables.actionsByNodeID, session: session
    )
    let button = pointer.button ?? .primary
    stepMachine(
      .pointerUp(button: button), actions: tables.actionsByNodeID,
      session: session, timestamp: timestamp
    )
    guard !swiped else { return }

    textSelection.endEditableDragIfPrimary(button)
    textSelection.handleReadOnlyAndLinkPointerUp(
      pointer, hits: activeHits, actions: tables.actionsByNodeID,
      orderedSelectableNodeIDs: tables.orderedSelectableTextNodeIDs, session: session
    )
    let prevPressed = activePressedNodeID
    let effects = DragMachine.step(
      state: &dragState,
      sequence: &dragSequence,
      event: .pointerUp(position: pointer.position, button: button)
    )
    markPressedSubtreeDirtyIfChanged(from: prevPressed, subtreeCache: subtreeCache)
    var clickedMultiTapNode: NodeID?
    effects.forEachEffect { effect in
      guard !suppressChildPress,
        case .clicked(let nodeID, _, let clickedButton) = effect,
        clickedButton == .primary,
        activeHits.contains(where: { $0.nodeID == nodeID }),
        tables.isEffectivelyInteractive(
          SemanticNodeID(nodeID.rawValue), session: session, subtreeCache: subtreeCache
        ),
        let record = tables.actionsByNodeID[nodeID],
        !record.disabled
      else { return }
      record.onPress?()
      if let multiTap = record.multiTap {
        clickedMultiTapNode = nodeID
        stepMachine(
          .recordMultiTap(nodeID: nodeID, requiredCount: multiTap.count, timestamp: timestamp),
          actions: tables.actionsByNodeID, session: session, timestamp: timestamp
        )
      }
    }
    if button == .primary {
      stepMachine(
        .pruneTapTracker(keeping: clickedMultiTapNode),
        actions: tables.actionsByNodeID, session: session, timestamp: timestamp
      )
    }
  }

  private func handlePointerCancelled(
    _ pointer: PointerEvent,
    rawHits: [PickHit],
    activeHits: [PickHit],
    at timestamp: Double,
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) {
    handleGesturesPointer(
      pointer, hits: activeHits, at: timestamp, actions: tables.actionsByNodeID, session: session
    )
    _ = handleSwipePointerEnd(
      pointer, hits: rawHits, tables: tables, subtreeCache: subtreeCache, session: session
    )
    forwardCapturedPointer(
      pointer, hits: rawHits, releaseAfter: true, actions: tables.actionsByNodeID, session: session
    )
    let prevPressed = activePressedNodeID
    stepMachine(
      .cancel, actions: tables.actionsByNodeID, session: session, timestamp: timestamp,
      onCancelTextSelection: { textSelection.cancelAllDrags() }
    )
    markPressedSubtreeDirtyIfChanged(from: prevPressed, subtreeCache: subtreeCache)
  }

  private func markPressedSubtreeDirtyIfChanged(
    from previous: NodeID?,
    subtreeCache: SubtreeCacheStore
  ) {
    let next = activePressedNodeID
    guard previous != next else { return }
    if let previous { subtreeCache.markSubtreesContaining(previous) }
    if let next { subtreeCache.markSubtreesContaining(next) }
  }

  private static func isInteractiveControlPressTarget(
    _ nodeID: NodeID,
    tables: CommitTableIndex,
    tree: SemanticTree
  ) -> Bool {
    guard let record = tables.actionsByNodeID[nodeID], !record.disabled else { return false }
    if record.multiTap != nil { return true }
    guard record.onPress != nil else { return false }
    guard let semNode = tree.node(for: SemanticNodeID(nodeID.rawValue)) else { return false }
    return semNode.isFocusable || semNode.role == .button || semNode.role == .switchControl
      || semNode.role == .link || semNode.role == .menuItem || semNode.role == .tab
  }
}
