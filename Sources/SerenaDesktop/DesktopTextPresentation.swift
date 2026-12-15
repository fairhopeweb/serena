internal import SerenaA11y
internal import SerenaCore
private import SerenaLayout
internal import SerenaRuntime

/// Thread 0 resolves changed geometry just before submitting the native snapshot. The
/// render lane only samples the editors and their leaves, never copying the semantic tree.
internal struct DesktopTextPresentation: Sendable {
  private struct Target: Sendable {
    let origin: SIMD2<Float>
    var frame: Frame?
  }

  private struct Frame: Sendable, Equatable {
    let offset: SIMD2<Float>
    let transform: HitTransform

    func resolve(_ bounds: LayoutRect) -> LayoutRect {
      let start = bounds.origin + offset
      if transform.isIdentity {
        return LayoutRect(x: start.x, y: start.y, width: bounds.width, height: bounds.height)
      }
      let end = start + bounds.size
      let a = transform.apply(to: start)
      let b = transform.apply(to: end)
      let c = transform.apply(to: SIMD2(start.x, end.y))
      let d = transform.apply(to: SIMD2(end.x, start.y))
      let x = min(a.x, b.x, c.x, d.x)
      let y = min(a.y, b.y, c.y, d.y)
      return LayoutRect(
        x: x, y: y, width: max(a.x, b.x, c.x, d.x) - x, height: max(a.y, b.y, c.y, d.y) - y)
    }
  }

  private let committed: SemanticTree
  let commitID: UInt64
  private var targets: [SemanticNodeID: Target] = [:]
  private var sampled = false
  var tracksEditors: Bool { !targets.isEmpty }

  init(_ tree: SemanticTree, commitID: UInt64) {
    committed = tree
    self.commitID = commitID
    for node in tree.nodes.values {
      guard let layout = node.textLayout, !layout.leaves.isEmpty else { continue }
      targets[node.id] = Target(origin: node.bounds.origin)
      for leaf in layout.leaves {
        targets[leaf.id] = Target(origin: leaf.origin)
      }
    }
  }

  /// Hit entries include single-line horizontal reveal, editor scroll and all ancestor
  /// translations. Suppress repeat frames, including caret blinks with stationary geometry.
  @RenderActor
  func changedFrame(in pipeline: RenderPipeline) -> Self? {
    guard pipeline.lastCommitID == commitID, pipeline.renderedCommitID == commitID else {
      return nil
    }
    var next = self
    var changed = !sampled
    for hit in pipeline.hitEntries {
      let id = SemanticNodeID(hit.nodeID.rawValue)
      guard let target = targets[id] else { continue }
      let frame = Frame(offset: hit.rect.origin - target.origin, transform: hit.transform)
      if frame != target.frame {
        next.targets[id]?.frame = frame
        changed = true
      }
    }
    guard changed else { return nil }
    next.sampled = true
    return next
  }

  var tree: SemanticTree {
    guard sampled else { return committed }
    var result = committed
    for (id, target) in targets {
      guard var node = committed.nodes[id] else { continue }
      if let frame = target.frame { node.bounds = frame.resolve(node.bounds) }
      node.textLayout?.present { leaf, bounds in
        targets[leaf]?.frame?.resolve(bounds) ?? bounds
      }
      result.nodes[id] = node
    }
    return result
  }
}
