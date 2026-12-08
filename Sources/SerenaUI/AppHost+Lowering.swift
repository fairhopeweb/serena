import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaLayout
import SerenaRuntime
import SerenaText

/// Ephemeral lowering state created for a single `@AppActor` commit or read-only inspection pass.
@AppActor
internal struct LoweringSession {
  internal var environment: EnvironmentValues
  internal var environmentLayer: EnvironmentScopeLayer
  internal let focusedNodeID: SemanticNodeID?
  internal let cache: SubtreeCacheStore
  internal let isCommit: Bool
  internal let accessRecorder: EnvironmentAccessRecorder?
  internal let layoutRectLookup: @AppActor (NodeID) -> LayoutRect?
  internal var containerDepth = 0
  internal var activeScrollContainerStack: [(nodeID: NodeID, key: String?)] = []
  internal var visitedSubtreePaths: Set<StructuralPath> = []
  internal var visitedStatePaths: Set<StructuralPath> = []
  internal var activeSubtreeSlotStack: [Int] = []
  internal var collectedChildPathsStack: [[StructuralPath]] = []
  internal var collectedStatePathsStack: [[StructuralPath]] = []

  internal init(
    environment: EnvironmentValues,
    focusedNodeID: SemanticNodeID?,
    cache: SubtreeCacheStore,
    isCommit: Bool = true,
    accessRecorder: EnvironmentAccessRecorder? = nil,
    layoutRectLookup: @escaping @AppActor (NodeID) -> LayoutRect? = { _ in nil }
  ) {
    self.environment = environment
    self.environmentLayer = EnvironmentScopeLayer(snapshot: environment)
    self.focusedNodeID = focusedNodeID
    self.cache = cache
    self.isCommit = isCommit
    self.accessRecorder = accessRecorder
    self.layoutRectLookup = layoutRectLookup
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
    if !isCommit {
      if let existing = cache.entriesByPath[slotPath], canReuse(existing) {
        return existing.nodes
      }
      return EnvironmentValues.$current.withValue(environment) {
        let built = builder()
        return lowerView(built, path: slotPath.child(0), overlayPatch: nil)
      }
    }

    visitedSubtreePaths.insert(slotPath)
    if !collectedChildPathsStack.isEmpty {
      collectedChildPathsStack[collectedChildPathsStack.count - 1].append(slotPath)
    }
    if let existing = cache.entriesByPath[slotPath], canReuse(existing) {
      existing.liveEnvironment.rebind(to: environmentLayer)
      accessRecorder?.replay(existing.environmentDependencies)
      markVisitedTransitively(startingAt: existing)
      return existing.nodes
    }
    return evaluateObservedSubtree(slotPath: slotPath, debugID: debugID, builder: builder)
  }

  private mutating func evaluateObservedSubtree<Content: View>(
    slotPath: StructuralPath,
    debugID: String?,
    builder: @AppActor () -> Content
  ) -> [LoweredNode] {
    let parentSlot = activeSubtreeSlotStack.last
    let slotIndex: Int
    let previousCount: Int
    if let existing = cache.entriesByPath[slotPath] {
      slotIndex = existing.slotIndex
      previousCount = existing.evaluationCount
    } else {
      slotIndex = cache.tracker.allocateSlot(parent: parentSlot)
      previousCount = 0
    }

    let generation = cache.tracker.beginTracking(slot: slotIndex, parent: parentSlot)
    let tracker = cache.tracker
    let subtreeLayer = EnvironmentScopeLayer(bridging: environmentLayer)
    let previousLayer = environmentLayer
    environmentLayer = subtreeLayer
    activeSubtreeSlotStack.append(slotIndex)
    collectedChildPathsStack.append([])
    collectedStatePathsStack.append([])
    accessRecorder?.pushSubtree()

    let loweredNodes = EnvironmentValues.$current.withValue(environment) {
      withObservationTracking(options: .didSet) {
        let built = builder()
        return lowerView(built, path: slotPath.child(0), overlayPatch: nil)
      } onChange: { [weak tracker] _ in
        tracker?.markDirty(slot: slotIndex, expectedGeneration: generation)
      }
    }

    let dependencies = accessRecorder?.popSubtree() ?? []
    let childPaths = collectedChildPathsStack.popLast() ?? []
    let statePaths = collectedStatePathsStack.popLast() ?? []
    _ = activeSubtreeSlotStack.popLast()
    environmentLayer = previousLayer

    var contained: Set<NodeID> = []
    for node in loweredNodes { Self.collectNodeIDs(node, into: &contained) }
    let nextCount = previousCount + 1
    cache.totalSubtreeEvaluations += 1
    if let debugID { cache.evaluationCountByDebugID[debugID] = nextCount }
    cache.entriesByPath[slotPath] = CachedSubtreeEntry(
      slotIndex: slotIndex,
      debugID: debugID,
      environmentDependencies: dependencies,
      liveEnvironment: subtreeLayer,
      nodes: loweredNodes,
      childPaths: childPaths,
      containedStatePaths: statePaths,
      containedNodeIDs: contained,
      evaluationCount: nextCount
    )
    return loweredNodes
  }

  private func canReuse(_ entry: CachedSubtreeEntry) -> Bool {
    guard !cache.tracker.isDirty(slot: entry.slotIndex) else {
      return false
    }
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
    return true
  }

  /// Transitively marks every cached descendant subtree and state path visited directly via
  /// stored `childPaths` in O(subtree children) time without dictionary scans.
  private mutating func markVisitedTransitively(startingAt entry: CachedSubtreeEntry) {
    for statePath in entry.containedStatePaths {
      visitedStatePaths.insert(statePath)
    }
    guard !entry.childPaths.isEmpty else { return }
    var stack = entry.childPaths
    while let childPath = stack.popLast() {
      guard visitedSubtreePaths.insert(childPath).inserted else { continue }
      if let childEntry = cache.entriesByPath[childPath] {
        for statePath in childEntry.containedStatePaths {
          visitedStatePaths.insert(statePath)
        }
        if !childEntry.childPaths.isEmpty {
          stack.append(contentsOf: childEntry.childPaths)
        }
      }
    }
  }

  internal mutating func syncRetainedTextEdit(
    for nodeID: NodeID,
    externalText: String
  ) -> TextEdit {
    if !isCommit {
      if let existing = cache.retainedTextEdits[nodeID], existing.text == externalText {
        return existing
      }
      return TextEdit(text: externalText)
    }
    if var existing = cache.retainedTextEdits[nodeID] {
      if existing.text != externalText {
        existing = TextEdit(text: externalText)
        cache.retainedTextEdits[nodeID] = existing
      }
      return existing
    }
    let created = TextEdit(text: externalText)
    cache.retainedTextEdits[nodeID] = created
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
    provenance: SourceProvenance,
    children: [LoweredNode]
  ) -> LoweredNode {
    let nodeID = path.nodeID
    let role = patch.role ?? .generic
    var style = patch.layout
    if patch.hidden {
      style.display = .none
    }

    let descriptor = NodeDescriptor(
      id: nodeID,
      key: patch.id,
      role: role.jsonName,
      label: patch.label,
      style: style,
      visual: patch.visual,
      text: text,
      textSpans: textSpans,
      motion: patch.motion,
      transition: patch.transition,
      scrollEnabled: patch.scrollEnabled,
      scrollAxisLock: patch.scrollAxisLock,
      gridColumns: patch.gridColumns,
      gridRows: patch.gridRows,
      provenance: provenance,
      children: children.map(\.descriptor)
    )

    let effectivePatch = applyEnvironmentDisabled(to: patch, role: role)
    let (states, actions) = Self.resolveSemantics(patch: effectivePatch, role: role)
    let semantic = SemanticNodeSpec(
      id: SemanticNodeID(nodeID.rawValue),
      key: effectivePatch.id,
      role: role,
      label: effectivePatch.label,
      value: effectivePatch.value,
      description: effectivePatch.accessibilityDescription,
      states: states,
      supportedActions: actions,
      liveRegion: effectivePatch.liveRegion,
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

    return LoweredNode(
      descriptor: descriptor,
      semantic: semantic,
      action: actionRecord,
      explicitlyUnfocusable: explicitlyUnfocusable,
      children: children
    )
  }

  private func applyEnvironmentDisabled(
    to patch: StylePatch,
    role: SemanticRole
  ) -> StylePatch {
    let isInteractiveNode =
      patch.onPress != nil || patch.onHover != nil || patch.onTextChange != nil
      || patch.onPointer != nil || patch.onKeyDown != nil || patch.onIncrement != nil
      || patch.onDecrement != nil || patch.focusable == true || role == .button
      || role == .switchControl || role == .textField || role == .multilineTextField
      || role == .slider || role == .checkbox || role == .radio || role == .link
    guard isInteractiveNode, !environment.isEnabled else {
      return patch
    }
    var updated = patch
    updated.disabled = true
    return updated
  }

  private func makeActionRecord(
    nodeID: NodeID,
    patch: StylePatch,
    layer: EnvironmentScopeLayer
  ) -> ActionRecord? {
    guard
      patch.onPress != nil || patch.onHover != nil || patch.onTextChange != nil
        || patch.onPointer != nil || patch.onKeyDown != nil || patch.onIncrement != nil
        || patch.onDecrement != nil || patch.scrollEnabled
    else {
      return nil
    }
    let scoped = wrapStylePatchCallbacks(patch, with: layer)
    return ActionRecord(
      nodeID: nodeID,
      key: scoped.id,
      disabled: scoped.disabled,
      scrollEnabled: scoped.scrollEnabled,
      onPress: scoped.onPress,
      onHover: scoped.onHover,
      onTextChange: scoped.onTextChange,
      onPointer: scoped.onPointer,
      onKeyDown: scoped.onKeyDown,
      onIncrement: scoped.onIncrement,
      onDecrement: scoped.onDecrement,
      textFieldBinding: nil,
      textContentNodeID: nil,
      onVirtualScroll: nil
    )
  }

  internal func attachTextEditBinding(
    _ binding: TextEditBinding,
    textNodeID: NodeID? = nil,
    isMultiline: Bool = false,
    isSecure: Bool = false,
    to nodeID: NodeID,
    into node: inout LoweredNode
  ) {
    let layer = environmentLayer
    let wrappedBinding: TextEditBinding
    switch binding {
    case .controller(let controller, let onChange):
      let wrappedOnChange: (@AppActor (String) -> Void)?
      if let onChange {
        wrappedOnChange = { text in layer.withCurrent { onChange(text) } }
      } else {
        wrappedOnChange = nil
      }
      wrappedBinding = .controller(controller, onChange: wrappedOnChange)
    case .retained(let retainedNodeID, let onChange):
      wrappedBinding = .retained(
        nodeID: retainedNodeID,
        onChange: { text in layer.withCurrent { onChange(text) } }
      )
    }
    var record =
      node.action
      ?? ActionRecord(
        nodeID: nodeID,
        key: node.descriptor.key,
        disabled: node.semantic.states.contains(.disabled),
        scrollEnabled: node.descriptor.scrollEnabled
      )
    record.textFieldBinding = TextFieldBinding(
      wrappedBinding,
      isMultiline: isMultiline,
      isSecure: isSecure
    )
    record.textContentNodeID = textNodeID
    node.action = record
    if !node.semantic.states.contains(.disabled)
      && !node.semantic.supportedActions.contains(.setValue)
    {
      node.semantic.supportedActions.append(.setValue)
    }
  }

  internal func attachScrollCallback(
    _ callback: @escaping @AppActor (Float) -> Void,
    rowHeight: Double = 0.0,
    baseOffset: Double = 0.0,
    to nodeID: NodeID,
    into node: inout LoweredNode
  ) {
    var record =
      node.action
      ?? ActionRecord(
        nodeID: nodeID,
        key: node.descriptor.key,
        disabled: node.semantic.states.contains(.disabled),
        scrollEnabled: true
      )
    record.scrollEnabled = true
    record.onVirtualScroll = callback
    record.virtualScrollRowHeight = rowHeight.isFinite ? max(rowHeight, 0.0) : 0.0
    record.virtualScrollBaseOffset = baseOffset.isFinite ? max(baseOffset, 0.0) : 0.0
    node.action = record
  }

  internal func attachFocusRegistration(
    _ registration: FocusBindingRegistration,
    explicitUnfocusable: Bool,
    into node: inout LoweredNode
  ) {
    node.focusRegistrations.append(registration)
    if !environment.isEnabled {
      node.semantic.states.insert(.disabled)
      node.semantic.states.remove(.focusable)
      node.action?.disabled = true
      Self.synchronizeSupportedActions(for: &node)
      return
    }
    guard
      !explicitUnfocusable && !node.explicitlyUnfocusable
        && !node.semantic.states.contains(.disabled)
    else {
      return
    }
    node.semantic.states.insert(.focusable)
    if !node.semantic.supportedActions.contains(.focus) {
      node.semantic.supportedActions.append(.focus)
    }
    if !node.semantic.supportedActions.contains(.blur) {
      node.semantic.supportedActions.append(.blur)
    }
  }

  private static func resolveSemantics(
    patch: StylePatch,
    role: SemanticRole
  ) -> (SemanticStates, [SemanticAction]) {
    var states: SemanticStates = []
    if patch.disabled { states.insert(.disabled) }
    if patch.hidden || patch.layout.display == .none { states.insert(.hidden) }
    if patch.modal { states.insert(.modal) }
    if patch.checked == true { states.insert(.checked) }

    let isFocusable: Bool
    if patch.assigned.contains(.focusable) {
      isFocusable = patch.focusable == true
    } else if let explicit = patch.focusable {
      isFocusable = explicit
    } else {
      isFocusable = patch.onPress != nil
    }
    if isFocusable && !patch.disabled {
      states.insert(.focusable)
    }

    var actions: [SemanticAction] = []
    if !patch.disabled {
      if patch.onPress != nil { actions.append(.press) }
      if isFocusable {
        actions.append(.focus)
        actions.append(.blur)
      }
      if role == .textField || role == .multilineTextField {
        actions.append(.setValue)
      }
      if patch.onIncrement != nil { actions.append(.increment) }
      if patch.onDecrement != nil { actions.append(.decrement) }
    }
    if patch.scrollEnabled {
      actions.append(.scrollIntoView)
    }
    return (states, actions)
  }

  internal static func collectNodeIDs(_ node: LoweredNode, into set: inout Set<NodeID>) {
    set.insert(node.descriptor.id)
    for child in node.children {
      collectNodeIDs(child, into: &set)
    }
  }
}
