import SerenaCore
import SerenaLayout

/// `@AppActor`-owned collaborator resolving same-commit `matchedGeometryEffect(isSource: false)`
/// follower sizes and position offsets with cross-commit original-size restoration.
@AppActor
internal final class MatchedGeometrySolver {
  internal var resolvedFollowerOffsets: [NodeID: SIMD2<Float>] = [:]
  internal var followerOriginalSizes: [NodeID: (width: Dimension, height: Dimension)] = [:]
  internal var epoch: UInt64 = 0

  internal func resolvedOffset(for nodeID: NodeID) -> SIMD2<Float>? {
    resolvedFollowerOffsets[nodeID]
  }

  internal func pruneNode(_ nodeID: NodeID) {
    followerOriginalSizes.removeValue(forKey: nodeID)
    resolvedFollowerOffsets.removeValue(forKey: nodeID)
  }

  internal func clearWhenEmptyRoot() {
    guard !resolvedFollowerOffsets.isEmpty || !followerOriginalSizes.isEmpty else { return }
    resolvedFollowerOffsets.removeAll(keepingCapacity: true)
    followerOriginalSizes.removeAll(keepingCapacity: true)
    epoch &+= 1
  }

  /// Synchronously resolves follower sizes and position offsets immediately after layout,
  /// invoking `relayout()` when any follower's size style changed.
  internal func resolve(
    links: [NodeID: MatchedGeometryFollowerLink],
    reusedSubtreeRoots: Set<NodeID>,
    ownerSubtreeByNodeID: [NodeID: NodeID],
    layoutIDByNodeID: [NodeID: LayoutNodeID],
    layoutStore: inout LayoutStore,
    relayout: (inout LayoutStore) -> Void
  ) {
    let previousOffsets = resolvedFollowerOffsets
    resolvedFollowerOffsets.removeAll(keepingCapacity: true)
    guard !links.isEmpty || !followerOriginalSizes.isEmpty else {
      if !previousOffsets.isEmpty { epoch &+= 1 }
      return
    }

    var needsRelayout = restoreUnmatchedFollowerSizes(
      links: links, layoutIDByNodeID: layoutIDByNodeID, layoutStore: &layoutStore
    )
    var geometryChanged = needsRelayout
    if applyMatchedFollowerSizes(
      links: links, reusedSubtreeRoots: reusedSubtreeRoots,
      ownerSubtreeByNodeID: ownerSubtreeByNodeID,
      layoutIDByNodeID: layoutIDByNodeID, layoutStore: &layoutStore
    ) {
      needsRelayout = true
      geometryChanged = true
    }
    if needsRelayout {
      relayout(&layoutStore)
    }

    for (followerID, link) in links where link.matchesPosition {
      guard let srcLayoutID = layoutIDByNodeID[link.sourceNodeID],
        let folLayoutID = layoutIDByNodeID[followerID]
      else {
        continue
      }
      let srcRect = layoutStore.absoluteLayout(of: srcLayoutID)
      let folRect = layoutStore.absoluteLayout(of: folLayoutID)
      let dx =
        (srcRect.x + link.anchor.x * srcRect.width) - (folRect.x + link.anchor.x * folRect.width)
      let dy =
        (srcRect.y + link.anchor.y * srcRect.height) - (folRect.y + link.anchor.y * folRect.height)
      if dx.isFinite && dy.isFinite {
        resolvedFollowerOffsets[followerID] = SIMD2(dx, dy)
      }
    }

    if geometryChanged || resolvedFollowerOffsets != previousOffsets {
      epoch &+= 1
    }
  }

  private func restoreUnmatchedFollowerSizes(
    links: [NodeID: MatchedGeometryFollowerLink],
    layoutIDByNodeID: [NodeID: LayoutNodeID],
    layoutStore: inout LayoutStore
  ) -> Bool {
    guard !followerOriginalSizes.isEmpty else { return false }
    var restoredAny = false
    for followerID in Array(followerOriginalSizes.keys) {
      let stillSizeMatched: Bool =
        if let link = links[followerID], link.matchesSize,
          layoutIDByNodeID[link.sourceNodeID] != nil
        {
          true
        } else {
          false
        }
      guard !stillSizeMatched else { continue }
      guard let original = followerOriginalSizes.removeValue(forKey: followerID),
        let folLayoutID = layoutIDByNodeID[followerID],
        var style = layoutStore.style(of: folLayoutID)
      else {
        continue
      }
      if style.width != original.width || style.height != original.height {
        style.width = original.width
        style.height = original.height
        layoutStore.setStyle(style, for: folLayoutID)
        restoredAny = true
      }
    }
    return restoredAny
  }

  private func applyMatchedFollowerSizes(
    links: [NodeID: MatchedGeometryFollowerLink],
    reusedSubtreeRoots: Set<NodeID>,
    ownerSubtreeByNodeID: [NodeID: NodeID],
    layoutIDByNodeID: [NodeID: LayoutNodeID],
    layoutStore: inout LayoutStore
  ) -> Bool {
    var mutatedAny = false
    for (followerID, link) in links where link.matchesSize {
      guard let srcLayoutID = layoutIDByNodeID[link.sourceNodeID],
        let folLayoutID = layoutIDByNodeID[followerID],
        var updatedStyle = layoutStore.style(of: folLayoutID)
      else {
        continue
      }
      let ownerRoot = ownerSubtreeByNodeID[followerID]
      let wasReused = ownerRoot.map { reusedSubtreeRoots.contains($0) } ?? false
      if !wasReused || followerOriginalSizes[followerID] == nil {
        followerOriginalSizes[followerID] = (updatedStyle.width, updatedStyle.height)
      }
      let srcRect = layoutStore.absoluteLayout(of: srcLayoutID)
      let folRect = layoutStore.absoluteLayout(of: folLayoutID)
      let targetW = max(srcRect.width, 0)
      let targetH = max(srcRect.height, 0)
      if abs(folRect.width - targetW) > 0.25 || abs(folRect.height - targetH) > 0.25 {
        updatedStyle.width = .points(targetW)
        updatedStyle.height = .points(targetH)
        layoutStore.setStyle(updatedStyle, for: folLayoutID)
        mutatedAny = true
      }
    }
    return mutatedAny
  }
}
