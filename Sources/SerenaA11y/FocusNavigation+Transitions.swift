internal import SerenaCore

extension FocusStateMachine {
  internal static func handleFocus(
    _ targetID: SemanticNodeID,
    state: inout FocusMachineState,
    sequence: inout AttemptSequence
  ) -> Effects<FocusEffect> {
    guard let tree = state.tree else {
      return applyFocus(
        targetID,
        scopeID: state.activeScopeID,
        scroll: false,
        state: &state,
        sequence: &sequence
      )
    }
    let scope = state.activeScopeID
    guard focusableCandidates(in: tree, scopeID: scope).contains(targetID) else { return .none }
    return applyFocus(targetID, scopeID: scope, scroll: true, state: &state, sequence: &sequence)
  }

  internal static func handleBlur(
    state: inout FocusMachineState,
    sequence: inout AttemptSequence
  ) -> Effects<FocusEffect> {
    guard let oldID = state.focusedNodeID else { return .none }
    let attempt = sequence.next()
    state.attempt = attempt
    state.focus = .unfocused
    return .one(.focusChanged(from: oldID, to: nil, attempt: attempt))
  }

  internal static func handleTab(
    forward: Bool,
    state: inout FocusMachineState,
    sequence: inout AttemptSequence
  ) -> Effects<FocusEffect> {
    guard let tree = state.tree else { return .none }
    let scope = state.activeScopeID
    let candidates = focusableCandidates(in: tree, scopeID: scope)
    guard !candidates.isEmpty else {
      return handleBlur(state: &state, sequence: &sequence)
    }
    let nextID: SemanticNodeID
    if let currentID = state.focusedNodeID, let idx = candidates.firstIndex(of: currentID) {
      let step = forward ? 1 : (candidates.count - 1)
      nextID = candidates[(idx + step) % candidates.count]
    } else {
      nextID = forward ? candidates[0] : candidates[candidates.count - 1]
    }
    return applyFocus(nextID, scopeID: scope, scroll: true, state: &state, sequence: &sequence)
  }

  internal static func handleMove(
    _ direction: FocusDirection,
    state: inout FocusMachineState,
    sequence: inout AttemptSequence
  ) -> Effects<FocusEffect> {
    guard let tree = state.tree else { return .none }
    let scope = state.activeScopeID
    guard let currentID = state.focusedNodeID else {
      guard let first = focusableCandidates(in: tree, scopeID: scope).first else { return .none }
      return applyFocus(first, scopeID: scope, scroll: true, state: &state, sequence: &sequence)
    }
    guard
      let targetID = FocusNavigator.nextFocusable(
        from: currentID,
        direction: direction,
        in: tree,
        scopeID: scope,
        respectModalScope: false
      )
    else {
      return .none
    }
    return applyFocus(targetID, scopeID: scope, scroll: true, state: &state, sequence: &sequence)
  }

  internal static func handleEnterModal(
    _ scopeID: SemanticNodeID,
    state: inout FocusMachineState,
    sequence: inout AttemptSequence
  ) -> Effects<FocusEffect> {
    if let tree = state.tree, !tree.isInteractive(scopeID) { return .none }
    state.dismissedModalScopes.remove(scopeID)
    let previousFocus = state.focusedNodeID
    if let existingIdx = state.modalStack.firstIndex(where: { $0.scopeID == scopeID }) {
      let existing = state.modalStack.remove(at: existingIdx)
      let restore = existing.restoreFocusID ?? previousFocus
      state.modalStack.append(
        ModalScopeRecord(scopeID: scopeID, restoreFocusID: restore, isExplicit: true)
      )
    } else {
      state.modalStack.append(
        ModalScopeRecord(scopeID: scopeID, restoreFocusID: previousFocus, isExplicit: true)
      )
    }
    var effects = Effects<FocusEffect>.one(.modalEntered(scopeID))
    guard let tree = state.tree else { return effects }
    let activeScope = state.activeScopeID ?? scopeID
    let candidates = focusableCandidates(in: tree, scopeID: activeScope)
    let targetID =
      (previousFocus.flatMap { candidates.contains($0) ? $0 : nil }) ?? candidates.first
    appendTransition(
      to: targetID,
      scopeID: activeScope,
      scroll: targetID != nil,
      state: &state,
      sequence: &sequence,
      into: &effects
    )
    return effects
  }

  internal static func handleExitModal(
    state: inout FocusMachineState,
    sequence: inout AttemptSequence
  ) -> Effects<FocusEffect> {
    guard let exitedScope = state.activeScopeID else { return .none }
    var restoreID: SemanticNodeID?
    if let idx = state.modalStack.lastIndex(where: { $0.scopeID == exitedScope }) {
      restoreID = state.modalStack.remove(at: idx).restoreFocusID
    }
    state.dismissedModalScopes.insert(exitedScope)
    var effects = Effects<FocusEffect>.one(.modalExited(exitedScope))
    guard let tree = state.tree else {
      appendTransition(
        to: restoreID,
        scopeID: state.activeScopeID,
        scroll: false,
        state: &state,
        sequence: &sequence,
        into: &effects
      )
      return effects
    }
    let newScope = state.activeScopeID
    let candidates = focusableCandidates(in: tree, scopeID: newScope)
    let targetID = selectExitTarget(
      restoreID: restoreID,
      currentID: state.focusedNodeID,
      exitedScope: exitedScope,
      candidates: candidates,
      in: tree
    )
    appendTransition(
      to: targetID,
      scopeID: newScope,
      scroll: targetID != nil,
      state: &state,
      sequence: &sequence,
      into: &effects
    )
    return effects
  }

  internal static func handleTreeUpdated(
    _ newTree: SemanticTree,
    state: inout FocusMachineState,
    sequence: inout AttemptSequence
  ) -> Effects<FocusEffect> {
    let previousTree = state.tree
    let previousScope = state.activeScopeID
    let previousFocus = state.focusedNodeID
    state.tree = newTree

    let poppedRestores = syncModalScopes(
      in: newTree,
      previousFocus: previousFocus,
      state: &state
    )
    let activeScope = state.activeScopeID
    let candidates = focusableCandidates(in: newTree, scopeID: activeScope)
    let targetID = resolveUpdatedFocus(
      previousTree: previousTree,
      previousScope: previousScope,
      previousFocus: previousFocus,
      poppedRestores: poppedRestores,
      newTree: newTree,
      candidates: candidates
    )
    var effects = Effects<FocusEffect>.none
    appendTransition(
      to: targetID,
      scopeID: activeScope,
      scroll: false,
      state: &state,
      sequence: &sequence,
      into: &effects
    )
    return effects
  }

  private static func focusableCandidates(
    in tree: SemanticTree,
    scopeID: SemanticNodeID?
  ) -> [SemanticNodeID] {
    FocusNavigator.focusableOrder(in: tree, scopeID: scopeID, respectModalScope: false)
  }

  private static func syncModalScopes(
    in newTree: SemanticTree,
    previousFocus: SemanticNodeID?,
    state: inout FocusMachineState
  ) -> [SemanticNodeID] {
    var poppedRestores: [SemanticNodeID] = []
    var surviving: [ModalScopeRecord] = []
    for entry in state.modalStack {
      let interactive = newTree.isInteractive(entry.scopeID)
      let stillModal = entry.isExplicit || (newTree.node(for: entry.scopeID)?.isModalScope == true)
      if interactive && stillModal {
        surviving.append(entry)
      } else if let restore = entry.restoreFocusID {
        poppedRestores.append(restore)
      }
    }
    state.modalStack = surviving
    state.dismissedModalScopes = state.dismissedModalScopes.filter { id in
      guard let node = newTree.node(for: id) else { return false }
      return node.isModalScope && newTree.isInteractive(id)
    }

    var tracked = Set(state.modalStack.map(\.scopeID))
    newTree.traversePreOrder(skipHiddenSubtrees: true, skipDisabledSubtrees: true) { node, _ in
      if node.isModalScope && !tracked.contains(node.id)
        && !state.dismissedModalScopes.contains(node.id)
      {
        state.modalStack.append(
          ModalScopeRecord(scopeID: node.id, restoreFocusID: previousFocus, isExplicit: false)
        )
        tracked.insert(node.id)
      }
    }
    return poppedRestores
  }

  private static func resolveUpdatedFocus(
    previousTree: SemanticTree?,
    previousScope: SemanticNodeID?,
    previousFocus: SemanticNodeID?,
    poppedRestores: [SemanticNodeID],
    newTree: SemanticTree,
    candidates: [SemanticNodeID]
  ) -> SemanticNodeID? {
    if let previousFocus {
      if candidates.contains(previousFocus) { return previousFocus }
      if let restore = poppedRestores.first(where: { candidates.contains($0) }) { return restore }
      if let previousTree {
        let prevOrder = focusableCandidates(in: previousTree, scopeID: previousScope)
        if let oldIdx = prevOrder.firstIndex(of: previousFocus) {
          let candidateSet = Set(candidates)
          for id in prevOrder[(oldIdx + 1)...] where candidateSet.contains(id) { return id }
          for id in prevOrder[..<oldIdx].reversed() where candidateSet.contains(id) { return id }
        }
      }
      return candidates.first
    }
    if let restore = poppedRestores.first(where: { candidates.contains($0) }) { return restore }
    let treeFocusChanged = previousTree == nil || previousTree?.focusedID != newTree.focusedID
    if treeFocusChanged, let treeFocus = newTree.focusedID, candidates.contains(treeFocus) {
      return treeFocus
    }
    return nil
  }

  private static func selectExitTarget(
    restoreID: SemanticNodeID?,
    currentID: SemanticNodeID?,
    exitedScope: SemanticNodeID,
    candidates: [SemanticNodeID],
    in tree: SemanticTree
  ) -> SemanticNodeID? {
    if let restoreID, candidates.contains(restoreID) { return restoreID }
    let isInsideExited: (SemanticNodeID) -> Bool = { id in
      tree.isInSubtree(id, of: exitedScope, skipHiddenSubtrees: true, skipDisabledSubtrees: true)
    }
    if let currentID, candidates.contains(currentID), !isInsideExited(currentID) {
      return currentID
    }
    return candidates.first(where: { !isInsideExited($0) }) ?? candidates.first
  }

  private static func applyFocus(
    _ targetID: SemanticNodeID,
    scopeID: SemanticNodeID?,
    scroll: Bool,
    state: inout FocusMachineState,
    sequence: inout AttemptSequence
  ) -> Effects<FocusEffect> {
    var effects = Effects<FocusEffect>.none
    appendTransition(
      to: targetID,
      scopeID: scopeID,
      scroll: scroll,
      state: &state,
      sequence: &sequence,
      into: &effects
    )
    return effects
  }

  private static func appendTransition(
    to targetID: SemanticNodeID?,
    scopeID: SemanticNodeID?,
    scroll: Bool,
    state: inout FocusMachineState,
    sequence: inout AttemptSequence,
    into effects: inout Effects<FocusEffect>
  ) {
    let oldID = state.focusedNodeID
    let nextFocus: FocusTargetState =
      if let targetID { .focused(nodeID: targetID, scopeID: scopeID) } else { .unfocused }
    guard nextFocus != state.focus else { return }
    state.focus = nextFocus
    if oldID != targetID {
      let attempt = sequence.next()
      state.attempt = attempt
      effects.append(.focusChanged(from: oldID, to: targetID, attempt: attempt))
      if scroll, let targetID { effects.append(.scrollIntoView(targetID)) }
    }
  }
}
