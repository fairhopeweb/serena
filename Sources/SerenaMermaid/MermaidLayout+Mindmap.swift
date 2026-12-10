extension MermaidLayout {
  // MARK: - Iterative, Cycle-Safe Mindmap Tree Layout

  private struct MindmapForest {
    var roots: [Int]
    var children: [[Int]]
    var depth: [Int]
    var maxDepth: Int
  }

  private struct MindmapStackFrame {
    let node: Int
    var nextChild: Int
    let subtreeMinY: Float
  }

  internal static func layoutMindmap(_ diagram: MermaidDiagram, maxWidth: Float) -> MermaidScene {
    _ = maxWidth
    let nodes = diagram.nodes
    guard !nodes.isEmpty else {
      return MermaidScene(kind: .mindmap, title: diagram.title, width: 0, height: 0)
    }
    let forest = buildMindmapForest(nodes: nodes, edges: diagram.edges)
    let sizes = nodes.map(MermaidLayoutGeometry.estimateNodeSize)
    let pad: Float = 24
    let colX = computeMindmapColumnX(forest: forest, sizes: sizes, pad: pad)
    let rects = placeMindmapForest(forest: forest, sizes: sizes, colX: colX, pad: pad)
    return assembleMindmapScene(diagram: diagram, rects: rects, pad: pad)
  }

  /// Builds an acyclic forest iteratively from `diagram.edges`, including cycle-only components.
  private static func buildMindmapForest(
    nodes: [MermaidNode],
    edges: [MermaidEdge]
  ) -> MindmapForest {
    let count = nodes.count
    let indexByID = Dictionary(
      nodes.enumerated().map { ($0.element.id, $0.offset) },
      uniquingKeysWith: { first, _ in first }
    )
    var adj = [[Int]](repeating: [], count: count)
    var hasIncoming = [Bool](repeating: false, count: count)
    for edge in edges {
      if let u = indexByID[edge.from], let v = indexByID[edge.to], u != v {
        adj[u].append(v)
        hasIncoming[v] = true
      }
    }

    var visited = [Bool](repeating: false, count: count)
    var treeKids = [[Int]](repeating: [], count: count)
    var depth = [Int](repeating: 0, count: count)
    var roots: [Int] = []
    var maxDepth = 0

    func traverseFrom(_ start: Int) {
      guard !visited[start] else { return }
      visited[start] = true
      depth[start] = 0
      roots.append(start)
      var stack: [(node: Int, edgePos: Int)] = [(start, 0)]
      while !stack.isEmpty {
        let topIdx = stack.count - 1
        let u = stack[topIdx].node
        let pos = stack[topIdx].edgePos
        if pos < adj[u].count {
          stack[topIdx].edgePos = pos + 1
          let v = adj[u][pos]
          if !visited[v] {
            visited[v] = true
            depth[v] = depth[u] + 1
            maxDepth = max(maxDepth, depth[v])
            treeKids[u].append(v)
            stack.append((v, 0))
          }
        } else {
          _ = stack.popLast()
        }
      }
    }

    for idx in 0..<count where !hasIncoming[idx] {
      traverseFrom(idx)
    }
    for idx in 0..<count where !visited[idx] {
      traverseFrom(idx)
    }
    return MindmapForest(roots: roots, children: treeKids, depth: depth, maxDepth: maxDepth)
  }

  private static func computeMindmapColumnX(
    forest: MindmapForest,
    sizes: [SIMD2<Float>],
    pad: Float
  ) -> [Float] {
    var maxWidthAtDepth = [Float](repeating: 84, count: forest.maxDepth + 1)
    for (idx, size) in sizes.enumerated() {
      let d = forest.depth[idx]
      maxWidthAtDepth[d] = max(maxWidthAtDepth[d], size.x)
    }
    var colX = [Float](repeating: pad, count: forest.maxDepth + 1)
    let colGap: Float = 44
    if forest.maxDepth >= 1 {
      for d in 1...forest.maxDepth {
        colX[d] = colX[d - 1] + maxWidthAtDepth[d - 1] + colGap
      }
    }
    return colX
  }

  /// Iterative post-order placement guaranteeing `y >= pad` and zero sibling/parent overlaps.
  private static func placeMindmapForest(
    forest: MindmapForest,
    sizes: [SIMD2<Float>],
    colX: [Float],
    pad: Float
  ) -> [MermaidRect] {
    let count = sizes.count
    var rects = [MermaidRect](repeating: .zero, count: count)
    var centerY = [Float](repeating: pad, count: count)
    let rowGap: Float = 16
    var nextLeafY = pad

    for root in forest.roots {
      var stack: [MindmapStackFrame] = [
        MindmapStackFrame(node: root, nextChild: 0, subtreeMinY: nextLeafY)
      ]
      while !stack.isEmpty {
        let topIdx = stack.count - 1
        let u = stack[topIdx].node
        let kids = forest.children[u]
        if stack[topIdx].nextChild < kids.count {
          let kid = kids[stack[topIdx].nextChild]
          stack[topIdx].nextChild += 1
          stack.append(MindmapStackFrame(node: kid, nextChild: 0, subtreeMinY: nextLeafY))
          continue
        }
        let frame = stack.removeLast()
        let size = sizes[u]
        let x = colX[forest.depth[u]]
        if kids.isEmpty {
          let y = max(pad, nextLeafY)
          rects[u] = MermaidRect(x: x, y: y, width: size.x, height: size.y)
          centerY[u] = y + size.y * 0.5
          nextLeafY = y + size.y + rowGap
        } else {
          let firstC = centerY[kids[0]]
          let lastC = centerY[kids[kids.count - 1]]
          let idealY = (firstC + lastC) * 0.5 - size.y * 0.5
          let y = max(frame.subtreeMinY, max(pad, idealY))
          rects[u] = MermaidRect(x: x, y: y, width: size.x, height: size.y)
          centerY[u] = y + size.y * 0.5
          nextLeafY = max(nextLeafY, y + size.y + rowGap)
        }
      }
    }
    return rects
  }

  private static func assembleMindmapScene(
    diagram: MermaidDiagram,
    rects: [MermaidRect],
    pad: Float
  ) -> MermaidScene {
    var maxX: Float = 200
    var maxY: Float = 120
    var layoutNodes: [MermaidLayoutNode] = []
    var rectByID: [String: MermaidRect] = [:]
    for (idx, node) in diagram.nodes.enumerated() {
      let r = rects[idx]
      if rectByID[node.id] == nil { rectByID[node.id] = r }
      maxX = max(maxX, r.x + r.width + pad)
      maxY = max(maxY, r.y + r.height + pad)
      layoutNodes.append(
        MermaidLayoutNode(
          id: node.id,
          label: node.label,
          shape: node.shape,
          rect: r,
          colorIndex: abs(node.depth) % 6,
          depth: node.depth
        )
      )
    }
    var layoutEdges: [MermaidLayoutEdge] = []
    for edge in diagram.edges {
      guard let r1 = rectByID[edge.from], let r2 = rectByID[edge.to] else { continue }
      let p1 = SIMD2(r1.x + r1.width, r1.y + r1.height * 0.5)
      let p2 = SIMD2(r2.x, r2.y + r2.height * 0.5)
      let midX = (p1.x + p2.x) * 0.5
      layoutEdges.append(
        MermaidLayoutEdge(
          fromID: edge.from,
          toID: edge.to,
          points: [p1, SIMD2(midX, p1.y), SIMD2(midX, p2.y), p2],
          style: .solid,
          hasArrow: false
        )
      )
    }
    return MermaidScene(
      kind: .mindmap,
      title: diagram.title,
      width: maxX,
      height: maxY,
      nodes: layoutNodes,
      edges: layoutEdges
    )
  }
}
