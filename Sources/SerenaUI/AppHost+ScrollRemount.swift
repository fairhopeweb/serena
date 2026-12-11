import SerenaA11y
public import SerenaCore
import SerenaEdit
import SerenaHost
public import SerenaLayout
public import SerenaMotion
public import SerenaRuntime

/// Task-local scope tagging `@Observable` mutations that originate strictly from scroll-offset
/// changes (`ListController`, `ScrollPosition`, virtual scroll sync) so `SubtreeDirtyTracker`
/// distinguishes scroll-only `.remount` commits from external state mutations.
internal enum ScrollDirtyScope {
  @TaskLocal internal static var isActive: Bool = false
}

/// Preserved focus and text-editing state for a focused control temporarily scrolled offscreen
/// inside a mounted virtualized `List` / `ScrollView` container.
internal struct OffscreenFocusRecord {
  let nodeID: SemanticNodeID
  let virtualScrollContainerID: NodeID
  let focusTarget: FocusTargetState
  let statePath: StructuralPath?
  let action: ActionRecord?
  let storeIDs: Set<ObjectIdentifier>
}

/// Snapshot of focused virtualized-scroll control state captured before a commit rebuilds tables.
internal struct PreCommitFocusSnapshot {
  let nodeID: SemanticNodeID
  let virtualScrollContainerID: NodeID
  let focusTarget: FocusTargetState
  let action: ActionRecord?
  let statePath: StructuralPath?
  let storeIDs: Set<ObjectIdentifier>
}

extension SerenaAppHost {
  internal var effectiveFocusedNodeID: SemanticNodeID? {
    focusState.focusedNodeID ?? offscreenFocus?.nodeID
  }

  internal func clearOffscreenFocusState() {
    offscreenFocus = nil
  }

  internal func owningVirtualScrollContainer(for semanticID: SemanticNodeID) -> NodeID? {
    if semanticTreeNeedsRebuild {
      materializeSemanticTree()
    }
    var cursor = semanticTree.parent(of: semanticID)
    var steps = 0
    let limit = max(semanticTree.nodes.count, 1)
    while let ancestor = cursor, steps < limit {
      let ancestorNodeID = NodeID(ancestor.rawValue)
      if actionsByNodeID[ancestorNodeID]?.onVirtualScroll != nil {
        return ancestorNodeID
      }
      cursor = semanticTree.parent(of: ancestor)
      steps += 1
    }
    return nil
  }

  internal func capturePreCommitFocusSnapshot(hadScrollDirty: Bool) -> PreCommitFocusSnapshot? {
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
      let containerID = owningVirtualScrollContainer(for: focused)
    else {
      return nil
    }
    let rawID = NodeID(focused.rawValue)
    let action = actionsByNodeID[rawID]
    let statePath = subtreeCache.textFieldStatePathsByNodeID[rawID]
    let storeIDs = Set((focusRegistrationsByNodeID[rawID] ?? []).map(\.storeID))
    return PreCommitFocusSnapshot(
      nodeID: focused,
      virtualScrollContainerID: containerID,
      focusTarget: focusState.focus,
      action: action,
      statePath: statePath,
      storeIDs: storeIDs
    )
  }

  internal func isVirtualScrollContainerLive(
    _ containerID: NodeID,
    liveNodeIDs: Set<NodeID>
  ) -> Bool {
    liveNodeIDs.contains(containerID) && actionsByNodeID[containerID]?.onVirtualScroll != nil
  }

  internal func resolveProtectedNodeIDForCommit(
    preCommitFocus: PreCommitFocusSnapshot?,
    liveNodeIDs: Set<NodeID>,
    protectedPathWasVisited: Bool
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
      protectedPathWasVisited: protectedPathWasVisited
    )
    return nil
  }

  internal func pruneOffscreenFocusResources(
    snapshot: PreCommitFocusSnapshot,
    liveNodeIDs: Set<NodeID>,
    protectedPathWasVisited: Bool
  ) {
    if let statePath = snapshot.statePath, !protectedPathWasVisited {
      subtreeCache.viewStateStore.removePath(statePath)
    }
    let rawID = NodeID(snapshot.nodeID.rawValue)
    if !liveNodeIDs.contains(rawID) {
      subtreeCache.retainedTextEdits.removeValue(forKey: rawID)
      subtreeCache.textFieldStatePathsByNodeID.removeValue(forKey: rawID)
    }
  }

  internal func preserveOffscreenFocusAfterCommit(
    snapshot: PreCommitFocusSnapshot?,
    builtTree: SemanticTree,
    liveNodeIDs: Set<NodeID>,
    protectedPathWasVisited: Bool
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
        snapshot: snapshot,
        liveNodeIDs: liveNodeIDs,
        protectedPathWasVisited: protectedPathWasVisited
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

  internal func routeOffscreenFocusedKeyIfNeeded(
    _ key: KeyEvent,
    focusedSemID: SemanticNodeID,
    at timestamp: Double
  ) -> Bool {
    guard let preserved = offscreenFocus,
      preserved.nodeID == focusedSemID,
      focusState.activeScopeID == nil
    else {
      return false
    }
    if let fieldBinding = preserved.action?.textFieldBinding {
      routeTextFieldKey(
        key,
        fieldBinding: fieldBinding,
        nodeID: NodeID(focusedSemID.rawValue),
        at: timestamp
      )
      return true
    }
    if key.code == .escape {
      if dispatchEscapeToActivePresentation() { return true }
      stepFocus(.blur)
      return true
    }
    return false
  }

  internal func routeOffscreenFocusedIMEIfNeeded(
    _ ime: IMEHostEvent,
    focusedSemID: SemanticNodeID,
    at timestamp: Double
  ) -> Bool {
    guard let preserved = offscreenFocus,
      preserved.nodeID == focusedSemID,
      focusState.activeScopeID == nil,
      let binding = preserved.action?.textEditBinding
    else {
      return false
    }
    let duration = Duration.seconds(timestamp)
    let notify: Bool
    switch ime {
    case .preedit, .cancel:
      notify = false
    case .commit:
      notify = true
    }
    mutateTextEdit(
      binding: binding, nodeID: NodeID(focusedSemID.rawValue), notifyOnChange: notify
    ) { edit in
      switch ime {
      case .preedit(let text, let range):
        _ = edit.setMarkedText(text, selectedRange: range)
      case .commit(let text):
        _ = edit.commitComposition(text, timestamp: duration)
      case .cancel:
        _ = edit.cancelComposition()
      }
    }
    return true
  }
}

// MARK: - Inspection & Agent APIs

extension SerenaAppHost {
  public func semanticTreeJSON(
    includeProvenance: Bool = true,
    includeBounds: Bool = true
  ) -> String {
    SemanticTreeJSON.encode(
      semanticTree,
      includeProvenance: includeProvenance,
      includeBounds: includeBounds
    )
  }

  public func pick(at point: SIMD2<Float>) async -> PickResult {
    await session.pipeline.pick(at: point)
  }

  public func explainLayout(key: String) -> LayoutExplanation? {
    guard let nodeID = keyToNodeID[key] else {
      return nil
    }
    return session.explainLayout(for: nodeID)
  }

  public func explainLayout(nodeID: NodeID) -> LayoutExplanation? {
    session.explainLayout(for: nodeID)
  }

  public func capturePNG() async throws -> [UInt8] {
    try await session.pipeline.capturePNG()
  }

  public func exportTraceJSONL() async -> String {
    await session.pipeline.exportTraceJSONL()
  }

  public func nodeID(forKey key: String) -> NodeID? {
    keyToNodeID[key]
  }

  public func layoutRect(forKey key: String) -> LayoutRect? {
    guard let id = keyToNodeID[key] else { return nil }
    return session.lastLayoutRect(for: id)
  }

  public func layoutRect(for nodeID: NodeID) -> LayoutRect? {
    session.lastLayoutRect(for: nodeID)
  }

  public func presentedNode(forKey key: String) async -> PresentedNode? {
    guard let id = keyToNodeID[key] else { return nil }
    return await session.pipeline.presentedNode(for: id)
  }
}

extension SubtreeCacheStore {
  internal func pruneUnvisited(keeping visitedPaths: Set<StructuralPath>) {
    let stalePaths = entriesByPath.keys.filter { !visitedPaths.contains($0) }
    for path in stalePaths {
      if let removed = entriesByPath.removeValue(forKey: path) {
        releaseSubtreeTokens(removed.subtreeTokens)
        tracker.retireSlot(removed.slotIndex)
      }
    }
  }

  internal func pruneRetainedTextEdits(keeping liveNodeIDs: Set<NodeID>) {
    if !retainedTextEdits.isEmpty {
      let stale = retainedTextEdits.keys.filter { !liveNodeIDs.contains($0) }
      for id in stale {
        retainedTextEdits.removeValue(forKey: id)
      }
    }
    if !textFieldStatePathsByNodeID.isEmpty {
      let stalePaths = textFieldStatePathsByNodeID.keys.filter { !liveNodeIDs.contains($0) }
      for id in stalePaths {
        textFieldStatePathsByNodeID.removeValue(forKey: id)
      }
    }
  }

  internal func retainedPickerMenuState(
    for nodeID: NodeID,
    createIfMissing: Bool = true
  ) -> PickerMenuState {
    if let existing = retainedPickerMenuStates[nodeID] {
      return existing
    }
    let created = PickerMenuState()
    if createIfMissing {
      retainedPickerMenuStates[nodeID] = created
    }
    return created
  }

  internal func pruneRetainedPickerMenuStates(keeping liveNodeIDs: Set<NodeID>) {
    guard !retainedPickerMenuStates.isEmpty else { return }
    let stale = retainedPickerMenuStates.keys.filter { !liveNodeIDs.contains($0) }
    for id in stale {
      retainedPickerMenuStates.removeValue(forKey: id)
    }
  }
}
