internal import SerenaA11y
internal import SerenaCore
internal import SerenaEdit
internal import SerenaHostSPI
internal import SerenaRuntime

// MARK: - Focus, Modal Scope, Offscreen Remount, & Semantic Actions on CommitTableIndex

extension CommitTableIndex {
  internal func isWithinActiveModalScope(
    _ semanticID: SemanticNodeID,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) -> Bool {
    guard let activeScope = focusState.activeScopeID else { return true }
    let tree = semanticTree(session: session, subtreeCache: subtreeCache)
    return tree.isInSubtree(
      semanticID, of: activeScope, skipHiddenSubtrees: true, skipDisabledSubtrees: true
    )
  }

  internal func isEffectivelyInteractive(
    _ semanticID: SemanticNodeID,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) -> Bool {
    let tree = semanticTree(session: session, subtreeCache: subtreeCache)
    guard tree.isInteractive(semanticID) else { return false }
    guard let activeScope = focusState.activeScopeID else { return true }
    return tree.isInSubtree(
      semanticID, of: activeScope, skipHiddenSubtrees: true, skipDisabledSubtrees: true
    )
  }

  internal func effectiveHits(
    from hits: [PickHit],
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) -> [PickHit] {
    guard !hits.isEmpty else { return [] }
    let tree = semanticTree(session: session, subtreeCache: subtreeCache)
    let activeModal = focusState.activeScopeID
    var allowed: [PickHit] = []
    allowed.reserveCapacity(hits.count)
    for hit in hits {
      let semID = SemanticNodeID(hit.nodeID.rawValue)
      guard let semNode = tree.node(for: semID) else { continue }
      if let activeModal,
        !tree.isInSubtree(semID, of: activeModal, skipHiddenSubtrees: true)
      {
        break
      }
      if !tree.isInteractive(semID) { break }
      allowed.append(hit)
      if semNode.isModalScope { break }
    }
    return allowed
  }

  internal func stepFocus(
    _ event: FocusEvent,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    textSelection: TextSelectionCoordinator
  ) {
    let priorFocus = focusState.focusedNodeID
    let outgoingEdit = textEditBinding(for: priorFocus)
    offscreenFocus = nil
    if semanticTreeNeedsRebuild {
      materializeSemanticTree(session: session, subtreeCache: subtreeCache)
    }
    _ = FocusStateMachine.step(state: &focusState, sequence: &focusSequence, event: event)
    storedSemanticTree.focusedID = focusState.focusedNodeID
    if focusState.focusedNodeID != priorFocus {
      syncFocusStoresFromHostFocus()
      textSelection.clearEditableDragIfFocusLost(focusedNodeID: focusState.focusedNodeID)
      if let priorFocus, let outgoingEdit {
        TextSelectionCoordinator.mutateTextEdit(
          binding: outgoingEdit, nodeID: NodeID(priorFocus.rawValue), notifyOnChange: false,
          tables: self, subtreeCache: subtreeCache
        ) { edit in
          edit.cancelComposition()
        }
      }
      subtreeCache.tracker.markRootDirty()
    }
  }

  internal func textEditBinding(for semanticID: SemanticNodeID?) -> TextEditBinding? {
    guard let semanticID else { return nil }
    if offscreenFocus?.nodeID == semanticID { return offscreenFocus?.action?.textEditBinding }
    return actionsByNodeID[NodeID(semanticID.rawValue)]?.textEditBinding
  }

  private func cancelOutgoingComposition(
    _ binding: TextEditBinding, nodeID: NodeID, subtreeCache: SubtreeCacheStore
  ) {
    guard binding.controller.edit.isComposing else { return }
    // The rebuilt tables may lack the field's secure flag or refer to a different control.
    // Restore the outgoing edit without publishing its text into the incoming semantic tree.
    binding.controller.edit.cancelComposition()
    subtreeCache.markSubtreesContaining(nodeID)
  }

  internal func dispatchInteractiveSemanticAction(
    _ action: SemanticAction,
    nodeID: NodeID,
    semanticID: SemanticNodeID,
    value: String?,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    textSelection: TextSelectionCoordinator,
    notifyWake: () -> Void
  ) -> Bool {
    switch action {
    case .press, .select:
      return dispatchPressOrSelectAction(
        nodeID: nodeID, semanticID: semanticID, notifyWake: notifyWake
      )
    case .focus:
      stepFocus(
        .focus(semanticID),
        session: session,
        subtreeCache: subtreeCache,
        textSelection: textSelection
      )
      let focused = focusState.focusedNodeID == semanticID
      if focused { notifyWake() }
      return focused
    case .setValue:
      let tree = semanticTree(session: session, subtreeCache: subtreeCache)
      guard tree.node(for: semanticID)?.states.contains(.readOnly) != true,
        let value,
        let binding = actionsByNodeID[nodeID]?.textEditBinding
      else { return false }
      TextSelectionCoordinator.mutateTextEdit(
        binding: binding,
        nodeID: nodeID,
        notifyOnChange: true,
        tables: self,
        subtreeCache: subtreeCache
      ) { edit in
        edit.apply(.selectAll, timestamp: nil)
        edit.apply(.insertText(value), timestamp: nil)
      }
      notifyWake()
      return true
    case .increment:
      guard let record = actionsByNodeID[nodeID], !record.disabled,
        let onIncrement = record.onIncrement
      else { return false }
      onIncrement()
      notifyWake()
      return true
    case .decrement:
      guard let record = actionsByNodeID[nodeID], !record.disabled,
        let onDecrement = record.onDecrement
      else { return false }
      onDecrement()
      notifyWake()
      return true
    case .showContextMenu:
      guard let record = actionsByNodeID[nodeID], !record.disabled,
        let onContextMenu = record.onContextMenu
      else { return false }
      onContextMenu()
      notifyWake()
      return true
    default:
      return false
    }
  }

  private func dispatchPressOrSelectAction(
    nodeID: NodeID,
    semanticID: SemanticNodeID,
    notifyWake: () -> Void
  ) -> Bool {
    if let inlineAction = inlineLinkActionsBySemanticID[semanticID] {
      inlineAction()
      notifyWake()
      return true
    }
    guard let record = actionsByNodeID[nodeID], !record.disabled else { return false }
    if let onPress = record.onPress {
      onPress()
      notifyWake()
      return true
    }
    if record.textLinkRanges.count == 1 {
      let link = record.textLinkRanges[0]
      link.onOpen?(link.url)
      notifyWake()
      return true
    }
    if let multiTap = record.multiTap {
      multiTap.action()
      notifyWake()
      return true
    }
    return false
  }
}

// MARK: - Focus and Offscreen Scroll-Remount Reconciliation

extension CommitTableIndex {
  internal func capturePreCommitFocusSnapshot(
    hadScrollDirty: Bool,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) -> PreCommitFocusSnapshot? {
    if let existing = offscreenFocus, focusState.focusedNodeID == existing.nodeID {
      return PreCommitFocusSnapshot(
        nodeID: existing.nodeID,
        virtualScrollContainerID: existing.virtualScrollContainerID,
        focusTarget: existing.focusTarget,
        action: existing.action,
        statePath: existing.statePath,
        storeIDs: existing.storeIDs
      )
    }
    guard hadScrollDirty,
      let focused = focusState.focusedNodeID,
      let containerID = owningVirtualScrollContainer(
        for: focused, session: session, subtreeCache: subtreeCache
      )
    else { return nil }
    let rawID = NodeID(focused.rawValue)
    return PreCommitFocusSnapshot(
      nodeID: focused,
      virtualScrollContainerID: containerID,
      focusTarget: focusState.focus,
      action: actionsByNodeID[rawID],
      statePath: subtreeCache.textFieldStatePathsByNodeID[rawID],
      storeIDs: Set((focusRegistrationsByNodeID[rawID] ?? []).map(\.storeID))
    )
  }

  internal func resolveProtectedNodeIDForCommit(
    preCommitFocus: PreCommitFocusSnapshot?,
    liveNodeIDs: Set<NodeID>,
    protectedPathWasVisited: Bool,
    subtreeCache: SubtreeCacheStore
  ) -> NodeID? {
    guard let preCommitFocus else { return nil }
    if isVirtualScrollContainerLive(
      preCommitFocus.virtualScrollContainerID, liveNodeIDs: liveNodeIDs
    ) {
      return NodeID(preCommitFocus.nodeID.rawValue)
    }
    pruneOffscreenFocusResources(
      snapshot: preCommitFocus,
      liveNodeIDs: liveNodeIDs,
      protectedPathWasVisited: protectedPathWasVisited,
      subtreeCache: subtreeCache
    )
    return nil
  }

  internal func reconcileSemanticAndFocusAfterCommit(
    tableSummary: CommitTableSummary,
    loweredFocus: SemanticNodeID?,
    loweredPressed: NodeID?,
    liveNodeIDs: Set<NodeID>,
    preCommitFocus: PreCommitFocusSnapshot?,
    outgoingEdit: TextEditBinding?,
    protectedPathWasVisited: Bool,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    textSelection: TextSelectionCoordinator
  ) {
    let needsEagerFocusReconcile =
      tableSummary.hasFocusableOrModal
      || !orderedFocusRegistrations.isEmpty
      || !previousFocusStoresByID.isEmpty
      || focusState.focusedNodeID != nil
      || offscreenFocus != nil
      || !focusState.modalStack.isEmpty
      || !focusState.dismissedModalScopes.isEmpty
    if needsEagerFocusReconcile {
      let builtTree = buildSemanticTree(
        from: tableSummary.semanticSnapshot,
        session: session,
        subtreeCache: subtreeCache,
        focusedNodeID: focusState.focusedNodeID
      )
      _ = FocusStateMachine.step(
        state: &focusState, sequence: &focusSequence, event: .treeUpdated(builtTree)
      )
      let preservedOffscreen = preserveOffscreenFocusAfterCommit(
        snapshot: preCommitFocus, builtTree: builtTree, liveNodeIDs: liveNodeIDs,
        protectedPathWasVisited: protectedPathWasVisited, subtreeCache: subtreeCache
      )
      reconcileFocusBindingsAfterCommit(
        preservedStoreIDs: preservedOffscreen ? (offscreenFocus?.storeIDs ?? []) : [],
        subtreeCache: subtreeCache
      )
      if let preCommitFocus, offscreenFocus == nil,
        builtTree.node(for: preCommitFocus.nodeID) == nil
      {
        pruneOffscreenFocusResources(
          snapshot: preCommitFocus, liveNodeIDs: liveNodeIDs,
          protectedPathWasVisited: protectedPathWasVisited, subtreeCache: subtreeCache
        )
      }
      var syncedTree = builtTree
      syncedTree.focusedID = focusState.focusedNodeID
      storedSemanticTree = syncedTree
      pendingSemanticSnapshot = nil
      semanticTreeNeedsRebuild = false
    } else {
      offscreenFocus = nil
      focusState.tree = nil
      pendingSemanticSnapshot = tableSummary.semanticSnapshot
      semanticTreeNeedsRebuild = true
    }
    subtreeCache.previousFocusedNodeID = loweredFocus
    subtreeCache.previousPressedNodeID = loweredPressed
    let focusChanged = focusState.focusedNodeID != loweredFocus
    if focusChanged {
      textSelection.clearEditableDragIfFocusLost(focusedNodeID: focusState.focusedNodeID)
      subtreeCache.tracker.markRootDirty()
    }
    // A stable field ID can switch documents. Offscreen focus still owns its saved controller.
    if let loweredFocus, let outgoingEdit,
      focusChanged || textEditBinding(for: loweredFocus)?.controller !== outgoingEdit.controller
    {
      cancelOutgoingComposition(
        outgoingEdit, nodeID: NodeID(loweredFocus.rawValue), subtreeCache: subtreeCache
      )
    }
  }

  private func owningVirtualScrollContainer(
    for semanticID: SemanticNodeID,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) -> NodeID? {
    let tree = semanticTree(session: session, subtreeCache: subtreeCache)
    var cursor = tree.parent(of: semanticID)
    var steps = 0
    let limit = max(tree.nodes.count, 1)
    while let ancestor = cursor, steps < limit {
      let ancestorNodeID = NodeID(ancestor.rawValue)
      if actionsByNodeID[ancestorNodeID]?.onVirtualScroll != nil { return ancestorNodeID }
      cursor = tree.parent(of: ancestor)
      steps += 1
    }
    return nil
  }

  private func isVirtualScrollContainerLive(
    _ containerID: NodeID,
    liveNodeIDs: Set<NodeID>
  ) -> Bool {
    liveNodeIDs.contains(containerID) && actionsByNodeID[containerID]?.onVirtualScroll != nil
  }

  private func pruneOffscreenFocusResources(
    snapshot: PreCommitFocusSnapshot,
    liveNodeIDs: Set<NodeID>,
    protectedPathWasVisited: Bool,
    subtreeCache: SubtreeCacheStore
  ) {
    if let statePath = snapshot.statePath, !protectedPathWasVisited {
      subtreeCache.viewStateStore.removePath(statePath)
    }
    let rawID = NodeID(snapshot.nodeID.rawValue)
    if !liveNodeIDs.contains(rawID) {
      subtreeCache.textFieldStatePathsByNodeID.removeValue(forKey: rawID)
    }
  }

  private func preserveOffscreenFocusAfterCommit(
    snapshot: PreCommitFocusSnapshot?,
    builtTree: SemanticTree,
    liveNodeIDs: Set<NodeID>,
    protectedPathWasVisited: Bool,
    subtreeCache: SubtreeCacheStore
  ) -> Bool {
    guard let snapshot else {
      offscreenFocus = nil
      return false
    }
    if builtTree.node(for: snapshot.nodeID) != nil {
      offscreenFocus = nil
      return false
    }
    let containerAlive = isVirtualScrollContainerLive(
      snapshot.virtualScrollContainerID, liveNodeIDs: liveNodeIDs
    )
    guard focusState.activeScopeID == nil && containerAlive else {
      offscreenFocus = nil
      pruneOffscreenFocusResources(
        snapshot: snapshot, liveNodeIDs: liveNodeIDs,
        protectedPathWasVisited: protectedPathWasVisited, subtreeCache: subtreeCache
      )
      return false
    }
    focusState.focus = snapshot.focusTarget
    offscreenFocus = OffscreenFocusRecord(
      nodeID: snapshot.nodeID,
      virtualScrollContainerID: snapshot.virtualScrollContainerID,
      focusTarget: snapshot.focusTarget,
      statePath: snapshot.statePath,
      action: snapshot.action,
      storeIDs: snapshot.storeIDs
    )
    return true
  }

  private func reconcileFocusBindingsAfterCommit(
    preservedStoreIDs: Set<ObjectIdentifier>,
    subtreeCache: SubtreeCacheStore
  ) {
    var liveStoresByID: [ObjectIdentifier: any AnyFocusBindingStore] = [:]
    var processedPending: Set<ObjectIdentifier> = []
    for entry in orderedFocusRegistrations {
      let store = entry.registration.store
      let storeID = entry.registration.storeID
      liveStoresByID[storeID] = store
      store.attachDirtyTracker(subtreeCache.tracker)
      guard store.hasPendingProgrammaticWrite, processedPending.insert(storeID).inserted else {
        continue
      }
      applyPendingProgrammaticFocus(for: storeID)
      store.markProgrammaticWriteSynced()
    }
    if let existingOffscreen = offscreenFocus,
      focusState.focusedNodeID != existingOffscreen.nodeID
    {
      offscreenFocus = nil
    }
    let effectivePreserved: Set<ObjectIdentifier> = offscreenFocus != nil ? preservedStoreIDs : []
    syncFocusStoresFromHostFocus(preservedStoreIDs: effectivePreserved)

    for (priorID, priorStore) in previousFocusStoresByID where liveStoresByID[priorID] == nil {
      if effectivePreserved.contains(priorID) {
        liveStoresByID[priorID] = priorStore
        continue
      }
      priorStore.syncUnfocusedFromHost()
      priorStore.markProgrammaticWriteSynced()
    }
    previousFocusStoresByID = liveStoresByID
  }

  private func applyPendingProgrammaticFocus(for storeID: ObjectIdentifier) {
    if let match = orderedFocusRegistrations.first(where: {
      $0.registration.storeID == storeID && $0.registration.matchesCurrentProgrammaticValue()
    }) {
      _ = FocusStateMachine.step(
        state: &focusState, sequence: &focusSequence,
        event: .focus(SemanticNodeID(match.nodeID.rawValue))
      )
      return
    }
    if let focused = focusState.focusedNodeID {
      let matchesMounted =
        focusRegistrationsByNodeID[NodeID(focused.rawValue)]?.contains(
          where: { $0.storeID == storeID }
        ) ?? false
      let matchesOffscreen =
        offscreenFocus?.nodeID == focused && offscreenFocus?.storeIDs.contains(storeID) == true
      if matchesMounted || matchesOffscreen {
        _ = FocusStateMachine.step(state: &focusState, sequence: &focusSequence, event: .blur)
      }
    }
  }

  private func syncFocusStoresFromHostFocus(preservedStoreIDs: Set<ObjectIdentifier> = []) {
    let focusedNodeID = focusState.focusedNodeID.map { NodeID($0.rawValue) }
    var syncedStores: Set<ObjectIdentifier> = []
    for entry in orderedFocusRegistrations {
      let storeID = entry.registration.storeID
      guard syncedStores.insert(storeID).inserted, !preservedStoreIDs.contains(storeID) else {
        continue
      }
      if let focusedNodeID,
        let focusedRegs = focusRegistrationsByNodeID[focusedNodeID],
        let matched = focusedRegs.first(where: { $0.storeID == storeID })
      {
        matched.syncMatchedFromHost()
      } else {
        entry.registration.store.syncUnfocusedFromHost()
      }
    }
    for (storeID, store) in previousFocusStoresByID
    where !syncedStores.contains(storeID) && !preservedStoreIDs.contains(storeID) {
      store.syncUnfocusedFromHost()
    }
  }
}
