extension MermaidLayout {
  // MARK: - Sequence Diagram Layout

  internal static func layoutSequence(_ diagram: MermaidDiagram, maxWidth: Float) -> MermaidScene {
    let participants = diagram.nodes
    guard !participants.isEmpty else {
      return MermaidScene(kind: .sequence, title: diagram.title, width: 0, height: 0)
    }
    let pad: Float = 24
    let topY: Float = diagram.title == nil ? pad : pad + 26
    let headerH: Float = 34
    let placed = placeSequenceHeaders(
      participants: participants,
      pad: pad,
      topY: topY,
      headerH: headerH,
      maxWidth: maxWidth
    )
    var layoutNodes = placed.nodes
    var rowY = topY + headerH + 26
    let layoutEdges = placeSequenceMessages(
      edges: diagram.edges,
      notes: diagram.notes,
      centerByID: placed.centerByID,
      rowY: &rowY,
      into: &layoutNodes
    )
    appendNotes(
      forMessageIndex: diagram.edges.count,
      notes: diagram.notes,
      centerByID: placed.centerByID,
      rowY: &rowY,
      into: &layoutNodes
    )
    let bottomY = max(rowY + 14, topY + headerH + 64)
    let lifelines = participants.enumerated().map { idx, node in
      MermaidLifeline(
        participantID: node.id,
        x: placed.colCenters[idx],
        topY: topY + headerH,
        bottomY: bottomY
      )
    }
    return MermaidScene(
      kind: .sequence,
      title: diagram.title,
      width: placed.sceneWidth,
      height: bottomY + pad,
      nodes: layoutNodes,
      edges: layoutEdges,
      lifelines: lifelines,
      labels: makeTitleLabels(title: diagram.title, width: placed.sceneWidth)
    )
  }

  private static func placeSequenceHeaders(
    participants: [MermaidNode],
    pad: Float,
    topY: Float,
    headerH: Float,
    maxWidth: Float
  ) -> (
    nodes: [MermaidLayoutNode],
    colCenters: [Float],
    centerByID: [String: Float],
    sceneWidth: Float
  ) {
    let minColGap: Float = 28
    let sizes = participants.map(MermaidLayoutGeometry.estimateNodeSize)
    var colCenters: [Float] = []
    var cursorX = pad
    for size in sizes {
      colCenters.append(cursorX + size.x * 0.5)
      cursorX += size.x + minColGap
    }
    let rawWidth = max(cursorX - minColGap + pad, 200)
    let sceneWidth = max(rawWidth, min(maxWidth, rawWidth))
    var centerByID: [String: Float] = [:]
    var layoutNodes: [MermaidLayoutNode] = []
    for (idx, node) in participants.enumerated() {
      let size = sizes[idx]
      let cx = colCenters[idx]
      centerByID[node.id] = cx
      let rect = MermaidRect(x: cx - size.x * 0.5, y: topY, width: size.x, height: headerH)
      layoutNodes.append(
        MermaidLayoutNode(
          id: node.id,
          label: node.label,
          shape: .participant,
          rect: rect,
          colorIndex: idx % 6
        )
      )
    }
    return (layoutNodes, colCenters, centerByID, sceneWidth)
  }

  private static func placeSequenceMessages(
    edges: [MermaidEdge],
    notes: [MermaidSequenceNote],
    centerByID: [String: Float],
    rowY: inout Float,
    into layoutNodes: inout [MermaidLayoutNode]
  ) -> [MermaidLayoutEdge] {
    var layoutEdges: [MermaidLayoutEdge] = []
    for (msgIdx, edge) in edges.enumerated() {
      appendNotes(
        forMessageIndex: msgIdx,
        notes: notes,
        centerByID: centerByID,
        rowY: &rowY,
        into: &layoutNodes
      )
      guard let fromX = centerByID[edge.from], let toX = centerByID[edge.to] else { continue }
      if edge.from == edge.to {
        let loopW: Float = 36
        let pts = [
          SIMD2(fromX, rowY),
          SIMD2(fromX + loopW, rowY),
          SIMD2(fromX + loopW, rowY + 20),
          SIMD2(fromX, rowY + 20),
        ]
        layoutEdges.append(
          MermaidLayoutEdge(
            fromID: edge.from,
            toID: edge.to,
            points: pts,
            label: edge.label,
            labelPosition: edge.label == nil ? nil : SIMD2(fromX + loopW + 6, rowY + 8),
            style: edge.style,
            hasArrow: edge.hasArrow
          )
        )
        rowY += 42
      } else {
        layoutEdges.append(
          MermaidLayoutEdge(
            fromID: edge.from,
            toID: edge.to,
            points: [SIMD2(fromX, rowY), SIMD2(toX, rowY)],
            label: edge.label,
            labelPosition: edge.label == nil ? nil : SIMD2((fromX + toX) * 0.5, rowY - 10),
            style: edge.style,
            hasArrow: edge.hasArrow
          )
        )
        rowY += 36
      }
    }
    return layoutEdges
  }

  private static func appendNotes(
    forMessageIndex index: Int,
    notes: [MermaidSequenceNote],
    centerByID: [String: Float],
    rowY: inout Float,
    into nodes: inout [MermaidLayoutNode]
  ) {
    for (nIdx, note) in notes.enumerated() where note.afterMessageIndex == index {
      let xs = note.participantIDs.compactMap { centerByID[$0] }
      guard let minX = xs.min(), let maxX = xs.max() else { continue }
      let midX = (minX + maxX) * 0.5
      let width = max(Float(note.text.count) * 6.8 + 24, (maxX - minX) + 48)
      let clampedW = min(max(width, 90), 220)
      let rect = MermaidRect(
        x: max(midX - clampedW * 0.5, 12),
        y: rowY - 12,
        width: clampedW,
        height: 26
      )
      nodes.append(
        MermaidLayoutNode(
          id: "__note_\(index)_\(nIdx)",
          label: note.text,
          shape: .rect,
          rect: rect,
          colorIndex: 4
        )
      )
      rowY += 34
    }
  }
}
