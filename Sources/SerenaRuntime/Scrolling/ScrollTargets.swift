package import SerenaCore
private import SerenaMotion

/// A contact can start with a zero-delta phase. Retain its eligible ancestors until
/// the first directional sample, even if the pointer has since left the viewport.
@frozen
package struct ScrollTargets: BitwiseCopyable, Sendable {
  package let primary: NodeID
  private let horizontal: NodeID?
  private let vertical: NodeID?

  package init(_ primary: NodeID, horizontal: NodeID? = nil, vertical: NodeID? = nil) {
    self.primary = primary
    self.horizontal = horizontal
    self.vertical = vertical
  }

  package func resolved(for delta: SIMD2<Float>) -> Self {
    guard delta != .zero else { return self }
    let target = abs(delta.x) > abs(delta.y) ? horizontal : vertical
    return Self(target ?? primary)
  }
}

extension RenderPipeline {
  /// Only a scroll ancestor may receive a gesture through a nested scroller. Overlapping
  /// siblings can appear in the same pick, but must never scroll through each other.
  package func nestedScrollTargets(first: NodeID, hits: [NodeID]) -> ScrollTargets {
    var horizontal: NodeID?
    var vertical: NodeID?
    var primary: NodeID?
    var cursor: NodeID? = first
    let threshold = ScrollInteractionMachine.scrollableAxisThreshold
    for _ in 0..<sceneTree.payloadsByID.count {
      guard let id = cursor else { break }
      cursor = sceneTree.payloadsByID[id]?.parentID
      guard let entry = scroll.containers[id], !entry.disabled, hits.contains(id) else { continue }
      let bounds = entry.physics.maxOffset
      if horizontal == nil, entry.physics.axisLock != .vertical, bounds.x > threshold {
        horizontal = id
      }
      if vertical == nil, entry.physics.axisLock != .horizontal, bounds.y > threshold {
        vertical = id
      }
      if primary == nil { primary = horizontal ?? vertical }
      if horizontal != nil && vertical != nil { break }
    }
    return ScrollTargets(primary ?? first, horizontal: horizontal, vertical: vertical)
  }
}
