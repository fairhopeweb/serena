public import SerenaA11y
public import SerenaCore
private import SerenaEdit
public import SerenaHost
private import SerenaLayout
internal import SerenaRuntime

extension SerenaAppHost {
  /// Routes a platform `HostEvent` to pointer hit-testing, `FocusStateMachine`, `TextEdit`, IME,
  /// scroll physics, or environment state.
  public func dispatch(_ event: HostEvent, at timestamp: Double? = nil) async throws {
    let resolvedTime = resolveTimestamp(timestamp ?? eventTimestamp(event))
    geometryReaderRetriesByNodeID.removeAll(keepingCapacity: true)
    switch event {
    case .pointer(let pointer):
      await handlePointer(pointer, at: resolvedTime)
      notifyWakeNeeded()
    case .key(let key):
      handleKey(key, at: resolvedTime)
      notifyWakeNeeded()
    case .scroll(let scroll):
      try await handleScroll(scroll, at: resolvedTime)
      notifyWakeNeeded()
    case .ime(let ime):
      handleIME(ime, at: resolvedTime)
      notifyWakeNeeded()
    case .resize(let width, let height):
      environment.viewportSize = SIMD2(
        width.isFinite ? max(width, 0) : 0,
        height.isFinite ? max(height, 0) : 0
      )
      subtreeCache.tracker.markRootDirty()
    case .scaleChange(let newScale):
      if newScale.isFinite && newScale > 0 {
        scale = min(max(newScale, 0.25), 16.0)
        subtreeCache.invalidateAll()
      }
    case .focusChange(let isWindowFocused):
      if !isWindowFocused {
        await handleWindowFocusLost(at: resolvedTime)
      }
      notifyWakeNeeded()
    case .closeRequested:
      isCloseRequested = true
      notifyWakeNeeded()
    case .themeChange(let hostTheme):
      setTheme(.preset(for: ColorScheme(hostTheme)))
    case .fileDrop(let drop):
      onFileDrop?(drop)
      notifyWakeNeeded()
    case .magnify(let magnify):
      await handleMagnifyEvent(magnify, at: resolvedTime)
      onMagnify?(magnify)
      notifyWakeNeeded()
    case .safeAreaChange(let insets):
      let sanitized = EnvironmentValues.sanitizeInsets(insets)
      if environment.safeAreaInsets != sanitized {
        environment.safeAreaInsets = sanitized
        subtreeCache.tracker.markRootDirty()
        notifyWakeNeeded()
      }
    case .liveResizeChange:
      break
    case .scenePhaseChange(let phase):
      handleScenePhaseChange(phase)
    case .openURL(let urlString):
      _ = dispatchOpenURL(urlString)
    }
  }

  private func handleWindowFocusLost(at resolvedTime: Double) async {
    let prevPressed = activePressedNodeID
    _ = DragMachine.step(state: &dragState, sequence: &dragSequence, event: .cancel)
    markPressedSubtreeDirtyIfChanged(from: prevPressed)
    activePointerCaptureNodeID = nil
    activeSwipeScrollNodeID = nil
    cancelActiveSwipePointers()
    let scrollBucket = subtreeCache.scrollHost
    let previousMomentum = scrollBucket.activeMomentumScrollNodeID
    scrollBucket.activeMomentumScrollNodeID = nil
    if let activeScroll = activeScrollGestureNodeID {
      activeScrollGestureNodeID = nil
      await cancelCapturedScrollGesture(nodeID: activeScroll, at: resolvedTime)
    }
    if let previousMomentum {
      await cancelActiveMomentumScroll(nodeID: previousMomentum, at: resolvedTime)
    }
    textSelectionDragState = .idle
    pendingInlineLink = nil
    readOnlyTextSelection?.isDragging = false
    tapTrackerByNodeID.removeAll(keepingCapacity: true)
    gestureHost.cancelAll(actions: actionsByNodeID)
    clearHoverState()
    stepFocus(.blur)
  }

  /// Triggers an accessibility/agent `SemanticAction` on the node matching stable author `key`.
  @discardableResult
  public func invokeSemanticAction(
    _ action: SemanticAction,
    on key: String,
    value: String? = nil
  ) async -> Bool {
    guard let nodeID = keyToNodeID[key] else {
      return false
    }
    return await invokeSemanticAction(action, on: nodeID, value: value)
  }

  /// Triggers an accessibility/agent `SemanticAction` on `semanticID`.
  @discardableResult
  public func invokeSemanticAction(
    _ action: SemanticAction,
    on semanticID: SemanticNodeID,
    value: String? = nil
  ) async -> Bool {
    await invokeSemanticAction(action, on: NodeID(semanticID.rawValue), value: value)
  }

  /// Triggers an accessibility/agent `SemanticAction` on `nodeID`.
  @discardableResult
  public func invokeSemanticAction(
    _ action: SemanticAction,
    on nodeID: NodeID,
    value: String? = nil
  ) async -> Bool {
    let semanticID = SemanticNodeID(nodeID.rawValue)
    guard semanticTree.node(for: semanticID) != nil else { return false }
    if action == .blur {
      guard focusState.focusedNodeID == semanticID else { return false }
      stepFocus(.blur)
      notifyWakeNeeded()
      return true
    }
    if action == .scrollIntoView {
      let visible = semanticTree.isVisible(semanticID) && isWithinActiveModalScope(semanticID)
      if visible { notifyWakeNeeded() }
      return visible
    }
    guard isEffectivelyInteractive(semanticID) else { return false }
    geometryReaderRetriesByNodeID.removeAll(keepingCapacity: true)
    return dispatchInteractiveSemanticAction(
      action,
      nodeID: nodeID,
      semanticID: semanticID,
      value: value
    )
  }

  private func dispatchInteractiveSemanticAction(
    _ action: SemanticAction,
    nodeID: NodeID,
    semanticID: SemanticNodeID,
    value: String?
  ) -> Bool {
    switch action {
    case .press, .select:
      if let inlineAction = inlineLinkActionsBySemanticID[semanticID] {
        inlineAction()
        notifyWakeNeeded()
        return true
      }
      guard let record = actionsByNodeID[nodeID], !record.disabled else { return false }
      if let onPress = record.onPress {
        onPress()
        notifyWakeNeeded()
        return true
      }
      if record.textLinkRanges.count == 1 {
        let link = record.textLinkRanges[0]
        link.onOpen?(link.url)
        notifyWakeNeeded()
        return true
      }
      if let multiTap = record.multiTap {
        multiTap.action()
        notifyWakeNeeded()
        return true
      }
      return false
    case .focus:
      stepFocus(.focus(semanticID))
      let focused = focusState.focusedNodeID == semanticID
      if focused { notifyWakeNeeded() }
      return focused
    case .setValue:
      guard semanticTree.node(for: semanticID)?.states.contains(.readOnly) != true,
        let value,
        let binding = actionsByNodeID[nodeID]?.textEditBinding
      else { return false }
      applyTextCommands([.selectAll, .insertText(value)], to: binding, nodeID: nodeID, at: nil)
      notifyWakeNeeded()
      return true
    case .increment:
      guard let record = actionsByNodeID[nodeID], !record.disabled,
        let onIncrement = record.onIncrement
      else { return false }
      onIncrement()
      notifyWakeNeeded()
      return true
    case .decrement:
      guard let record = actionsByNodeID[nodeID], !record.disabled,
        let onDecrement = record.onDecrement
      else { return false }
      onDecrement()
      notifyWakeNeeded()
      return true
    case .showContextMenu:
      guard let record = actionsByNodeID[nodeID], !record.disabled,
        let onContextMenu = record.onContextMenu
      else { return false }
      onContextMenu()
      notifyWakeNeeded()
      return true
    default:
      return false
    }
  }

  // MARK: - Interactivity & Modal Scope Barriers

  internal func isWithinActiveModalScope(_ semanticID: SemanticNodeID) -> Bool {
    guard let activeScope = focusState.activeScopeID else {
      return true
    }
    return semanticTree.isInSubtree(
      semanticID,
      of: activeScope,
      skipHiddenSubtrees: true,
      skipDisabledSubtrees: true
    )
  }

  internal func isEffectivelyInteractive(_ semanticID: SemanticNodeID) -> Bool {
    semanticTree.isInteractive(semanticID) && isWithinActiveModalScope(semanticID)
  }

  internal func stepFocus(_ event: FocusEvent) {
    let savedOffscreen = offscreenFocus
    clearOffscreenFocusState()
    if semanticTreeNeedsRebuild {
      materializeSemanticTree()
    }
    let priorFocus = focusState.focusedNodeID
    _ = FocusStateMachine.step(state: &focusState, sequence: &focusSequence, event: event)
    semanticTree.focusedID = focusState.focusedNodeID
    if focusState.focusedNodeID != priorFocus {
      syncFocusStoresFromHostFocus()
      clearTextSelectionDragIfFocusLost()
      cancelActiveIMEIfNeeded(for: priorFocus, offscreenFallback: savedOffscreen)
      subtreeCache.tracker.markRootDirty()
    }
  }

  /// Filters paint-order hits front-to-back, stopping at disabled controls and modal barriers.
  internal func effectiveHits(from hits: [PickHit]) -> [PickHit] {
    let activeModal = focusState.activeScopeID
    var allowed: [PickHit] = []
    allowed.reserveCapacity(hits.count)
    for hit in hits {
      let semID = SemanticNodeID(hit.nodeID.rawValue)
      guard let semNode = semanticTree.node(for: semID) else {
        continue
      }
      if let activeModal,
        !semanticTree.isInSubtree(semID, of: activeModal, skipHiddenSubtrees: true)
      {
        break
      }
      if !semanticTree.isInteractive(semID) {
        break
      }
      allowed.append(hit)
      if semNode.isModalScope {
        break
      }
    }
    return allowed
  }
}

// MARK: - Pointer & Scroll Routing

extension SerenaAppHost {
  private func eventTimestamp(_ event: HostEvent) -> Double? {
    switch event {
    case .pointer(let p): return p.timestamp > 0 ? p.timestamp : nil
    case .key(let k): return k.timestamp > 0 ? k.timestamp : nil
    case .scroll(let s): return s.timestamp > 0 ? s.timestamp : nil
    default: return nil
    }
  }

  private func handlePointer(_ pointer: PointerEvent, at timestamp: Double) async {
    if pointer.phase == .exited || pointer.phase == .cancelled {
      lastPointerPosition = nil
    } else if pointer.position.x.isFinite && pointer.position.y.isFinite {
      lastPointerPosition = pointer.position
    }
    await session.pipeline.setPointerPosition(lastPointerPosition)
    let result = await session.pipeline.pick(at: pointer.position)
    let activeHits = effectiveHits(from: result.hits)
    updateHoverState(for: pointer.phase, hits: activeHits)

    switch pointer.phase {
    case .down:
      handleGesturesPointer(pointer, hits: activeHits, at: timestamp)
      handleSwipePointerDown(pointer, hits: activeHits)
      handlePointerDown(pointer, hits: activeHits)
      handlePointerCaptureDown(pointer, hits: activeHits)
    case .moved:
      handleGesturesPointer(pointer, hits: activeHits, at: timestamp)
      if handleSwipePointerMove(pointer, hits: result.hits) {
        break
      }
      forwardCapturedPointer(pointer, hits: result.hits, releaseAfter: false)
      _ = DragMachine.step(
        state: &dragState,
        sequence: &dragSequence,
        event: .pointerMove(position: pointer.position)
      )
      await handleTextFieldPointerMove(pointer, hits: activeHits)
      await handleReadOnlySelectionPointerMove(pointer, hits: activeHits)
    case .up:
      handleGesturesPointer(pointer, hits: activeHits, at: timestamp)
      let swiped = handleSwipePointerEnd(pointer, hits: result.hits)
      forwardCapturedPointer(pointer, hits: result.hits, releaseAfter: true)
      if !swiped {
        handlePointerUp(pointer, hits: activeHits, at: timestamp)
      }
    case .cancelled:
      handleGesturesPointer(pointer, hits: activeHits, at: timestamp)
      _ = handleSwipePointerEnd(pointer, hits: result.hits)
      forwardCapturedPointer(pointer, hits: result.hits, releaseAfter: true)
      let prevPressed = activePressedNodeID
      _ = DragMachine.step(state: &dragState, sequence: &dragSequence, event: .cancel)
      markPressedSubtreeDirtyIfChanged(from: prevPressed)
      textSelectionDragState = .idle
      pendingInlineLink = nil
      readOnlyTextSelection?.isDragging = false
    case .entered, .exited:
      break
    }
  }

  private func handlePointerCaptureDown(_ pointer: PointerEvent, hits: [PickHit]) {
    activePointerCaptureNodeID = nil
    for hit in hits {
      guard let record = actionsByNodeID[hit.nodeID], !record.disabled,
        let onPointer = record.onPointer
      else {
        continue
      }
      if pointer.button == nil || pointer.button == .primary {
        activePointerCaptureNodeID = hit.nodeID
      }
      onPointer(pointer, hit.rect)
      return
    }
  }

  private func forwardCapturedPointer(
    _ pointer: PointerEvent,
    hits: [PickHit],
    releaseAfter: Bool
  ) {
    guard let captured = activePointerCaptureNodeID else {
      return
    }
    if releaseAfter {
      activePointerCaptureNodeID = nil
    }
    guard let record = actionsByNodeID[captured], !record.disabled,
      let onPointer = record.onPointer
    else {
      activePointerCaptureNodeID = nil
      return
    }
    let rect =
      hits.first(where: { $0.nodeID == captured })?.rect
      ?? session.lastLayoutRect(for: captured)
      ?? .zero
    onPointer(pointer, rect)
  }

  private func handlePointerDown(_ pointer: PointerEvent, hits: [PickHit]) {
    textSelectionDragState = .idle
    var focusTarget: NodeID?
    var pressTarget: NodeID?
    var textEditTarget: NodeID?
    for hit in hits {
      let semID = SemanticNodeID(hit.nodeID.rawValue)
      guard let semNode = semanticTree.node(for: semID) else { continue }
      if focusTarget == nil && semNode.isFocusable {
        focusTarget = hit.nodeID
      }
      if let record = actionsByNodeID[hit.nodeID], !record.disabled {
        if pressTarget == nil && (record.onPress != nil || record.multiTap != nil) {
          pressTarget = hit.nodeID
        }
        if textEditTarget == nil && record.textEditBinding != nil {
          textEditTarget = hit.nodeID
        }
      }
      if textEditTarget != nil || (focusTarget != nil && pressTarget != nil) {
        break
      }
    }

    if let focusTarget {
      stepFocus(.focus(SemanticNodeID(focusTarget.rawValue)))
    } else if focusState.activeScopeID == nil {
      stepFocus(.blur)
    }

    let button = pointer.button ?? .primary
    let isInteractiveControl = pressTarget.map { isInteractiveControlPressTarget($0) } ?? false
    if let textEditTarget, button == .primary {
      clearReadOnlyTextSelection()
      pendingInlineLink = nil
      handleTextFieldPointerDown(pointer, fieldNodeID: textEditTarget, hits: hits)
    } else if isInteractiveControl, button == .primary {
      clearReadOnlyTextSelection()
      pendingInlineLink = nil
    } else if button == .primary {
      handleReadOnlyAndLinkPointerDown(pointer, hits: hits)
    }
    if let pressTarget {
      let prevPressed = activePressedNodeID
      _ = DragMachine.step(
        state: &dragState,
        sequence: &dragSequence,
        event: .pointerDown(nodeID: pressTarget, position: pointer.position, button: button)
      )
      markPressedSubtreeDirtyIfChanged(from: prevPressed)
    }
  }

  private func markPressedSubtreeDirtyIfChanged(from previous: NodeID?) {
    let next = activePressedNodeID
    guard previous != next else { return }
    if let previous { subtreeCache.markSubtreesContaining(previous) }
    if let next { subtreeCache.markSubtreesContaining(next) }
  }

  private func handlePointerUp(_ pointer: PointerEvent, hits: [PickHit], at timestamp: Double) {
    let button = pointer.button ?? .primary
    if button == .primary {
      textSelectionDragState = .idle
    }
    handleReadOnlyAndLinkPointerUp(pointer, hits: hits)
    let prevPressed = activePressedNodeID
    let effects = DragMachine.step(
      state: &dragState,
      sequence: &dragSequence,
      event: .pointerUp(position: pointer.position, button: button)
    )
    markPressedSubtreeDirtyIfChanged(from: prevPressed)
    var clickedMultiTapNode: NodeID?
    effects.forEachEffect { effect in
      guard !gestureHost.suppressChildPress,
        case .clicked(let nodeID, _, let clickedButton) = effect,
        clickedButton == .primary,
        hits.contains(where: { $0.nodeID == nodeID }),
        isEffectivelyInteractive(SemanticNodeID(nodeID.rawValue)),
        let record = actionsByNodeID[nodeID],
        !record.disabled
      else {
        return
      }
      record.onPress?()
      if let multiTap = record.multiTap {
        clickedMultiTapNode = nodeID
        let now = timestamp.isFinite ? timestamp : 0.0
        let nextCount: Int
        if let prev = tapTrackerByNodeID[nodeID],
          now >= prev.lastTimestamp,
          (now - prev.lastTimestamp) <= 0.4
        {
          nextCount = prev.count + 1
        } else {
          nextCount = 1
        }
        if nextCount >= multiTap.count {
          tapTrackerByNodeID.removeValue(forKey: nodeID)
          multiTap.action()
        } else {
          tapTrackerByNodeID[nodeID] = (count: nextCount, lastTimestamp: now)
        }
      }
    }
    if button == .primary {
      if let keep = clickedMultiTapNode {
        tapTrackerByNodeID = tapTrackerByNodeID.filter { $0.key == keep }
      } else {
        tapTrackerByNodeID.removeAll(keepingCapacity: true)
      }
    }
  }

  private func updateHoverState(for phase: PointerPhase, hits: [PickHit]) {
    if phase == .exited || phase == .cancelled {
      clearHoverState()
      return
    }
    lastHoverHits = hits
    lastHoverHitNodeIDs = hits.map(\.nodeID)
    let nextHovered = Set(
      hits.map(\.nodeID).filter { id in
        actionsByNodeID[id]?.onHover != nil && actionsByNodeID[id]?.disabled != true
      }
    )
    for exited in hoveredNodeIDs where !nextHovered.contains(exited) {
      actionsByNodeID[exited]?.onHover?(false)
    }
    for entered in nextHovered where !hoveredNodeIDs.contains(entered) {
      actionsByNodeID[entered]?.onHover?(true)
    }
    hoveredNodeIDs = nextHovered
  }

  private func clearHoverState() {
    for exited in hoveredNodeIDs {
      actionsByNodeID[exited]?.onHover?(false)
    }
    hoveredNodeIDs.removeAll(keepingCapacity: true)
    lastHoverHitNodeIDs.removeAll(keepingCapacity: true)
    lastHoverHits.removeAll(keepingCapacity: true)
    lastPointerPosition = nil
  }

  private func isInteractiveControlPressTarget(_ nodeID: NodeID) -> Bool {
    guard let record = actionsByNodeID[nodeID], !record.disabled else { return false }
    if record.multiTap != nil { return true }
    guard record.onPress != nil else { return false }
    guard let semNode = semanticTree.node(for: SemanticNodeID(nodeID.rawValue)) else {
      return false
    }
    return semNode.isFocusable || semNode.role == .button || semNode.role == .switchControl
      || semNode.role == .link || semNode.role == .menuItem || semNode.role == .tab
  }
}
