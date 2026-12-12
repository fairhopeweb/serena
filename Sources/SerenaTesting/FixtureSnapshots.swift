private import SerenaA11y
private import SerenaMotion
private import SerenaRuntime
private import SerenaUI

/// Structural paths may incorporate process-local type identities. Give each reachable node
/// a fixture-local ID in tree order and continue the same mapping for trace-only nodes. No
/// current host identity is modified, and ordinary inspection keeps the real runtime IDs.
private struct FixtureNodeIDs {
  private var ids: [UInt64: UInt64] = [:]

  mutating func id(_ original: UInt64) -> UInt64 {
    if let known = ids[original] { return known }
    let next = UInt64(ids.count) + 1
    ids[original] = next
    return next
  }

  mutating func semanticID(_ original: SemanticNodeID) -> SemanticNodeID {
    SemanticNodeID(id(original.rawValue))
  }

  mutating func project(_ tree: SemanticTree, encode: Bool) -> String? {
    var output = SemanticTree(rootID: semanticID(tree.rootID))
    tree.traversePreOrder { node, _ in
      var projected = node
      projected.id = semanticID(node.id)
      projected.children = node.children.map { semanticID($0) }
      if encode { output.nodes[projected.id] = projected }
    }
    guard encode else { return nil }
    output.focusedID = tree.focusedID.map { semanticID($0) }
    return SemanticTreeJSON.encode(output)
  }
}

extension HeadlessSession {
  /// Produces only explicitly requested sidecars, with one identity map across tree and frames.
  package func fixtureSnapshots(
    includeTree: Bool, includeTrace: Bool
  ) async throws -> (tree: String?, trace: String?) {
    guard includeTree || includeTrace else { return (nil, nil) }
    try await flushIfNeeded()
    var ids = FixtureNodeIDs()
    let tree = ids.project(host.semanticTree, encode: includeTree)
    guard includeTrace else { return (tree, nil) }
    let trace = await host.pipeline.trace
    return (tree, trace.toJSONL { ids.id($0) })
  }
}
