/// Only one independently edited identity may borrow a retained proposal. A structural change,
/// a second path or an incomplete baseline requires normal root traversal.
internal enum LayoutInvalidation: BitwiseCopyable, Sendable, Equatable {
  case clean
  case single(LayoutNodeID)
  case root

  mutating func record(_ id: LayoutNodeID) {
    switch self {
    case .clean: self = .single(id)
    case .single(let other) where other != id: self = .root
    case .single, .root: break
    }
  }
}

extension LayoutSolver {
  /// Find a strict ancestor of the edit. The edited node's style may itself have changed the
  /// parent proposal. Check the entire dirty spine before committing to any local work.
  private func fixedRegion(
    in arena: borrowing LayoutArena, edited: LayoutNodeID, root: Int
  ) -> (index: Int, depth: Int)? {
    guard let start = arena.liveSlotIndex(edited), arena.slots[root].parent == LayoutStore.noIndex
    else {
      return nil
    }
    var index = start
    var depth = 0
    var region: (index: Int, distance: Int)?
    while index != root {
      guard depth < Self.maxSolveDepth, arena.slots[index].dirty,
        arena.slots[index].finalCache.valid,
        !arena.slots[index].finalCache.reconstructedInput(runMode: .performLayout).isRoot,
        let parent = arena.liveSlotIndex(LayoutNodeID(rawValue: arena.slots[index].parent))
      else { return nil }
      if region == nil, index != start,
        isFixedBoundary(in: arena, index, parent: parent, root: root)
      {
        region = (index, depth)
      }
      index = parent
      depth += 1
    }
    guard let region, arena.slots[root].dirty else { return nil }
    return (region.index, depth - region.distance)
  }

  private func isFixedBoundary(
    in arena: borrowing LayoutArena, _ index: Int, parent: Int, root: Int
  ) -> Bool {
    let flags = arena.slots[index].styleFlags
    guard flags.contains([.fixedPointsWidth, .fixedPointsHeight]),
      !flags.contains(.hasPercentWidth), !flags.contains(.hasPercentHeight)
    else { return false }
    let child = arena.slots[index].style
    let container = arena.slots[parent].style
    // Absolute items cannot influence flow. A block root consumes only final size and baselines.
    // Grid tracks, custom containers and baseline alignment can depend on intermediate probes.
    if child.position == .absolute { return container.display != .custom }
    if container.display == .block { return parent == root }
    guard container.display == .flex else { return false }
    let alignment = child.alignSelf ?? container.alignItems
    return alignment != .firstBaseline && alignment != .lastBaseline
  }

  /// Reuse the exact final parent proposal and recursion budget. The border-box origin and
  /// parent-owned explanation metadata must survive: neither is assigned by the child solver.
  internal mutating func solveRegion(
    in arena: inout LayoutArena,
    edited: LayoutNodeID,
    root: Int,
    measureLeaf: LeafMeasure
  ) -> Bool {
    guard let region = fixedRegion(in: arena, edited: edited, root: root) else { return false }
    let index = region.index
    let cached = arena.slots[index].finalCache
    let input = cached.reconstructedInput(runMode: .performLayout)
    let placement = arena.recordExplanations ? arena.explanations[index] : nil
    solveDepth = region.depth
    stats.subtreeSolves += 1
    let result = solveNode(in: &arena, index, input: input, measureLeaf: measureLeaf)
    solveDepth = 0

    // The outer flow can see a baseline change even when the border box is unchanged. Leave
    // ancestors dirty on failure; root traversal can still reuse the freshly solved subtree.
    let previous = cached.result
    guard result.size == previous.size, result.firstBaseline == previous.firstBaseline,
      result.lastBaseline == previous.lastBaseline
    else { return false }

    if var placement {
      placement.intrinsicWidth = result.intrinsicWidth
      placement.intrinsicHeight = result.intrinsicHeight
      arena.explanations[index] = placement
    }
    var ancestor = index
    for _ in 0..<region.depth {
      ancestor = Int(arena.slots[ancestor].parent)
      arena.slots[ancestor].dirty = false
    }
    return true
  }
}
