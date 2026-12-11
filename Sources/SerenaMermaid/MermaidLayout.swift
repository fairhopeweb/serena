/// Deterministic, cycle-safe 2D layout engine for all 10 Mermaid diagram types.
package enum MermaidLayout {
  /// Computes a finite, non-overlapping `MermaidScene` for `diagram`.
  package static func layout(_ diagram: MermaidDiagram, maxWidth: Float = 720) -> MermaidScene {
    let safeMax = MermaidLayoutGeometry.safeMaxWidth(maxWidth)
    guard !diagram.isEmpty else {
      return MermaidScene(kind: diagram.kind, title: diagram.title, width: 0, height: 0)
    }
    switch diagram.kind {
    case .flowchart, .state, .classDiagram, .erDiagram:
      return layoutLayeredGraph(diagram, maxWidth: safeMax)
    case .sequence:
      return layoutSequence(diagram, maxWidth: safeMax)
    case .pie:
      return layoutPie(diagram, maxWidth: safeMax)
    case .gantt:
      return layoutGantt(diagram, maxWidth: safeMax)
    case .mindmap:
      return layoutMindmap(diagram, maxWidth: safeMax)
    case .timeline:
      return layoutTimeline(diagram, maxWidth: safeMax)
    case .gitGraph:
      return layoutGitGraph(diagram, maxWidth: safeMax)
    }
  }
}

extension MermaidLayout {
  // MARK: - Cycle-Safe Sugiyama Layered Graph Layout

  private static func layoutLayeredGraph(
    _ diagram: MermaidDiagram,
    maxWidth: Float
  ) -> MermaidScene {
    _ = maxWidth
    let nodes = diagram.nodes
    guard !nodes.isEmpty else {
      return MermaidScene(kind: diagram.kind, title: diagram.title, width: 0, height: 0)
    }
    let indexByID = Dictionary(
      nodes.enumerated().map { ($0.element.id, $0.offset) },
      uniquingKeysWith: { first, _ in first }
    )
    let backEdges = detectBackEdges(
      nodeCount: nodes.count,
      edges: diagram.edges,
      indexByID: indexByID
    )
    let ranks = assignRanks(
      nodeCount: nodes.count,
      edges: diagram.edges,
      indexByID: indexByID,
      backEdges: backEdges
    )
    let layers = orderLayers(
      nodeCount: nodes.count,
      ranks: ranks,
      edges: diagram.edges,
      indexByID: indexByID,
      backEdges: backEdges
    )
    let isHorizontal = diagram.direction == .leftToRight || diagram.direction == .rightToLeft
    let isReversed = diagram.direction == .bottomToTop || diagram.direction == .rightToLeft
    let positioned = placeLayeredNodes(
      nodes: nodes,
      layers: layers,
      isHorizontal: isHorizontal,
      isReversed: isReversed,
      titleOffset: diagram.title == nil ? 0 : 28
    )
    let groups = computeSubgraphGroups(subgraphs: diagram.subgraphs, rectByID: positioned.rectByID)
    let edges = routeLayeredEdges(
      edges: diagram.edges,
      backEdges: backEdges,
      rectByID: positioned.rectByID,
      isHorizontal: isHorizontal
    )
    let labels = makeTitleLabels(title: diagram.title, width: positioned.width)
    return MermaidScene(
      kind: diagram.kind,
      title: diagram.title,
      width: positioned.width,
      height: positioned.height,
      nodes: positioned.layoutNodes,
      edges: edges,
      groups: groups,
      labels: labels
    )
  }

  internal static func makeTitleLabels(title: String?, width: Float) -> [MermaidLayoutLabel] {
    guard let title, !title.isEmpty else { return [] }
    return [
      MermaidLayoutLabel(
        text: title,
        position: SIMD2(width * 0.5, 16),
        fontSize: 13.5,
        isBold: true,
        centered: true
      )
    ]
  }

  /// Iterative 3-color DFS detecting back-edges to break cycles safely without recursion overflow.
  private static func detectBackEdges(
    nodeCount: Int,
    edges: [MermaidEdge],
    indexByID: [String: Int]
  ) -> Set<Int> {
    var adjacency = [[(to: Int, edgeIdx: Int)]](repeating: [], count: nodeCount)
    for (edgeIdx, edge) in edges.enumerated() {
      if let u = indexByID[edge.from], let v = indexByID[edge.to] {
        adjacency[u].append((v, edgeIdx))
      }
    }
    var color = [UInt8](repeating: 0, count: nodeCount)
    var backEdges: Set<Int> = []

    for start in 0..<nodeCount where color[start] == 0 {
      var stack: [(node: Int, nextChild: Int)] = [(start, 0)]
      color[start] = 1
      while !stack.isEmpty {
        let topIdx = stack.count - 1
        let u = stack[topIdx].node
        let childPos = stack[topIdx].nextChild
        if childPos < adjacency[u].count {
          stack[topIdx].nextChild = childPos + 1
          let (v, eIdx) = adjacency[u][childPos]
          if color[v] == 1 {
            backEdges.insert(eIdx)
          } else if color[v] == 0 {
            color[v] = 1
            stack.append((v, 0))
          }
        } else {
          color[u] = 2
          _ = stack.popLast()
        }
      }
    }
    return backEdges
  }

  /// Kahn topological longest-path rank assignment on the cycle-free forward DAG.
  private static func assignRanks(
    nodeCount: Int,
    edges: [MermaidEdge],
    indexByID: [String: Int],
    backEdges: Set<Int>
  ) -> [Int] {
    var outgoing = [[Int]](repeating: [], count: nodeCount)
    var inDegree = [Int](repeating: 0, count: nodeCount)
    for (idx, edge) in edges.enumerated() where !backEdges.contains(idx) {
      guard let u = indexByID[edge.from], let v = indexByID[edge.to], u != v else { continue }
      outgoing[u].append(v)
      inDegree[v] += 1
    }
    var ranks = [Int](repeating: 0, count: nodeCount)
    var queue = (0..<nodeCount).filter { inDegree[$0] == 0 }
    var head = 0
    while head < queue.count {
      let u = queue[head]
      head += 1
      for v in outgoing[u] {
        if ranks[v] < ranks[u] + 1 { ranks[v] = ranks[u] + 1 }
        inDegree[v] -= 1
        if inDegree[v] == 0 { queue.append(v) }
      }
    }
    return ranks
  }

  private static func orderLayers(
    nodeCount: Int,
    ranks: [Int],
    edges: [MermaidEdge],
    indexByID: [String: Int],
    backEdges: Set<Int>
  ) -> [[Int]] {
    var layers = [[Int]](repeating: [], count: (ranks.max() ?? 0) + 1)
    for i in 0..<nodeCount { layers[ranks[i]].append(i) }
    var preds = [[Int]](repeating: [], count: nodeCount)
    for (idx, edge) in edges.enumerated() where !backEdges.contains(idx) {
      if let u = indexByID[edge.from], let v = indexByID[edge.to], u != v {
        preds[v].append(u)
      }
    }
    var posInLayer = [Int](repeating: 0, count: nodeCount)
    for layerIdx in 0..<layers.count {
      if layerIdx > 0 && layers[layerIdx].count > 1 {
        layers[layerIdx].sort { a, b in
          let ba = barycenter(of: a, preds: preds, posInLayer: posInLayer)
          let bb = barycenter(of: b, preds: preds, posInLayer: posInLayer)
          return ba == bb ? a < b : ba < bb
        }
      }
      for (pos, nodeIdx) in layers[layerIdx].enumerated() { posInLayer[nodeIdx] = pos }
    }
    return layers
  }

  private static func barycenter(of node: Int, preds: [[Int]], posInLayer: [Int]) -> Double {
    let list = preds[node]
    guard !list.isEmpty else { return Double(node) }
    var sum = 0.0
    for p in list { sum += Double(posInLayer[p]) }
    return sum / Double(list.count)
  }
}

extension MermaidLayout {
  // MARK: - Layered Placement & Edge Routing

  private struct PlacedLayerResult {
    let layoutNodes: [MermaidLayoutNode]
    let rectByID: [String: MermaidRect]
    let width: Float
    let height: Float
  }

  private static func placeLayeredNodes(
    nodes: [MermaidNode],
    layers: [[Int]],
    isHorizontal: Bool,
    isReversed: Bool,
    titleOffset: Float
  ) -> PlacedLayerResult {
    let sizes = nodes.map(MermaidLayoutGeometry.estimateNodeSize)
    let pad: Float = 24
    let layerGap: Float = isHorizontal ? 68 : 54
    let siblingGap: Float = 26
    let orderedLayers = isReversed ? Array(layers.reversed()) : layers

    let spans = orderedLayers.map { layer -> (primary: Float, secondary: Float) in
      var maxP: Float = 0
      var sumS: Float = 0
      for (idx, nodeIdx) in layer.enumerated() {
        let s = sizes[nodeIdx]
        maxP = max(maxP, isHorizontal ? s.x : s.y)
        sumS += isHorizontal ? s.y : s.x
        if idx > 0 { sumS += siblingGap }
      }
      return (maxP, sumS)
    }

    let maxSecondary = spans.map(\.secondary).max() ?? 100
    var rects = [MermaidRect](repeating: .zero, count: nodes.count)
    var primaryCursor = pad + (isHorizontal ? 0 : titleOffset)

    for (lIdx, layer) in orderedLayers.enumerated() {
      let span = spans[lIdx]
      var secCursor = pad + (isHorizontal ? titleOffset : 0) + (maxSecondary - span.secondary) * 0.5
      for nodeIdx in layer {
        let size = sizes[nodeIdx]
        if isHorizontal {
          let x = primaryCursor + (span.primary - size.x) * 0.5
          rects[nodeIdx] = MermaidRect(x: x, y: secCursor, width: size.x, height: size.y)
          secCursor += size.y + siblingGap
        } else {
          let y = primaryCursor + (span.primary - size.y) * 0.5
          rects[nodeIdx] = MermaidRect(x: secCursor, y: y, width: size.x, height: size.y)
          secCursor += size.x + siblingGap
        }
      }
      primaryCursor += span.primary + layerGap
    }

    let primaryTotal = max(primaryCursor - layerGap + pad, 120)
    let secondaryTotal = max(maxSecondary + pad * 2 + (isHorizontal ? titleOffset : 0), 120)
    var layoutNodes: [MermaidLayoutNode] = []
    var rectByID: [String: MermaidRect] = [:]
    layoutNodes.reserveCapacity(nodes.count)
    for (idx, node) in nodes.enumerated() {
      rectByID[node.id] = rects[idx]
      layoutNodes.append(
        MermaidLayoutNode(
          id: node.id,
          label: node.label,
          shape: node.shape,
          rect: rects[idx],
          members: node.members,
          colorIndex: idx % 6,
          depth: node.depth
        )
      )
    }
    return PlacedLayerResult(
      layoutNodes: layoutNodes,
      rectByID: rectByID,
      width: isHorizontal ? primaryTotal : secondaryTotal,
      height: isHorizontal ? secondaryTotal : primaryTotal
    )
  }

  private static func computeSubgraphGroups(
    subgraphs: [MermaidSubgraph],
    rectByID: [String: MermaidRect]
  ) -> [MermaidLayoutGroup] {
    var groups: [MermaidLayoutGroup] = []
    for sg in subgraphs {
      var minX = Float.greatestFiniteMagnitude
      var minY = Float.greatestFiniteMagnitude
      var maxX = -Float.greatestFiniteMagnitude
      var maxY = -Float.greatestFiniteMagnitude
      var found = false
      for id in sg.nodeIDs {
        guard let rect = rectByID[id] else { continue }
        minX = min(minX, rect.x)
        minY = min(minY, rect.y)
        maxX = max(maxX, rect.x + rect.width)
        maxY = max(maxY, rect.y + rect.height)
        found = true
      }
      guard found else { continue }
      let box = MermaidRect(
        x: max(minX - 12, 4),
        y: max(minY - 24, 4),
        width: max((maxX - minX) + 24, 40),
        height: max((maxY - minY) + 36, 40)
      )
      groups.append(MermaidLayoutGroup(id: sg.id, title: sg.title, rect: box))
    }
    return groups
  }

  private static func routeLayeredEdges(
    edges: [MermaidEdge],
    backEdges: Set<Int>,
    rectByID: [String: MermaidRect],
    isHorizontal: Bool
  ) -> [MermaidLayoutEdge] {
    var result: [MermaidLayoutEdge] = []
    result.reserveCapacity(edges.count)
    for (idx, edge) in edges.enumerated() {
      guard let fromRect = rectByID[edge.from], let toRect = rectByID[edge.to] else { continue }
      let (points, labelPos) = routedEdgePoints(
        fromRect: fromRect,
        toRect: toRect,
        isSelfLoop: edge.from == edge.to,
        isBackEdge: backEdges.contains(idx),
        isHorizontal: isHorizontal
      )
      result.append(
        MermaidLayoutEdge(
          fromID: edge.from,
          toID: edge.to,
          points: points,
          label: edge.label,
          labelPosition: edge.label == nil ? nil : labelPos,
          style: edge.style,
          hasArrow: edge.hasArrow
        )
      )
    }
    return result
  }

  private static func routedEdgePoints(
    fromRect: MermaidRect,
    toRect: MermaidRect,
    isSelfLoop: Bool,
    isBackEdge: Bool,
    isHorizontal: Bool
  ) -> ([SIMD2<Float>], SIMD2<Float>) {
    if isSelfLoop {
      let right = fromRect.x + fromRect.width
      let midY = fromRect.y + fromRect.height * 0.5
      let pts = [
        SIMD2(right, midY - 6),
        SIMD2(right + 26, midY - 18),
        SIMD2(right + 26, midY + 18),
        SIMD2(right, midY + 6),
      ]
      return (pts, SIMD2(right + 32, midY))
    }
    let c1 = MermaidLayoutGeometry.center(of: fromRect)
    let c2 = MermaidLayoutGeometry.center(of: toRect)
    let start = MermaidLayoutGeometry.boundaryAnchor(from: fromRect, toward: c2)
    let end = MermaidLayoutGeometry.boundaryAnchor(from: toRect, toward: c1)
    if isBackEdge {
      let bend =
        isHorizontal
        ? SIMD2((start.x + end.x) * 0.5, min(start.y, end.y) - 34)
        : SIMD2(max(start.x, end.x) + 34, (start.y + end.y) * 0.5)
      return ([start, bend, end], bend)
    }
    let mid = SIMD2((start.x + end.x) * 0.5, (start.y + end.y) * 0.5 - 8)
    return ([start, end], mid)
  }
}
