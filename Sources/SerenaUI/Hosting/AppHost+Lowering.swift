import SerenaA11y
import SerenaCore
import SerenaLayout
import SerenaRuntime
import SerenaText

/// Ephemeral lowering state created for a single `@AppActor` commit or read-only inspection pass.
@AppActor
internal struct LoweringSession {
  internal var environment: EnvironmentValues
  internal var environmentLayer: EnvironmentScopeLayer
  internal let scale: Float
  internal let focusedNodeID: SemanticNodeID?
  internal let showsFocusRing: Bool
  internal let pressedNodeID: NodeID?
  internal let cache: SubtreeCacheStore
  internal let isCommit: Bool
  internal var isSnapshot = false
  internal let accessRecorder: EnvironmentAccessRecorder?
  internal var visualRectLookup: (@AppActor (NodeID) -> LayoutRect?)?
  internal func previousVisualRect(for id: NodeID) -> LayoutRect? {
    visualRectLookup?(id) ?? layoutRectLookup(id)
  }

  internal let layoutRectLookup: @AppActor (NodeID) -> LayoutRect?
  internal let activeSlotTransactions: [Int: AnimationTransaction]
  internal let currentTime: Double
  internal var activeTagCollector: PickerTagCollector? = nil
  internal var activeTabCollector: TabCollector? = nil
  internal var containerDepth = 0
  internal var parentStackAxis: Axis? = nil
  internal var enclosingStackAxis: Axis? = nil
  internal var consumedSafeAreaInsets = EdgeInsets.zero
  internal var activeCoordinateSpaces: [(space: CoordinateSpace, nodeID: NodeID)] = []
  internal var collectedCoordinateSpaces: [CoordinateSpace: NodeID] = [:]
  internal var activeScrollContainerStack: [(nodeID: NodeID, key: String?)] = []
  internal var activeReorderContainerStack: [NodeID] = []
  internal var activeSwipeCoordinatorStack: [SwipeContainerCoordinator] = []
  internal var claimedMatchedSourceKeys: Set<MatchedGeometryKey> = []
  internal var maskContainerSizeHint: SIMD2<Float>? = nil
  internal var activePinnedViews: PinnedScrollableViews? = nil
  internal var visitedSubtreePaths: Set<StructuralPath> = []
  internal var visitedStatePaths: Set<StructuralPath> = []
  internal var activeSubtreeSlotStack: [Int] = []
  private var transferringSubtree = false
  internal var collectedChildPathsStack: [[StructuralPath]] = []
  internal var collectedStatePathsStack: [[StructuralPath]] = []
  internal var builderInputs: [BuilderInput] = []
  internal var preferenceLayerCount = 0
  internal var preferenceGeometry: [NodeID: GeometryReaderReport] = [:]
  internal var measuredChanges: Set<NodeID> = []
  internal var evaluatedSlots: Set<Int> = []
  internal var retiringObservations: [LoweringObservation] = []
  internal var collectedPreferences = PreferenceValues()
  internal var collectedPreferenceObservers: [CollectedPreferenceObserver] = []
  internal var visitedPreferenceObserverKeys: Set<PreferenceObserverKey> = []
  internal var collectedMatchedSourceOwners:
    [MatchedGeometryKey: SubtreeRegistrations.MatchedSourceOwner] = [:]
  internal var collectedPresentationOverlays: [PresentationOverlayEntry] = []
  internal var collectedOpenURLHandlers: [CollectedOpenURLHandler] = []
  internal var collectedWakeHandlers: [SystemWakeHandler] = []
  internal var collectedPostCommitCallbacks: [@AppActor () -> Void] = []
  internal var effects = CommitEffects()
  internal var collectedActiveKeyframes: [any KeyframeDriverHandle] = []

  internal init(
    environment: EnvironmentValues,
    scale: Float = 1.0,
    focusedNodeID: SemanticNodeID?,
    showsFocusRing: Bool = true,
    pressedNodeID: NodeID? = nil,
    cache: SubtreeCacheStore,
    isCommit: Bool = true,
    accessRecorder: EnvironmentAccessRecorder? = nil,
    layoutRectLookup: @escaping @AppActor (NodeID) -> LayoutRect? = { _ in nil },
    activeSlotTransactions: [Int: AnimationTransaction] = [:],
    currentTime: Double = 0.0
  ) {
    self.environment = environment
    self.environmentLayer = EnvironmentScopeLayer(snapshot: environment)
    self.scale = (scale.isFinite && scale > 0) ? scale : 1.0
    self.focusedNodeID = focusedNodeID
    self.showsFocusRing = showsFocusRing
    self.pressedNodeID = pressedNodeID
    self.cache = cache
    self.isCommit = isCommit
    self.accessRecorder = accessRecorder
    self.layoutRectLookup = layoutRectLookup
    self.activeSlotTransactions = activeSlotTransactions
    self.currentTime = currentTime.isFinite ? currentTime : 0.0
  }

  internal var scrollHost: ScrollHostBucket {
    cache.scrollHost
  }

  internal mutating func withScopedEnvironment<T>(
    _ scopedEnv: EnvironmentValues,
    shadowedKeys: [EnvironmentKeyID],
    apply: @escaping @AppActor (inout EnvironmentValues) -> Void,
    body: (inout Self) -> T
  ) -> T {
    let previousEnv = environment
    let previousLayer = environmentLayer
    environment = scopedEnv
    environmentLayer = EnvironmentScopeLayer(parent: previousLayer, apply: apply)
    if shadowedKeys.contains(EnvironmentValues.appStorageProviderKeyID),
      let scopedProvider = scopedEnv.rawAppStorageProviderIfSet
    {
      cache.registerAppStorageProvider(scopedProvider)
    }
    accessRecorder?.pushShadowedKeys(shadowedKeys)
    defer {
      accessRecorder?.popShadowedKeys(shadowedKeys)
      environment = previousEnv
      environmentLayer = previousLayer
    }
    return EnvironmentValues.$current.withValue(scopedEnv) {
      body(&self)
    }
  }

  internal mutating func withContainerDepth<T>(_ body: (inout Self) -> T) -> T {
    containerDepth += 1
    defer { containerDepth -= 1 }
    return body(&self)
  }

  internal mutating func withParentStackAxis<T>(
    _ axis: Axis?,
    _ body: (inout Self) -> T
  ) -> T {
    let previous = parentStackAxis
    parentStackAxis = axis
    defer { parentStackAxis = previous }
    return body(&self)
  }

  internal var previouslyMountedNodeIDs: Set<NodeID> {
    cache.previouslyMountedNodeIDs
  }

  internal mutating func withCoordinateSpace<T>(
    _ space: CoordinateSpace,
    nodeID: NodeID,
    _ body: (inout Self) -> T
  ) -> T {
    activeCoordinateSpaces.append((space: space, nodeID: nodeID))
    collectedCoordinateSpaces[space] = nodeID
    defer { _ = activeCoordinateSpaces.popLast() }
    return body(&self)
  }

  internal mutating func withPinnedViews<T>(
    _ pinnedViews: PinnedScrollableViews?,
    _ body: (inout Self) -> T
  ) -> T {
    let previous = activePinnedViews
    activePinnedViews = pinnedViews
    defer { activePinnedViews = previous }
    return body(&self)
  }

  internal var currentScrollContainerID: NodeID? {
    activeScrollContainerStack.last?.nodeID
  }

  internal func scrollContainerNodeID(forKey key: String) -> NodeID? {
    activeScrollContainerStack.last(where: { $0.key == key })?.nodeID
  }

  internal func previousLayoutRect(for nodeID: NodeID) -> LayoutRect? {
    layoutRectLookup(nodeID)
  }
}

extension LoweringSession {
  internal func resolvePath(_ base: StructuralPath, key: String?) -> StructuralPath {
    if let key {
      return base.child(key: "id:\(key)")
    }
    return base
  }

  internal mutating func lowerView<V: View>(
    _ view: V,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    if let lowerable = view as? any ViewLowerable {
      return lowerable.lower(in: &self, path: path, overlayPatch: overlayPatch)
    }
    return lowerComposite(view, path: path, overlayPatch: overlayPatch)
  }

  // Keep the body and state binding temporaries out of recursive primitive lowering frames.
  private mutating func lowerComposite<V: View>(
    _ view: V,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let bodyPath = path.child(type: V.self)
    let statePath = resolvePath(bodyPath, key: overlayPatch?.id)
    bindCompositeState(of: view, at: statePath)
    return lowerView(view.body, path: bodyPath, overlayPatch: overlayPatch)
  }

  internal mutating func lowerObservedSubtree<Content: View>(
    slotPath: StructuralPath,
    debugID: String?,
    builder: @AppActor () -> Content
  ) -> [LoweredNode] {
    if isCommit {
      visitedSubtreePaths.insert(slotPath)
      if !collectedChildPathsStack.isEmpty {
        collectedChildPathsStack[collectedChildPathsStack.count - 1].append(slotPath)
      }
    }

    let existing = cache.entriesByPath[slotPath]
    let status =
      existing.map {
        cache.tracker.status(slot: $0.slotIndex, parent: activeSubtreeSlotStack.last)
      } ?? .dirty
    // A matched source carries its structural path across parents. Its descendants can still
    // have the same direct parent but need to bind to the receiving builder and its dependencies.
    let inheritedTransfer = transferringSubtree
    if status == .transferred { transferringSubtree = true }
    defer { transferringSubtree = inheritedTransfer }

    let result: (nodes: [LoweredNode], registrations: SubtreeRegistrations)
    if !transferringSubtree, status == .clean, let existing, canReuse(existing) {
      if isCommit {
        existing.liveEnvironment.rebind(to: environmentLayer)
        accessRecorder?.replay(existing.environmentDependencies)
        markVisitedTransitively(startingAt: existing)
      }
      result = (existing.nodes, existing.registrations)
    } else if isCommit {
      result = evaluateObservedSubtree(slotPath: slotPath, debugID: debugID, builder: builder)
    } else {
      if let existing { activeSubtreeSlotStack.append(existing.slotIndex) }
      defer { if existing != nil { _ = activeSubtreeSlotStack.popLast() } }
      result = captureRegistrations { session in
        EnvironmentValues.$current.withValue(session.environment) {
          session.lowerView(builder(), path: slotPath.child(0), overlayPatch: nil)
        }
      }
    }
    publish(result.registrations)
    // The cache retains transaction-free roots. A provisional layout can turn a fresh
    // evaluation into a cache hit during this very commit.
    if let existing, let tx = activeSlotTransactions[existing.slotIndex] {
      return stampSlotTransaction(tx, onto: result.nodes)
    }
    return result.nodes
  }

  private mutating func captureRegistrations(
    _ body: (inout Self) -> [LoweredNode]
  ) -> (nodes: [LoweredNode], registrations: SubtreeRegistrations) {
    var batch = SubtreeRegistrations()
    batch.exchange(with: &self)
    let nodes = body(&self)
    batch.exchange(with: &self)
    return (nodes, batch)
  }

  private mutating func evaluateObservedSubtree<Content: View>(
    slotPath: StructuralPath,
    debugID: String?,
    builder: @AppActor () -> Content
  ) -> (nodes: [LoweredNode], registrations: SubtreeRegistrations) {
    let parentSlot = activeSubtreeSlotStack.last
    let existing = cache.entriesByPath[slotPath]
    let tracker = cache.tracker
    let slotIndex = existing?.slotIndex ?? tracker.allocateSlot(parent: parentSlot)
    if let existing { retiringObservations.append(existing.observation) }
    let observation = LoweringObservation()
    let generation = tracker.beginTracking(slot: slotIndex, parent: parentSlot)
    let subtreeLayer = EnvironmentScopeLayer(bridging: environmentLayer)
    let previousLayer = environmentLayer
    environmentLayer = subtreeLayer
    activeSubtreeSlotStack.append(slotIndex)
    collectedChildPathsStack.append([])
    collectedStatePathsStack.append([])
    accessRecorder?.pushSubtree()

    let result = captureRegistrations { session in
      EnvironmentValues.$current.withValue(session.environment) {
        observation.track {
          session.lowerView(builder(), path: slotPath.child(0), overlayPatch: nil)
        } onChange: { [weak tracker] in
          tracker?.markDirty(slot: slotIndex, expectedGeneration: generation)
        }
      }
    }

    tracker.finishTracking(slot: slotIndex)
    let dependencies = accessRecorder?.popSubtree() ?? []
    let childPaths = collectedChildPathsStack.popLast() ?? []
    let statePaths = collectedStatePathsStack.popLast() ?? []
    if !collectedStatePathsStack.isEmpty && !statePaths.isEmpty {
      collectedStatePathsStack[collectedStatePathsStack.count - 1].append(contentsOf: statePaths)
    }
    _ = activeSubtreeSlotStack.popLast()
    environmentLayer = previousLayer

    let stampedNodes = cache.storeEvaluatedSubtree(
      slotPath: slotPath, slotIndex: slotIndex, observation: observation, debugID: debugID,
      countEvaluation: evaluatedSlots.insert(slotIndex).inserted, inputs: builderInputs,
      dependencies: dependencies,
      subtreeLayer: subtreeLayer, loweredNodes: result.nodes, childPaths: childPaths,
      statePaths: statePaths, registrations: result.registrations
    )
    return (stampedNodes, result.registrations)
  }

  private func stampSlotTransaction(
    _ tx: AnimationTransaction,
    onto nodes: [LoweredNode]
  ) -> [LoweredNode] {
    var stamped = nodes
    for idx in stamped.indices {
      AnimationTransactionApplier.stamp(
        tx,
        reducedMotion: environment.reducedMotion,
        onto: &stamped[idx]
      )
    }
    return stamped
  }

  private func canReuse(_ entry: CachedSubtreeEntry) -> Bool {
    guard builderInputs == entry.inputs,
      measuredChanges.isDisjoint(with: entry.containedNodeIDs),
      matchesSourceOwnership(entry.registrations)
    else { return false }
    for dependency in entry.environmentDependencies {
      if !dependency.matches(environment) {
        return false
      }
    }
    if cache.previousFocusedNodeID != focusedNodeID {
      if let prev = cache.previousFocusedNodeID,
        entry.containedNodeIDs.contains(NodeID(prev.rawValue))
      {
        return false
      }
      if let curr = focusedNodeID,
        entry.containedNodeIDs.contains(NodeID(curr.rawValue))
      {
        return false
      }
    }
    if cache.previousPressedNodeID != pressedNodeID {
      if let prev = cache.previousPressedNodeID, entry.containedNodeIDs.contains(prev) {
        return false
      }
      if let curr = pressedNodeID, entry.containedNodeIDs.contains(curr) {
        return false
      }
    }
    return true
  }

  /// Transitively marks every cached descendant subtree and state path visited directly via
  /// stored `childPaths` in O(subtree children) time without dictionary scans.
  private mutating func markVisitedTransitively(startingAt entry: CachedSubtreeEntry) {
    recordRetainedStatePaths(entry.containedStatePaths)
    guard !entry.childPaths.isEmpty else { return }
    var stack = entry.childPaths
    while let childPath = stack.popLast() {
      guard visitedSubtreePaths.insert(childPath).inserted else { continue }
      if let childEntry = cache.entriesByPath[childPath] {
        if !childEntry.childPaths.isEmpty {
          stack.append(contentsOf: childEntry.childPaths)
        }
      }
    }
  }

  private mutating func recordRetainedStatePaths(_ paths: [StructuralPath]) {
    guard !paths.isEmpty else { return }
    for statePath in paths {
      visitedStatePaths.insert(statePath)
    }
    if !collectedStatePathsStack.isEmpty {
      collectedStatePathsStack[collectedStatePathsStack.count - 1].append(contentsOf: paths)
    }
  }

  internal mutating func retainTextFieldController(
    at statePath: StructuralPath,
    externalText: String,
    nodeID: NodeID? = nil
  ) -> TextFieldController {
    if !isCommit {
      if let existing = cache.viewStateStore.existingEntry(
        as: TextFieldController.self,
        at: statePath,
        slot: 0
      ), existing.edit.committedText.utf8.elementsEqual(externalText.utf8) {
        return existing
      }
      return TextFieldController(text: externalText)
    }
    visitedStatePaths.insert(statePath)
    if let nodeID {
      cache.textFieldStatePathsByNodeID[nodeID] = statePath
    }
    if !collectedStatePathsStack.isEmpty {
      collectedStatePathsStack[collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = cache.viewStateStore.existingEntry(
      as: TextFieldController.self,
      at: statePath,
      slot: 0
    ) {
      existing.syncExternalTextSilently(externalText)
      return existing
    }
    let created = TextFieldController(text: externalText)
    cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }
}

extension LoweringSession {
  internal func makeLeafNode(
    path: StructuralPath,
    patch: StylePatch,
    text: (String, TextStyle)?,
    textSpans: [TextSpan] = [],
    provenance: SourceProvenance
  ) -> LoweredNode {
    makeContainerNode(
      path: path,
      patch: patch,
      text: text,
      textSpans: textSpans,
      provenance: provenance,
      children: []
    )
  }

  internal func makeContainerNode(
    path: StructuralPath,
    patch: StylePatch,
    text: (String, TextStyle)? = nil,
    textSpans: [TextSpan] = [],
    customLayout: CustomLayoutBox? = nil,
    provenance: SourceProvenance,
    children: [LoweredNode]
  ) -> LoweredNode {
    let nodeID = path.nodeID
    let role = Self.resolveRole(for: patch)
    let descriptor = Self.makeDescriptor(
      nodeID: nodeID,
      role: role,
      patch: patch,
      layoutDirection: environment.layoutDirection,
      text: text,
      textSpans: textSpans,
      customLayout: customLayout,
      provenance: provenance,
      children: children
    )
    let effectivePatch = applyEnvironmentDisabled(to: patch, role: role)
    let (states, actions) = Self.resolveSemantics(patch: effectivePatch, role: role)
    let effectiveLiveRegion: LiveRegionPoliteness =
      (effectivePatch.liveRegion == .off
        && effectivePatch.accessibilityTraits.contains(.updatesFrequently))
      ? .polite
      : effectivePatch.liveRegion
    let semantic = SemanticNodeSpec(
      id: SemanticNodeID(nodeID.rawValue),
      key: patch.accessibilityIdentifier ?? patch.id,
      role: role,
      label: effectivePatch.label,
      value: effectivePatch.value,
      description: effectivePatch.accessibilityDescription,
      states: states,
      supportedActions: actions,
      liveRegion: effectiveLiveRegion,
      setIndex: effectivePatch.setIndex,
      setSize: effectivePatch.setSize,
      textSelection: effectivePatch.textSelection,
      provenance: provenance,
      childIDs: children.map { $0.semantic.id }
    )
    let actionRecord = makeActionRecord(
      nodeID: nodeID,
      patch: effectivePatch,
      layer: environmentLayer
    )
    let explicitlyUnfocusable =
      effectivePatch.assigned.contains(.focusable) && effectivePatch.focusable == false

    var node = LoweredNode(
      descriptor: descriptor,
      semantic: semantic,
      action: actionRecord,
      explicitlyUnfocusable: explicitlyUnfocusable,
      focusEffectDisabledOverride: effectivePatch.assigned.contains(.focusEffectDisabled)
        ? effectivePatch.focusEffectDisabled
        : nil,
      children: children
    )
    if let priority = effectivePatch.layoutPriority, priority.isFinite {
      node.layoutPriority = Double(priority)
    }
    applyDefaultFocusRing(to: &node)
    return node
  }

  private static func resolveRole(for patch: StylePatch) -> SemanticRole {
    if patch.assigned.contains(.role), let explicitRole = patch.role {
      return explicitRole
    }
    if let traitRole = patch.accessibilityTraits.semanticRole {
      return traitRole
    }
    return patch.role ?? .generic
  }
}
