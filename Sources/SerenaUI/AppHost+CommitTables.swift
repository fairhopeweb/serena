import SerenaA11y
import SerenaCore
import SerenaLayout
import SerenaRuntime

internal struct PendingSemanticSnapshot {
  let rootID: SemanticNodeID
  let directSpecs: [SemanticNodeSpec]
  let cachedSubtreeTokens: [UInt64]
}

internal struct CommitTableSummary {
  let hasFocusableOrModal: Bool
  let semanticSnapshot: PendingSemanticSnapshot
}

extension SerenaAppHost {
  /// Single-pass table and interaction collection reusing precomputed `CachedSubtreeTables`
  /// on untouched `ObservedSubtree` boundaries and incrementally updating `cachedLiveNodeIDs`
  /// and `keyToNodeID` in O(dirty nodes + cached subtrees).
  internal func collectCommitTables(
    from rootNode: LoweredNode,
    matchedEntries: inout [(nodeID: NodeID, spec: MatchedGeometrySpec)]
  ) -> CommitTableSummary {
    actionsByNodeID.removeAll(keepingCapacity: true)
    focusRegistrationsByNodeID.removeAll(keepingCapacity: true)
    orderedFocusRegistrations.removeAll(keepingCapacity: true)
    lifecycleByNodeID.removeAll(keepingCapacity: true)
    orderedLifecycles.removeAll(keepingCapacity: true)
    geometryReaderReportsByNodeID.removeAll(keepingCapacity: true)
    orderedGeometryObservers.removeAll(keepingCapacity: true)
    orderedSelectableTextNodeIDs.removeAll(keepingCapacity: true)
    orderedWindowDragRegionNodeIDs.removeAll(keepingCapacity: true)
    nativeSurfaceState.resetForCommit()
    gestureHost.resetForCommit()
    subtreeCache.previouslyMountedNodeIDs = []

    var directLiveNodeIDs: [NodeID] = []
    var directKeys: [(key: String, nodeID: NodeID)] = []
    var directSemanticSpecs: [SemanticNodeSpec] = []
    var currentTokens: [UInt64] = []
    var currentTokenSet: Set<UInt64> = []
    var currentTablesByToken: [UInt64: PreviousSubtreeTableSummary] = [:]
    var treeHasFocusableOrModal = false

    var stack: [(node: LoweredNode, isMask: Bool)] = [(rootNode, false)]
    while let current = stack.popLast() {
      let node = current.node
      let token = node.subtreeCacheID
      if !current.isMask && token != 0, let tables = subtreeCache.tablesByToken[token] {
        if currentTokenSet.insert(token).inserted {
          currentTokens.append(token)
          currentTablesByToken[token] = tables.summary
        } else {
          hasDuplicateLiveNodeIDs = true
          hasDuplicateTableKeys = true
        }
        applyCachedSubtreeTables(tables, matchedEntries: &matchedEntries)
        if tables.hasFocusableOrModal {
          treeHasFocusableOrModal = true
        }
        continue
      }

      collectSingleNodeTables(
        node: node,
        isMask: current.isMask,
        directLiveNodeIDs: &directLiveNodeIDs,
        directKeys: &directKeys,
        directSemanticSpecs: &directSemanticSpecs,
        matchedEntries: &matchedEntries,
        treeHasFocusableOrModal: &treeHasFocusableOrModal
      )
      for maskNode in node.maskNodes.reversed() {
        stack.append((maskNode, true))
      }
      for child in node.children.reversed() {
        stack.append((child, current.isMask))
      }
    }

    reconcileIncrementalLiveIDsAndKeys(
      directLiveNodeIDs: directLiveNodeIDs,
      directKeys: directKeys,
      currentTokens: currentTokens,
      currentTokenSet: currentTokenSet,
      currentTablesByToken: currentTablesByToken
    )
    return CommitTableSummary(
      hasFocusableOrModal: treeHasFocusableOrModal,
      semanticSnapshot: PendingSemanticSnapshot(
        rootID: rootNode.semantic.id,
        directSpecs: directSemanticSpecs,
        cachedSubtreeTokens: currentTokens
      )
    )
  }

  private func collectSingleNodeTables(
    node: LoweredNode,
    isMask: Bool,
    directLiveNodeIDs: inout [NodeID],
    directKeys: inout [(key: String, nodeID: NodeID)],
    directSemanticSpecs: inout [SemanticNodeSpec],
    matchedEntries: inout [(nodeID: NodeID, spec: MatchedGeometrySpec)],
    treeHasFocusableOrModal: inout Bool
  ) {
    let id = node.descriptor.id
    directLiveNodeIDs.append(id)
    if !isMask {
      let sem = node.semantic
      directSemanticSpecs.append(sem)
      if sem.states.contains(.focusable) || sem.states.contains(.modal) {
        treeHasFocusableOrModal = true
      }
    }
    if let action = node.action {
      actionsByNodeID[id] = action
      if action.isTextSelectable && !action.disabled {
        orderedSelectableTextNodeIDs.append(id)
      }
      if action.isWindowDragRegion && !isMask && !node.semantic.states.contains(.hidden)
        && node.descriptor.style.display != .none && !node.descriptor.visual.isVisuallyHidden
      {
        orderedWindowDragRegionNodeIDs.append(id)
      }
      if !action.textLinkRanges.isEmpty && !action.disabled {
        treeHasFocusableOrModal = true
      }
      if let reorderItem = action.reorderItem {
        gestureHost.reorderItemsByContainerID[reorderItem.containerID, default: []].append(
          (nodeID: id, index: reorderItem.index)
        )
      }
      if !action.disabled, let shortcut = action.keyboardShortcut,
        let handler = action.onPress ?? CachedSubtreeTables.firstDescendantPressAction(in: node)
      {
        gestureHost.orderedKeyboardShortcuts.append((nodeID: id, shortcut: shortcut))
        gestureHost.shortcutActionByNodeID[id] = handler
      }
    }
    if let key = node.descriptor.key {
      directKeys.append((key: key, nodeID: id))
    }
    if let semKey = node.semantic.key {
      directKeys.append((key: semKey, nodeID: id))
    }
    if !node.focusRegistrations.isEmpty {
      focusRegistrationsByNodeID[id, default: []].append(contentsOf: node.focusRegistrations)
      for reg in node.focusRegistrations {
        orderedFocusRegistrations.append((nodeID: id, registration: reg))
      }
    }
    if let lifecycle = node.lifecycle {
      lifecycleByNodeID[id] = lifecycle
      orderedLifecycles.append((nodeID: id, spec: lifecycle))
    }
    if let report = node.geometryReaderReport {
      geometryReaderReportsByNodeID[id] = report
    }
    if !node.geometryChangeObservers.isEmpty {
      orderedGeometryObservers.append((nodeID: id, observers: node.geometryChangeObservers))
    }
    if let matched = node.matchedGeometry {
      matchedEntries.append((nodeID: id, spec: matched))
    }
    if let reorderContainer = node.reorderContainer {
      gestureHost.reorderContainersByID[reorderContainer.containerID] = reorderContainer
    }
    if let nativeSurface = node.nativeSurface, !isMask {
      nativeSurfaceState.mountedSurfaces.append(nativeSurface)
    }
  }

  private func applyCachedSubtreeTables(
    _ tables: CachedSubtreeTables,
    matchedEntries: inout [(nodeID: NodeID, spec: MatchedGeometrySpec)]
  ) {
    for entry in tables.actions {
      actionsByNodeID[entry.nodeID] = entry.action
    }
    if !tables.selectableTextNodeIDs.isEmpty {
      orderedSelectableTextNodeIDs.append(contentsOf: tables.selectableTextNodeIDs)
    }
    if !tables.windowDragRegionNodeIDs.isEmpty {
      orderedWindowDragRegionNodeIDs.append(contentsOf: tables.windowDragRegionNodeIDs)
    }
    for entry in tables.focusRegistrations {
      focusRegistrationsByNodeID[entry.nodeID, default: []].append(contentsOf: entry.registrations)
      for reg in entry.registrations {
        orderedFocusRegistrations.append((nodeID: entry.nodeID, registration: reg))
      }
    }
    for entry in tables.lifecycles {
      lifecycleByNodeID[entry.nodeID] = entry.spec
      orderedLifecycles.append((nodeID: entry.nodeID, spec: entry.spec))
    }
    for entry in tables.geometryReaderReports {
      geometryReaderReportsByNodeID[entry.nodeID] = entry.report
    }
    if !tables.geometryChangeObservers.isEmpty {
      orderedGeometryObservers.append(contentsOf: tables.geometryChangeObservers)
    }
    if !tables.matchedEntries.isEmpty { matchedEntries.append(contentsOf: tables.matchedEntries) }
    for entry in tables.reorderContainers {
      gestureHost.reorderContainersByID[entry.containerID] = entry.spec
    }
    for entry in tables.reorderItems {
      gestureHost.reorderItemsByContainerID[entry.containerID, default: []].append(
        (nodeID: entry.nodeID, index: entry.index)
      )
    }
    for entry in tables.keyboardShortcuts {
      gestureHost.orderedKeyboardShortcuts.append((nodeID: entry.nodeID, shortcut: entry.shortcut))
      gestureHost.shortcutActionByNodeID[entry.nodeID] = entry.handler
    }
    if !tables.nativeSurfaces.isEmpty {
      nativeSurfaceState.mountedSurfaces.append(contentsOf: tables.nativeSurfaces)
    }
  }
}

extension SerenaAppHost {
  internal func reconcileIncrementalLiveIDsAndKeys(
    directLiveNodeIDs: [NodeID],
    directKeys: [(key: String, nodeID: NodeID)],
    currentTokens: [UInt64],
    currentTokenSet: Set<UInt64>,
    currentTablesByToken: [UInt64: PreviousSubtreeTableSummary]
  ) {
    reconcileLiveIDs(
      directLiveNodeIDs: directLiveNodeIDs,
      currentTokens: currentTokens,
      currentTokenSet: currentTokenSet,
      currentTablesByToken: currentTablesByToken
    )
    reconcileKeys(
      directKeys: directKeys,
      currentTokens: currentTokens,
      currentTokenSet: currentTokenSet,
      currentTablesByToken: currentTablesByToken
    )
    previousTableTokens = currentTokens
    previousTableTokenSet = currentTokenSet
    previousDirectLiveNodeIDs = directLiveNodeIDs
    previousDirectKeys = directKeys.map(\.key)
    previousTablesByToken = currentTablesByToken
  }

  private func reconcileLiveIDs(
    directLiveNodeIDs: [NodeID],
    currentTokens: [UInt64],
    currentTokenSet: Set<UInt64>,
    currentTablesByToken: [UInt64: PreviousSubtreeTableSummary]
  ) {
    if !hasDuplicateLiveNodeIDs {
      for id in previousDirectLiveNodeIDs {
        cachedLiveNodeIDs.remove(id)
      }
      for oldToken in previousTableTokens where !currentTokenSet.contains(oldToken) {
        if let oldTables = previousTablesByToken[oldToken] {
          for id in oldTables.liveNodeIDs {
            cachedLiveNodeIDs.remove(id)
          }
        }
      }
      var collision = false
      for newToken in currentTokens where !previousTableTokenSet.contains(newToken) {
        if let tables = currentTablesByToken[newToken] {
          for id in tables.liveNodeIDs {
            if !cachedLiveNodeIDs.insert(id).inserted {
              collision = true
            }
          }
        }
      }
      for id in directLiveNodeIDs {
        if !cachedLiveNodeIDs.insert(id).inserted {
          collision = true
        }
      }
      if !collision {
        return
      }
      hasDuplicateLiveNodeIDs = true
    }

    cachedLiveNodeIDs.removeAll(keepingCapacity: true)
    var sawDuplicate = false
    for token in currentTokens {
      if let tables = currentTablesByToken[token] {
        for id in tables.liveNodeIDs {
          if !cachedLiveNodeIDs.insert(id).inserted { sawDuplicate = true }
        }
      }
    }
    for id in directLiveNodeIDs {
      if !cachedLiveNodeIDs.insert(id).inserted { sawDuplicate = true }
    }
    hasDuplicateLiveNodeIDs = sawDuplicate
  }

  private func reconcileKeys(
    directKeys: [(key: String, nodeID: NodeID)],
    currentTokens: [UInt64],
    currentTokenSet: Set<UInt64>,
    currentTablesByToken: [UInt64: PreviousSubtreeTableSummary]
  ) {
    if !hasDuplicateTableKeys {
      for key in previousDirectKeys {
        keyToNodeID.removeValue(forKey: key)
      }
      for oldToken in previousTableTokens where !currentTokenSet.contains(oldToken) {
        if let oldTables = previousTablesByToken[oldToken] {
          for entry in oldTables.keys {
            keyToNodeID.removeValue(forKey: entry.key)
          }
        }
      }
      var keyCollision = false
      for newToken in currentTokens where !previousTableTokenSet.contains(newToken) {
        if let tables = currentTablesByToken[newToken] {
          for entry in tables.keys {
            if let existing = keyToNodeID.updateValue(entry.nodeID, forKey: entry.key),
              existing != entry.nodeID
            {
              keyCollision = true
            }
          }
        }
      }
      for entry in directKeys {
        if let existing = keyToNodeID.updateValue(entry.nodeID, forKey: entry.key),
          existing != entry.nodeID
        {
          keyCollision = true
        }
      }
      if !keyCollision {
        return
      }
      hasDuplicateTableKeys = true
    }

    keyToNodeID.removeAll(keepingCapacity: true)
    var sawDuplicate = false
    for token in currentTokens {
      if let tables = currentTablesByToken[token] {
        for entry in tables.keys {
          if let existing = keyToNodeID.updateValue(entry.nodeID, forKey: entry.key),
            existing != entry.nodeID
          {
            sawDuplicate = true
          }
        }
      }
    }
    for entry in directKeys {
      if let existing = keyToNodeID.updateValue(entry.nodeID, forKey: entry.key),
        existing != entry.nodeID
      {
        sawDuplicate = true
      }
    }
    hasDuplicateTableKeys = sawDuplicate
  }

  // MARK: - Semantic Tree Materialization

  internal func reconcileSemanticAndFocusAfterCommit(
    tableSummary: CommitTableSummary,
    loweredFocus: SemanticNodeID?,
    loweredPressed: NodeID?,
    liveNodeIDs: Set<NodeID>,
    preCommitFocus: PreCommitFocusSnapshot? = nil,
    protectedPathWasVisited: Bool = false
  ) {
    let priorOffscreen = offscreenFocus
    let needsEagerFocusReconcile =
      tableSummary.hasFocusableOrModal
      || !orderedFocusRegistrations.isEmpty
      || !previousFocusStoresByID.isEmpty
      || focusState.focusedNodeID != nil
      || offscreenFocus != nil
      || !focusState.modalStack.isEmpty
      || !focusState.dismissedModalScopes.isEmpty
    if needsEagerFocusReconcile {
      let builtTree = buildSemanticTree(from: tableSummary.semanticSnapshot)
      _ = FocusStateMachine.step(
        state: &focusState,
        sequence: &focusSequence,
        event: .treeUpdated(builtTree)
      )
      let preservedOffscreen = preserveOffscreenFocusAfterCommit(
        snapshot: preCommitFocus,
        builtTree: builtTree,
        liveNodeIDs: liveNodeIDs,
        protectedPathWasVisited: protectedPathWasVisited
      )
      reconcileFocusBindingsAfterCommit(
        preservedStoreIDs: preservedOffscreen ? (offscreenFocus?.storeIDs ?? []) : []
      )
      if let preCommitFocus, offscreenFocus == nil,
        builtTree.node(for: preCommitFocus.nodeID) == nil
      {
        pruneOffscreenFocusResources(
          snapshot: preCommitFocus,
          liveNodeIDs: liveNodeIDs,
          protectedPathWasVisited: protectedPathWasVisited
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
    if focusState.focusedNodeID != loweredFocus {
      clearTextSelectionDragIfFocusLost()
      cancelActiveIMEIfNeeded(for: loweredFocus, offscreenFallback: priorOffscreen)
      subtreeCache.tracker.markRootDirty()
    }
  }

  internal func materializeSemanticTree() {
    guard semanticTreeNeedsRebuild else { return }
    semanticTreeNeedsRebuild = false
    guard let snapshot = pendingSemanticSnapshot else { return }
    let built = buildSemanticTree(from: snapshot)
    storedSemanticTree = built
    focusState.tree = built
    pendingSemanticSnapshot = nil
  }

  internal func buildSemanticTree(from snapshot: PendingSemanticSnapshot) -> SemanticTree {
    inlineLinkActionsBySemanticID.removeAll(keepingCapacity: true)
    var map: [SemanticNodeID: SemanticNode] = [:]
    map.reserveCapacity(cachedLiveNodeIDs.count)
    for spec in snapshot.directSpecs {
      appendSemanticNode(from: spec, into: &map)
    }
    for token in snapshot.cachedSubtreeTokens {
      if let tables = subtreeCache.tablesByToken[token] {
        tables.forEachNonMaskSemanticSpec { spec in
          appendSemanticNode(from: spec, into: &map)
        }
      }
    }
    return SemanticTree(
      rootID: snapshot.rootID,
      focusedID: focusState.focusedNodeID,
      nodes: map
    )
  }

  private func appendSemanticNode(
    from spec: SemanticNodeSpec,
    into map: inout [SemanticNodeID: SemanticNode]
  ) {
    let nodeID = NodeID(spec.id.rawValue)
    guard !session.isCustomChildHidden(nodeID) else {
      return
    }
    let bounds = session.lastLayoutRect(for: nodeID) ?? .zero
    let states = spec.states
    var childIDs = spec.childIDs.filter { !session.isCustomChildHidden(NodeID($0.rawValue)) }
    if spec.role != .link,
      let record = actionsByNodeID[nodeID],
      !record.disabled,
      !record.textLinkRanges.isEmpty
    {
      let text = session.committedText(for: nodeID) ?? ""
      let origin = session.textContentOrigin(for: nodeID) ?? SIMD2(bounds.x, bounds.y)
      for (idx, link) in record.textLinkRanges.enumerated() {
        let linkSemID = Self.inlineLinkSemanticID(parent: nodeID, index: idx)
        let rects = session.textSelectionRects(nodeID: nodeID, range: link.range)
        let linkBounds = Self.unionGlyphRects(rects, origin: origin, fallback: bounds)
        let linkLabel = Self.utf8Slice(of: text, range: link.range)
        map[linkSemID] = SemanticNode(
          id: linkSemID,
          key: nil,
          role: .link,
          label: linkLabel.isEmpty ? link.url : linkLabel,
          value: link.url,
          description: nil,
          bounds: linkBounds,
          states: [.focusable],
          supportedActions: [.press, .focus, .blur],
          liveRegion: .off,
          setIndex: nil,
          setSize: nil,
          textSelection: nil,
          provenance: spec.provenance,
          children: []
        )
        let url = link.url
        let onOpen = link.onOpen
        inlineLinkActionsBySemanticID[linkSemID] = { onOpen?(url) }
        childIDs.append(linkSemID)
      }
    }
    map[spec.id] = SemanticNode(
      id: spec.id,
      key: spec.key,
      role: spec.role,
      label: spec.label,
      value: spec.value,
      description: spec.description,
      bounds: bounds,
      states: states,
      supportedActions: spec.supportedActions,
      liveRegion: spec.liveRegion,
      setIndex: spec.setIndex,
      setSize: spec.setSize,
      textSelection: spec.textSelection,
      provenance: spec.provenance,
      children: childIDs
    )
  }

  private static func unionGlyphRects(
    _ rects: [LayoutRect],
    origin: SIMD2<Float>,
    fallback: LayoutRect
  ) -> LayoutRect {
    guard let first = rects.first else { return fallback }
    var minX = origin.x + first.x
    var minY = origin.y + first.y
    var maxX = minX + first.width
    var maxY = minY + first.height
    for rect in rects.dropFirst() {
      let rx = origin.x + rect.x
      let ry = origin.y + rect.y
      minX = min(minX, rx)
      minY = min(minY, ry)
      maxX = max(maxX, rx + rect.width)
      maxY = max(maxY, ry + rect.height)
    }
    return LayoutRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
  }
}
