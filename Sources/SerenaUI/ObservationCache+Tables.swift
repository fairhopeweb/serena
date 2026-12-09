import SerenaA11y
import SerenaCore
import SerenaLayout
import SerenaRuntime

/// Combined descriptor, semantic specification, and interactive actions for one lowered node.
internal struct LoweredNode {
  var descriptor: NodeDescriptor {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  var semantic: SemanticNodeSpec {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  var action: ActionRecord? {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  var explicitlyUnfocusable = false {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  var focusEffectDisabledOverride: Bool? = nil {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  var focusRegistrations: [FocusBindingRegistration] = [] {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  var lifecycle: NodeLifecycleSpec? {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  var geometryReaderReport: GeometryReaderReport? {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  var geometryChangeObservers: [GeometryChangeObserver] = [] {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  var selectionTag: AnyHashable?
  var extras: LoweredNodeExtras? {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  var children: [LoweredNode] {
    didSet { if subtreeCacheID != 0 { subtreeCacheID = 0 } }
  }
  /// Non-zero monotonic token stamped on untouched `ObservedSubtree` root nodes; automatically
  /// resets to `0` if any field on this `LoweredNode` is mutated after stamping.
  var subtreeCacheID: UInt64 = 0

  var maskNodes: [LoweredNode] {
    get { extras?.maskNodes ?? [] }
    set { ensureExtras().maskNodes = newValue }
  }

  var matchedGeometry: MatchedGeometrySpec? {
    get { extras?.matchedGeometry }
    set { ensureExtras().matchedGeometry = newValue }
  }

  var reorderContainer: ReorderContainerSpec? {
    get { extras?.reorderContainer }
    set { ensureExtras().reorderContainer = newValue }
  }

  var listRowStyle: ListRowStyleSpec? {
    get { extras?.listRowStyle }
    set { ensureExtras().listRowStyle = newValue }
  }

  internal mutating func ensureExtras() -> LoweredNodeExtras {
    if subtreeCacheID != 0 {
      subtreeCacheID = 0
    }
    if var existing = extras {
      if !isKnownUniquelyReferenced(&existing) {
        existing = existing.copy()
        extras = existing
      }
      return existing
    }
    let created = LoweredNodeExtras()
    extras = created
    return created
  }
}

/// Precomputed host lookup tables and semantic node specifications for one untouched
/// `ObservedSubtree` root `LoweredNode`, enabling O(1) commit-table reuse across cache hits.
internal struct CachedSubtreeTables {
  let liveNodeIDs: [NodeID]
  let actions: [(nodeID: NodeID, action: ActionRecord)]
  let keys: [(key: String, nodeID: NodeID)]
  let focusRegistrations: [(nodeID: NodeID, registrations: [FocusBindingRegistration])]
  let lifecycles: [(nodeID: NodeID, spec: NodeLifecycleSpec)]
  let geometryReaderReports: [(nodeID: NodeID, report: GeometryReaderReport)]
  let geometryChangeObservers: [(nodeID: NodeID, observers: [GeometryChangeObserver])]
  let matchedEntries: [(nodeID: NodeID, spec: MatchedGeometrySpec)]
  let reorderContainers: [(containerID: NodeID, spec: ReorderContainerSpec)]
  let reorderItems: [(containerID: NodeID, nodeID: NodeID, index: Int)]
  let keyboardShortcuts:
    [(nodeID: NodeID, shortcut: KeyboardShortcut, handler: @AppActor () -> Void)]
  let selectableTextNodeIDs: [NodeID]
  let windowDragRegionNodeIDs: [NodeID]
  let semanticSpecs: [SemanticNodeSpec]
  let hasFocusableOrModal: Bool

  @AppActor
  static func build(from rootNode: LoweredNode) -> Self {
    var acc = Builder()
    var stack: [(node: LoweredNode, isMask: Bool)] = [(rootNode, false)]
    while let current = stack.popLast() {
      acc.append(node: current.node, isMask: current.isMask)
      for maskNode in current.node.maskNodes.reversed() {
        stack.append((maskNode, true))
      }
      for child in current.node.children.reversed() {
        stack.append((child, current.isMask))
      }
    }
    return acc.finish()
  }

  @AppActor
  private struct Builder {
    var liveNodeIDs: [NodeID] = []
    var actions: [(nodeID: NodeID, action: ActionRecord)] = []
    var keys: [(key: String, nodeID: NodeID)] = []
    var focusRegistrations: [(nodeID: NodeID, registrations: [FocusBindingRegistration])] = []
    var lifecycles: [(nodeID: NodeID, spec: NodeLifecycleSpec)] = []
    var geometryReaderReports: [(nodeID: NodeID, report: GeometryReaderReport)] = []
    var geometryChangeObservers: [(nodeID: NodeID, observers: [GeometryChangeObserver])] = []
    var matchedEntries: [(nodeID: NodeID, spec: MatchedGeometrySpec)] = []
    var reorderContainers: [(containerID: NodeID, spec: ReorderContainerSpec)] = []
    var reorderItems: [(containerID: NodeID, nodeID: NodeID, index: Int)] = []
    var keyboardShortcuts:
      [(nodeID: NodeID, shortcut: KeyboardShortcut, handler: @AppActor () -> Void)] = []
    var selectableTextNodeIDs: [NodeID] = []
    var windowDragRegionNodeIDs: [NodeID] = []
    var semanticSpecs: [SemanticNodeSpec] = []
    var hasFocusableOrModal = false

    mutating func append(node: LoweredNode, isMask: Bool) {
      let id = node.descriptor.id
      liveNodeIDs.append(id)
      if !isMask {
        let sem = node.semantic
        semanticSpecs.append(sem)
        if sem.states.contains(.focusable) || sem.states.contains(.modal) {
          hasFocusableOrModal = true
        }
      }
      if let action = node.action {
        actions.append((nodeID: id, action: action))
        if action.isTextSelectable && !action.disabled {
          selectableTextNodeIDs.append(id)
        }
        if action.isWindowDragRegion && !isMask && !node.semantic.states.contains(.hidden)
          && node.descriptor.style.display != .none && !node.descriptor.visual.isVisuallyHidden
        {
          windowDragRegionNodeIDs.append(id)
        }
        if !action.textLinkRanges.isEmpty && !action.disabled {
          hasFocusableOrModal = true
        }
        if let reorderItem = action.reorderItem {
          reorderItems.append(
            (containerID: reorderItem.containerID, nodeID: id, index: reorderItem.index)
          )
        }
        if !action.disabled, let shortcut = action.keyboardShortcut,
          let handler = action.onPress ?? CachedSubtreeTables.firstDescendantPressAction(in: node)
        {
          keyboardShortcuts.append((nodeID: id, shortcut: shortcut, handler: handler))
        }
      }
      if let key = node.descriptor.key { keys.append((key: key, nodeID: id)) }
      if let semKey = node.semantic.key { keys.append((key: semKey, nodeID: id)) }
      if !node.focusRegistrations.isEmpty {
        focusRegistrations.append((nodeID: id, registrations: node.focusRegistrations))
      }
      if let lifecycle = node.lifecycle { lifecycles.append((nodeID: id, spec: lifecycle)) }
      if let report = node.geometryReaderReport {
        geometryReaderReports.append((nodeID: id, report: report))
      }
      if !node.geometryChangeObservers.isEmpty {
        geometryChangeObservers.append((nodeID: id, observers: node.geometryChangeObservers))
      }
      if let matched = node.matchedGeometry { matchedEntries.append((nodeID: id, spec: matched)) }
      if let reorderContainer = node.reorderContainer {
        reorderContainers.append(
          (containerID: reorderContainer.containerID, spec: reorderContainer)
        )
      }
    }

    func finish() -> CachedSubtreeTables {
      CachedSubtreeTables(
        liveNodeIDs: liveNodeIDs, actions: actions, keys: keys,
        focusRegistrations: focusRegistrations, lifecycles: lifecycles,
        geometryReaderReports: geometryReaderReports,
        geometryChangeObservers: geometryChangeObservers, matchedEntries: matchedEntries,
        reorderContainers: reorderContainers, reorderItems: reorderItems,
        keyboardShortcuts: keyboardShortcuts, selectableTextNodeIDs: selectableTextNodeIDs,
        windowDragRegionNodeIDs: windowDragRegionNodeIDs,
        semanticSpecs: semanticSpecs,
        hasFocusableOrModal: hasFocusableOrModal
      )
    }
  }

  @AppActor
  internal static func firstDescendantPressAction(
    in root: LoweredNode
  ) -> (@AppActor () -> Void)? {
    var stack = Array(root.children.reversed())
    while let node = stack.popLast() {
      if let onPress = node.action?.onPress, node.action?.disabled != true {
        return onPress
      }
      for child in node.children.reversed() {
        stack.append(child)
      }
    }
    return nil
  }
}

/// Cached evaluation result for one `ObservedSubtree` boundary.
internal struct CachedSubtreeEntry {
  var slotIndex: Int
  var debugID: String?
  var environmentDependencies: [EnvironmentDependency]
  var liveEnvironment: EnvironmentScopeLayer
  var nodes: [LoweredNode]
  var subtreeTokens: [UInt64]
  var childPaths: [StructuralPath]
  var containedStatePaths: [StructuralPath]
  var containedNodeIDs: Set<NodeID>
  var preferences: PreferenceValues
  var presentationOverlays: [PresentationOverlayEntry]
  var containedPreferenceObserverKeys: [PreferenceObserverKey]
  var activeKeyframes: [any KeyframeDriverHandle]
  var evaluationCount: Int
}

extension SubtreeCacheStore {
  internal func allocateSubtreeCacheToken() -> UInt64 {
    let token = nextSubtreeCacheToken
    nextSubtreeCacheToken &+= 1
    if nextSubtreeCacheToken == 0 {
      nextSubtreeCacheToken = 1
    }
    return token
  }

  internal func stampAndCacheSubtreeNodes(
    _ nodes: [LoweredNode]
  ) -> (nodes: [LoweredNode], tokens: [UInt64]) {
    var stamped = nodes
    var tokens: [UInt64] = []
    tokens.reserveCapacity(nodes.count)
    for idx in stamped.indices {
      let token = allocateSubtreeCacheToken()
      let tables = CachedSubtreeTables.build(from: stamped[idx])
      stamped[idx].descriptor.cacheToken = token
      stamped[idx].subtreeCacheID = token
      tablesByToken[token] = tables
      tokens.append(token)
    }
    return (stamped, tokens)
  }

  internal func releaseSubtreeTokens(_ tokens: [UInt64]) {
    for token in tokens {
      tablesByToken.removeValue(forKey: token)
    }
  }

  internal func storeEvaluatedSubtree(
    slotPath: StructuralPath,
    slotIndex: Int,
    debugID: String?,
    previousCount: Int,
    dependencies: [EnvironmentDependency],
    subtreeLayer: EnvironmentScopeLayer,
    loweredNodes: [LoweredNode],
    childPaths: [StructuralPath],
    statePaths: [StructuralPath],
    subtreePreferences: PreferenceValues,
    subtreeOverlays: [PresentationOverlayEntry],
    preferenceKeys: [PreferenceObserverKey],
    activeKeyframes: [any KeyframeDriverHandle]
  ) -> [LoweredNode] {
    var contained: Set<NodeID> = []
    for node in loweredNodes { LoweringSession.collectNodeIDs(node, into: &contained) }
    for overlay in subtreeOverlays {
      LoweringSession.collectNodeIDs(overlay.node, into: &contained)
    }
    if let previousEntry = entriesByPath[slotPath] {
      releaseSubtreeTokens(previousEntry.subtreeTokens)
    }
    let (stampedNodes, subtreeTokens) = stampAndCacheSubtreeNodes(loweredNodes)
    let nextCount = previousCount + 1
    totalSubtreeEvaluations += 1
    if let debugID { evaluationCountByDebugID[debugID] = nextCount }
    entriesByPath[slotPath] = CachedSubtreeEntry(
      slotIndex: slotIndex,
      debugID: debugID,
      environmentDependencies: dependencies,
      liveEnvironment: subtreeLayer,
      nodes: stampedNodes,
      subtreeTokens: subtreeTokens,
      childPaths: childPaths,
      containedStatePaths: statePaths,
      containedNodeIDs: contained,
      preferences: subtreePreferences,
      presentationOverlays: subtreeOverlays,
      containedPreferenceObserverKeys: preferenceKeys,
      activeKeyframes: activeKeyframes,
      evaluationCount: nextCount
    )
    return stampedNodes
  }
}
