private import SerenaLayout

/// Minimal deterministic delta between two `SemanticTree` snapshots.
///
/// Diffing operates strictly over reachable nodes from `rootID` with deduplicated, cycle-free
/// spanning-tree children, bit-aware `NaN`/`-0.0` bounds comparison, and synchronized `.focused`
/// states so focus changes emit minimal updates for both old and new focused nodes.
package struct SemanticTreeDiff: Sendable, Equatable {
  package let added: [SemanticNode]
  package let updated: [SemanticNode]
  package let removed: [SemanticNodeID]
  package let rootChanged: Bool
  package let oldRootID: SemanticNodeID?
  package let newRootID: SemanticNodeID
  package let focusChanged: Bool
  package let oldFocusedID: SemanticNodeID?
  package let newFocusedID: SemanticNodeID?

  package init(
    added: [SemanticNode],
    updated: [SemanticNode],
    removed: [SemanticNodeID],
    rootChanged: Bool,
    oldRootID: SemanticNodeID?,
    newRootID: SemanticNodeID,
    focusChanged: Bool,
    oldFocusedID: SemanticNodeID?,
    newFocusedID: SemanticNodeID?
  ) {
    self.added = added
    self.updated = updated
    self.removed = removed
    self.rootChanged = rootChanged
    self.oldRootID = oldRootID
    self.newRootID = newRootID
    self.focusChanged = focusChanged
    self.oldFocusedID = oldFocusedID
    self.newFocusedID = newFocusedID
  }

  /// Whether no reachable nodes, root ID, or focus changed between snapshots.
  package var isEmpty: Bool {
    added.isEmpty && updated.isEmpty && removed.isEmpty && !rootChanged && !focusChanged
  }

  /// Computes a minimal, deterministically ordered diff from `previous` (or `nil`) to `next`.
  package static func diff(from previous: SemanticTree?, to next: SemanticTree) -> Self {
    let nextReachable = canonicalReachableNodes(in: next)
    // Virtualized rows may retain logical keyboard focus while outside the materialized
    // tree. AccessKit requires its focus to resolve inside the reachable projection.
    let nextFocus = next.focusedID.flatMap { nextReachable[$0]?.id }
    guard let previous else {
      let allAdded = nextReachable.values.sorted { $0.id < $1.id }
      return Self(
        added: allAdded,
        updated: [],
        removed: [],
        rootChanged: true,
        oldRootID: nil,
        newRootID: next.rootID,
        focusChanged: nextFocus != nil,
        oldFocusedID: nil,
        newFocusedID: nextFocus
      )
    }

    let prevReachable = canonicalReachableNodes(in: previous)
    let previousFocus = previous.focusedID.flatMap { prevReachable[$0]?.id }
    var added: [SemanticNode] = []
    var updated: [SemanticNode] = []
    var removed: [SemanticNodeID] = []

    for (id, nextNode) in nextReachable {
      if let prevNode = prevReachable[id] {
        if !nodesEqual(prevNode, nextNode) {
          updated.append(nextNode)
        }
      } else {
        added.append(nextNode)
      }
    }

    for id in prevReachable.keys where nextReachable[id] == nil {
      removed.append(id)
    }

    added.sort { $0.id < $1.id }
    updated.sort { $0.id < $1.id }
    removed.sort()

    return Self(
      added: added,
      updated: updated,
      removed: removed,
      rootChanged: previous.rootID != next.rootID,
      oldRootID: previous.rootID,
      newRootID: next.rootID,
      focusChanged: previousFocus != nextFocus,
      oldFocusedID: previousFocus,
      newFocusedID: nextFocus
    )
  }

  private struct WalkFrame {
    let id: SemanticNodeID
    var nextChildIndex: Int
    var cleanChildren: [SemanticNodeID]
  }

  /// Iterative cycle-safe pre-order spanning-tree projection of reachable nodes.
  private static func canonicalReachableNodes(
    in tree: SemanticTree
  ) -> [SemanticNodeID: SemanticNode] {
    guard let root = tree.nodes[tree.rootID], !root.states.contains(.hidden) else {
      // Native consumers require a root even when the entire app surface is hidden.
      return [tree.rootID: SemanticNode(id: tree.rootID, role: .window)]
    }
    var visited: Set<SemanticNodeID> = [tree.rootID]
    var stack: [WalkFrame] = [WalkFrame(id: tree.rootID, nextChildIndex: 0, cleanChildren: [])]
    var result: [SemanticNodeID: SemanticNode] = [:]
    result.reserveCapacity(tree.nodes.count)

    while !stack.isEmpty {
      let topIdx = stack.count - 1
      let currentID = stack[topIdx].id
      guard let rawNode = tree.nodes[currentID] else {
        stack.removeLast()
        continue
      }
      if stack[topIdx].nextChildIndex < rawNode.children.count {
        let childID = rawNode.children[stack[topIdx].nextChildIndex]
        stack[topIdx].nextChildIndex += 1
        if let child = tree.nodes[childID], !child.states.contains(.hidden),
          visited.insert(childID).inserted
        {
          stack[topIdx].cleanChildren.append(childID)
          stack.append(WalkFrame(id: childID, nextChildIndex: 0, cleanChildren: []))
        }
      } else {
        let finished = stack.removeLast()
        var canonical = rawNode
        canonical.children = finished.cleanChildren
        canonical.states =
          tree.focusedID == rawNode.id
          ? rawNode.states.union(.focused)
          : rawNode.states.subtracting(.focused)
        result[currentID] = canonical
      }
    }
    return result
  }

  private static func normalizedFloatBits(_ value: Float) -> UInt32 {
    if value.isNaN { return Float.nan.bitPattern }
    if value == 0.0 { return Float(0.0).bitPattern }
    return value.bitPattern
  }

  private static func boundsEqual(_ lhs: LayoutRect, _ rhs: LayoutRect) -> Bool {
    normalizedFloatBits(lhs.x) == normalizedFloatBits(rhs.x)
      && normalizedFloatBits(lhs.y) == normalizedFloatBits(rhs.y)
      && normalizedFloatBits(lhs.width) == normalizedFloatBits(rhs.width)
      && normalizedFloatBits(lhs.height) == normalizedFloatBits(rhs.height)
  }

  private static func nodesEqual(_ lhs: SemanticNode, _ rhs: SemanticNode) -> Bool {
    lhs.id == rhs.id
      && lhs.key == rhs.key
      && lhs.role == rhs.role
      && lhs.label == rhs.label
      && lhs.value == rhs.value
      && lhs.description == rhs.description
      && boundsEqual(lhs.bounds, rhs.bounds)
      && lhs.states == rhs.states
      && lhs.supportedActions == rhs.supportedActions
      && lhs.liveRegion == rhs.liveRegion
      && lhs.setIndex == rhs.setIndex
      && lhs.setSize == rhs.setSize
      && lhs.textSelection == rhs.textSelection
      && lhs.provenance == rhs.provenance
      && lhs.children == rhs.children
  }
}
