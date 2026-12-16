internal import SerenaA11y
internal import SerenaCore
internal import SerenaRuntime

/// The renderer drops visually hidden nodes and subtrees opting out of hit testing. A painted
/// accessibility decoration can still track the pointer and an explicit shortcut can still
/// receive a click. Keyboard focus and semantic actions require an exposed node.
internal struct PointerHitIndex {
  private struct Route {
    let parent: SemanticNodeID?
    let hidden: Bool
  }

  let scope: SemanticNodeID?
  private var routes: [SemanticNodeID: Route] = [:]

  init(tree: SemanticTree, scope: SemanticNodeID?) {
    self.scope = scope
    if let scope, !tree.isInteractive(scope) { return }
    if scope == nil { routes.reserveCapacity(tree.nodes.count) }
    var path: [SemanticNodeID] = []
    var hiddenDepth = Int.max
    tree.traversePreOrder(from: scope, skipDisabledSubtrees: true) { node, depth in
      path.removeLast(path.count - depth)
      if depth <= hiddenDepth {
        hiddenDepth = node.states.contains(.hidden) ? depth : Int.max
      }
      routes[node.id] = Route(parent: path.last, hidden: hiddenDepth != Int.max)
      path.append(node.id)
    }
  }

  func allowsSemanticAction(_ id: SemanticNodeID) -> Bool {
    routes[id]?.hidden == false
  }

  func allowsPointer(_ id: SemanticNodeID) -> Bool {
    routes[id] != nil
  }

  func filter(_ hits: [PickHit], tree: SemanticTree) -> [PickHit] {
    var result: [PickHit] = []
    result.reserveCapacity(hits.count)
    var decoration: SemanticNodeID?
    for hit in hits {
      let id = SemanticNodeID(hit.nodeID.rawValue)
      guard let node = tree.node(for: id) else { continue }
      // A decoration on top of another control bubbles only to its actual ancestors,
      // even when the painted hit stack also contains the occluded control.
      if let decoration, !isAncestor(id, of: decoration) { continue }
      guard let route = routes[id] else { break }
      if route.hidden { decoration = id }
      result.append(hit)
      if node.isModalScope { break }
    }
    return result
  }

  private func isAncestor(_ candidate: SemanticNodeID, of id: SemanticNodeID) -> Bool {
    var cursor = routes[id]?.parent
    while let current = cursor {
      if current == candidate { return true }
      cursor = routes[current]?.parent
    }
    return false
  }
}

extension CommitTableIndex {
  /// One cycle-safe traversal per semantic snapshot and active modal scope, shared by all hits.
  internal func pointerRoutes(in tree: SemanticTree) -> PointerHitIndex {
    let scope = focusState.activeScopeID
    if let pointerIndex, pointerIndex.scope == scope { return pointerIndex }
    let index = PointerHitIndex(tree: tree, scope: scope)
    pointerIndex = index
    return index
  }

  internal func allowsPointer(
    _ id: SemanticNodeID, session: AppSession, subtreeCache: SubtreeCacheStore
  ) -> Bool {
    let tree = semanticTree(session: session, subtreeCache: subtreeCache)
    return pointerRoutes(in: tree).allowsPointer(id)
  }
}
