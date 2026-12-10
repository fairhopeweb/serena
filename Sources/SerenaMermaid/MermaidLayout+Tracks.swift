extension MermaidLayout {
  // MARK: - Timeline Layout

  internal static func layoutTimeline(_ diagram: MermaidDiagram, maxWidth: Float) -> MermaidScene {
    _ = maxWidth
    let periods = diagram.nodes
    guard !periods.isEmpty else {
      return MermaidScene(kind: .timeline, title: diagram.title, width: 0, height: 0)
    }
    let pad: Float = 24
    let topY: Float = pad + (diagram.title == nil ? 0 : 28)
    let colGap: Float = 24
    var cursorX = pad
    var maxY = topY + 60
    var layoutNodes: [MermaidLayoutNode] = []
    var layoutEdges: [MermaidLayoutEdge] = []
    var prevRect: MermaidRect?

    for (idx, period) in periods.enumerated() {
      let maxChars = max(period.label.count, period.members.map(\.count).max() ?? 0)
      let colW = MermaidLayoutGeometry.clamp(Float(maxChars) * 6.8 + 26, min: 104, max: 176)
      let pRect = MermaidRect(x: cursorX, y: topY, width: colW, height: 34)
      layoutNodes.append(
        MermaidLayoutNode(
          id: period.id,
          label: period.label,
          shape: .timelinePeriod,
          rect: pRect,
          colorIndex: idx % 6
        )
      )
      if let prev = prevRect {
        layoutEdges.append(
          MermaidLayoutEdge(
            fromID: periods[idx - 1].id,
            toID: period.id,
            points: [
              SIMD2(prev.x + prev.width, prev.y + prev.height * 0.5),
              SIMD2(pRect.x, pRect.y + pRect.height * 0.5),
            ],
            style: .solid,
            hasArrow: true
          )
        )
      }
      prevRect = pRect
      appendTimelineEvents(
        period: period,
        periodRect: pRect,
        colorIndex: idx % 6,
        maxY: &maxY,
        nodes: &layoutNodes,
        edges: &layoutEdges
      )
      cursorX += colW + colGap
    }

    let sceneWidth = max(cursorX - colGap + pad, 200)
    return MermaidScene(
      kind: .timeline,
      title: diagram.title,
      width: sceneWidth,
      height: maxY + pad,
      nodes: layoutNodes,
      edges: layoutEdges,
      labels: makeTitleLabels(title: diagram.title, width: sceneWidth)
    )
  }

  private static func appendTimelineEvents(
    period: MermaidNode,
    periodRect: MermaidRect,
    colorIndex: Int,
    maxY: inout Float,
    nodes: inout [MermaidLayoutNode],
    edges: inout [MermaidLayoutEdge]
  ) {
    var evY = periodRect.y + 50
    var stemTop = periodRect.y + periodRect.height
    let midX = periodRect.x + periodRect.width * 0.5
    for (eIdx, event) in period.members.enumerated() {
      let evRect = MermaidRect(x: periodRect.x, y: evY, width: periodRect.width, height: 30)
      let evID = "\(period.id)_ev_\(eIdx)"
      nodes.append(
        MermaidLayoutNode(
          id: evID,
          label: event,
          shape: .timelineEvent,
          rect: evRect,
          colorIndex: colorIndex
        )
      )
      edges.append(
        MermaidLayoutEdge(
          fromID: period.id,
          toID: evID,
          points: [SIMD2(midX, stemTop), SIMD2(midX, evY)],
          style: .dotted,
          hasArrow: false
        )
      )
      stemTop = evY + evRect.height
      evY += 40
      maxY = max(maxY, evY)
    }
  }
}

extension MermaidLayout {
  // MARK: - GitGraph Layout

  internal static func layoutGitGraph(_ diagram: MermaidDiagram, maxWidth: Float) -> MermaidScene {
    _ = maxWidth
    let commits = diagram.nodes
    guard !commits.isEmpty else {
      return MermaidScene(kind: .gitGraph, title: diagram.title, width: 0, height: 0)
    }
    let pad: Float = 24
    let branchColW: Float = 96
    let commitStepX: Float = 68
    let laneStepY: Float = 48
    let diameter: Float = 22

    let (laneRowByDepth, branchLabels) = buildGitBranchLabels(
      commits: commits,
      pad: pad,
      laneStepY: laneStepY,
      diameter: diameter
    )
    var labels = branchLabels
    var layoutNodes: [MermaidLayoutNode] = []
    var centerByID: [String: SIMD2<Float>] = [:]

    for (idx, commit) in commits.enumerated() {
      let rawLane = max(commit.depth, 0)
      let row = laneRowByDepth[rawLane] ?? 0
      let cx = pad + branchColW + Float(idx) * commitStepX + diameter * 0.5
      let cy = pad + Float(row) * laneStepY + diameter * 0.5
      if centerByID[commit.id] == nil {
        centerByID[commit.id] = SIMD2(cx, cy)
      }
      layoutNodes.append(
        MermaidLayoutNode(
          id: commit.id,
          label: commit.label,
          shape: .gitCommit,
          rect: MermaidRect(
            x: cx - diameter * 0.5,
            y: cy - diameter * 0.5,
            width: diameter,
            height: diameter
          ),
          colorIndex: row % 6,
          depth: row
        )
      )
      labels.append(
        MermaidLayoutLabel(
          text: commit.label,
          position: SIMD2(cx, cy + diameter * 0.5 + 11),
          fontSize: 10.0,
          isMuted: true,
          centered: true
        )
      )
    }

    let layoutEdges = buildGitEdges(edges: diagram.edges, centerByID: centerByID)
    let laneCount = max(laneRowByDepth.count, 1)
    let sceneWidth = max(pad * 2 + branchColW + Float(commits.count) * commitStepX, 240)
    let sceneHeight = max(pad * 2 + Float(laneCount) * laneStepY + 18, 100)
    return MermaidScene(
      kind: .gitGraph,
      title: diagram.title,
      width: sceneWidth,
      height: sceneHeight,
      nodes: layoutNodes,
      edges: layoutEdges,
      labels: labels
    )
  }

  private static func buildGitBranchLabels(
    commits: [MermaidNode],
    pad: Float,
    laneStepY: Float,
    diameter: Float
  ) -> (laneRowByDepth: [Int: Int], labels: [MermaidLayoutLabel]) {
    var branchNameByLane: [Int: String] = [:]
    for node in commits {
      let lane = max(node.depth, 0)
      if branchNameByLane[lane] == nil {
        branchNameByLane[lane] = node.subgraph ?? (lane == 0 ? "main" : "branch-\(lane)")
      }
    }
    let presentLanes = Array(branchNameByLane.keys.sorted().prefix(MermaidParser.maxNodes))
    var laneRowByDepth: [Int: Int] = [:]
    var labels: [MermaidLayoutLabel] = []
    labels.reserveCapacity(presentLanes.count)
    for (row, lane) in presentLanes.enumerated() {
      laneRowByDepth[lane] = row
      let y = pad + Float(row) * laneStepY + diameter * 0.5
      labels.append(
        MermaidLayoutLabel(
          text: branchNameByLane[lane] ?? "branch-\(lane)",
          position: SIMD2(pad + 14, y),
          fontSize: 11.5,
          isBold: true,
          swatchColorIndex: row % 6
        )
      )
    }
    return (laneRowByDepth, labels)
  }

  private static func buildGitEdges(
    edges: [MermaidEdge],
    centerByID: [String: SIMD2<Float>]
  ) -> [MermaidLayoutEdge] {
    var result: [MermaidLayoutEdge] = []
    for edge in edges {
      guard let p1 = centerByID[edge.from], let p2 = centerByID[edge.to] else { continue }
      let pts: [SIMD2<Float>]
      if abs(p1.y - p2.y) < 1 {
        pts = [p1, p2]
      } else {
        let midX = (p1.x + p2.x) * 0.5
        pts = [p1, SIMD2(midX, p1.y), SIMD2(midX, p2.y), p2]
      }
      result.append(
        MermaidLayoutEdge(
          fromID: edge.from,
          toID: edge.to,
          points: pts,
          style: edge.style,
          hasArrow: edge.hasArrow
        )
      )
    }
    return result
  }
}
