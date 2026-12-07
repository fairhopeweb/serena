import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaLayout
import SerenaRuntime
import SerenaText

/// Ephemeral lowering state created for a single `@AppActor` commit pass.
@AppActor
internal struct LoweringSession {
  internal var environment: UIEnvironment
  internal let environmentVersion: UInt64
  internal let focusedNodeID: SemanticNodeID?
  internal let cache: SubtreeCacheStore
  internal let layoutRectLookup: @AppActor (NodeID) -> LayoutRect?
  internal var containerDepth = 0
  internal var activeScrollContainerStack: [(nodeID: NodeID, key: String?)] = []
  internal var visitedSubtreePaths: Set<StructuralPath> = []
  internal var activeSubtreeSlotStack: [Int] = []
  internal var collectedDescendantSlotsStack: [[Int]] = []

  internal init(
    environment: UIEnvironment,
    environmentVersion: UInt64,
    focusedNodeID: SemanticNodeID?,
    cache: SubtreeCacheStore,
    layoutRectLookup: @escaping @AppActor (NodeID) -> LayoutRect? = { _ in nil }
  ) {
    self.environment = environment
    self.environmentVersion = environmentVersion
    self.focusedNodeID = focusedNodeID
    self.cache = cache
    self.layoutRectLookup = layoutRectLookup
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
    return lowerView(view.body, path: bodyPath, overlayPatch: overlayPatch)
  }

  internal mutating func lowerObservedSubtree<Content: View>(
    slotPath: StructuralPath,
    debugID: String?,
    builder: @AppActor () -> Content
  ) -> [LoweredNode] {
    visitedSubtreePaths.insert(slotPath)
    let parentSlot = activeSubtreeSlotStack.last

    if let existing = cache.entriesByPath[slotPath], canReuse(existing) {
      let transitive = markVisitedTransitively(startingAt: existing)
      appendTrackedSlot(existing.slotIndex, descendants: transitive)
      return existing.nodes
    }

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
    activeSubtreeSlotStack.append(slotIndex)
    collectedDescendantSlotsStack.append([])

    let loweredNodes = environment.withActive {
      withObservationTracking(options: .didSet) {
        let built = builder()
        return lowerView(built, path: slotPath.child(0), overlayPatch: nil)
      } onChange: { [weak tracker] _ in
        tracker?.markDirty(slot: slotIndex, expectedGeneration: generation)
      }
    }

    _ = activeSubtreeSlotStack.popLast()
    let descendants = collectedDescendantSlotsStack.popLast() ?? []
    appendTrackedSlot(slotIndex, descendants: descendants)

    var contained: Set<NodeID> = []
    for node in loweredNodes {
      Self.collectNodeIDs(node, into: &contained)
    }

    let nextCount = previousCount + 1
    cache.totalSubtreeEvaluations += 1
    if let debugID {
      cache.evaluationCountByDebugID[debugID] = nextCount
    }
    cache.entriesByPath[slotPath] = CachedSubtreeEntry(
      slotIndex: slotIndex,
      debugID: debugID,
      environmentVersion: environmentVersion,
      environment: environment,
      nodes: loweredNodes,
      descendantSlots: descendants,
      containedNodeIDs: contained,
      evaluationCount: nextCount
    )
    return loweredNodes
  }

  private mutating func appendTrackedSlot(_ slot: Int, descendants: [Int]) {
    guard !collectedDescendantSlotsStack.isEmpty else { return }
    let top = collectedDescendantSlotsStack.count - 1
    collectedDescendantSlotsStack[top].append(slot)
    if !descendants.isEmpty {
      collectedDescendantSlotsStack[top].append(contentsOf: descendants)
    }
  }

  private func canReuse(_ entry: CachedSubtreeEntry) -> Bool {
    guard entry.environmentVersion == environmentVersion && entry.environment == environment else {
      return false
    }
    guard !cache.tracker.isDirty(slot: entry.slotIndex) else {
      return false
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

  /// Transitively marks every cached descendant subtree visited (handling arbitrary nesting depth).
  private mutating func markVisitedTransitively(startingAt entry: CachedSubtreeEntry) -> [Int] {
    guard !entry.descendantSlots.isEmpty else { return [] }
    var pathBySlot: [Int: StructuralPath] = [:]
    pathBySlot.reserveCapacity(cache.entriesByPath.count)
    for (path, candidate) in cache.entriesByPath {
      pathBySlot[candidate.slotIndex] = path
    }

    var visitedSlots: Set<Int> = [entry.slotIndex]
    var orderedDescendants: [Int] = []
    var queue = entry.descendantSlots
    var head = 0
    while head < queue.count {
      let slot = queue[head]
      head += 1
      guard visitedSlots.insert(slot).inserted else { continue }
      orderedDescendants.append(slot)
      if let path = pathBySlot[slot] {
        visitedSubtreePaths.insert(path)
        if let childEntry = cache.entriesByPath[path], !childEntry.descendantSlots.isEmpty {
          queue.append(contentsOf: childEntry.descendantSlots)
        }
      }
    }
    return orderedDescendants
  }

  internal mutating func syncRetainedTextEdit(
    for nodeID: NodeID,
    externalText: String
  ) -> TextEdit {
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
    let actionRecord = Self.makeActionRecord(nodeID: nodeID, patch: effectivePatch)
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
    guard !environment.isEnabled else {
      return patch
    }
    let isInteractiveNode =
      patch.onPress != nil || patch.onHover != nil || patch.onTextChange != nil
      || patch.onPointer != nil || patch.onKeyDown != nil || patch.onIncrement != nil
      || patch.onDecrement != nil || patch.focusable == true || role == .button
      || role == .switchControl || role == .textField || role == .multilineTextField
      || role == .slider || role == .checkbox || role == .radio || role == .link
    guard isInteractiveNode else {
      return patch
    }
    var updated = patch
    updated.disabled = true
    return updated
  }

  private static func makeActionRecord(nodeID: NodeID, patch: StylePatch) -> ActionRecord? {
    guard
      patch.onPress != nil || patch.onHover != nil || patch.onTextChange != nil
        || patch.onPointer != nil || patch.onKeyDown != nil || patch.onIncrement != nil
        || patch.onDecrement != nil || patch.scrollEnabled
    else {
      return nil
    }
    return ActionRecord(
      nodeID: nodeID,
      key: patch.id,
      disabled: patch.disabled,
      scrollEnabled: patch.scrollEnabled,
      onPress: patch.onPress,
      onHover: patch.onHover,
      onTextChange: patch.onTextChange,
      onPointer: patch.onPointer,
      onKeyDown: patch.onKeyDown,
      onIncrement: patch.onIncrement,
      onDecrement: patch.onDecrement,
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
    var record =
      node.action
      ?? ActionRecord(
        nodeID: nodeID,
        key: node.descriptor.key,
        disabled: node.semantic.states.contains(.disabled),
        scrollEnabled: node.descriptor.scrollEnabled
      )
    record.textFieldBinding = TextFieldBinding(
      binding,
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
