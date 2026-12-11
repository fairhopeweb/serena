import SerenaCore
import SerenaMermaid
import Testing

@Suite("Phase 41 — SerenaMermaid Blocker Regression Tests")
struct SerenaMermaidRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Blocker 6: Adversarial Gantt durations and non-finite tasks never trap or yield NaN")
  func adversarialGanttDurationsAndNonFiniteTasks() {
    let parsed = MermaidParser.parse("gantt\n  A : 1e20d\n  B : 1e308w\n")
    #expect(parsed.kind == .gantt)
    #expect(parsed.ganttTasks.count == 2)
    let scene = MermaidLayout.layout(parsed)
    assertFiniteGanttScene(scene, expectedBars: 2)

    let hostile = MermaidDiagram(
      kind: .gantt,
      ganttTasks: [
        MermaidGanttTask(
          id: "bad-1",
          title: "Hostile",
          section: "S",
          startDay: .nan,
          durationDays: .infinity
        ),
        MermaidGanttTask(
          id: "bad-2",
          title: "Overflow",
          section: "S",
          startDay: 1e300,
          durationDays: 1e300
        ),
      ]
    )
    let hostileScene = MermaidLayout.layout(hostile)
    assertFiniteGanttScene(hostileScene, expectedBars: 2)
  }

  @Test("Blocker 7: Mindmap prevents overlaps, negative y, cycle drops, and deep stack overflow")
  func mindmapOverlapCircleDepthAndCycles() {
    let longLabels = """
      mindmap
        root(ParentWithThirtyCharacterLabel1)
          ChildWithThirtyCharacterLabelA
          ChildWithThirtyCharacterLabelB
      """
    let longScene = MermaidLayout.layout(MermaidParser.parse(longLabels))
    #expect(longScene.nodes.count == 3)
    assertAllNodesPositiveAndDisjoint(longScene.nodes)

    // .circle parent with a single short child must keep y >= 0 and stay disjoint.
    let circleParent = MermaidDiagram(
      kind: .mindmap,
      nodes: [
        MermaidNode(id: "p", label: "CircularParent", shape: .circle, depth: 0, order: 0),
        MermaidNode(id: "c", label: "Child", shape: .mindmapNode, depth: 1, order: 1),
      ],
      edges: [MermaidEdge(from: "p", to: "c", hasArrow: false)]
    )
    let circleScene = MermaidLayout.layout(circleParent)
    #expect(circleScene.nodes.count == 2)
    assertAllNodesPositiveAndDisjoint(circleScene.nodes)

    // 512-deep linear mindmap must lay out iteratively without stack overflow.
    var deepNodes: [MermaidNode] = []
    var deepEdges: [MermaidEdge] = []
    for i in 0..<512 {
      deepNodes.append(
        MermaidNode(id: "n\(i)", label: "N\(i)", shape: .mindmapNode, depth: i, order: i))
      if i > 0 {
        deepEdges.append(MermaidEdge(from: "n\(i - 1)", to: "n\(i)", hasArrow: false))
      }
    }
    let deepScene = MermaidLayout.layout(
      MermaidDiagram(kind: .mindmap, nodes: deepNodes, edges: deepEdges)
    )
    #expect(deepScene.nodes.count == 512)
    assertAllNodesPositiveAndDisjoint(deepScene.nodes)

    // Pure cycle with no in-degree-0 root must still place every node with positive disjoint rects.
    let cyclic = MermaidDiagram(
      kind: .mindmap,
      nodes: [
        MermaidNode(id: "a", label: "Alpha", shape: .mindmapNode, depth: 0, order: 0),
        MermaidNode(id: "b", label: "Beta", shape: .mindmapNode, depth: 1, order: 1),
        MermaidNode(id: "c", label: "Gamma", shape: .mindmapNode, depth: 2, order: 2),
      ],
      edges: [
        MermaidEdge(from: "a", to: "b", hasArrow: false),
        MermaidEdge(from: "b", to: "c", hasArrow: false),
        MermaidEdge(from: "c", to: "a", hasArrow: false),
      ]
    )
    let cyclicScene = MermaidLayout.layout(cyclic)
    #expect(cyclicScene.nodes.count == 3)
    assertAllNodesPositiveAndDisjoint(cyclicScene.nodes)
  }

  @Test(
    "Blocker 8: Duplicate IDs, 100 KB DoS lines, 4096 notes, and sparse gitGraph lanes stay safe")
  func duplicateIDsLinearDoSAndBoundedCollections() {
    let dupNodes = [
      MermaidNode(id: "dup", label: "First", shape: .rect, order: 0),
      MermaidNode(id: "dup", label: "Second", shape: .rect, order: 1),
      MermaidNode(id: "other", label: "Other", shape: .rect, order: 2),
    ]
    let dupEdges = [MermaidEdge(from: "dup", to: "other")]
    let dupFlow = MermaidLayout.layout(
      MermaidDiagram(kind: .flowchart, nodes: dupNodes, edges: dupEdges)
    )
    #expect(dupFlow.width.isFinite && dupFlow.width > 0)
    #expect(dupFlow.nodes.count == 3)

    let dupMind = MermaidLayout.layout(
      MermaidDiagram(kind: .mindmap, nodes: dupNodes, edges: dupEdges)
    )
    #expect(dupMind.width.isFinite && dupMind.width > 0)
    #expect(dupMind.nodes.count == 3)

    // 100 KB single-line flowchart filled with "-- " and "subgraph x;" completes in linear time.
    let hugeArrows = "flowchart TD\nA " + String(repeating: "-- ", count: 35_000) + "B\n"
    let arrowDiag = MermaidParser.parse(hugeArrows)
    #expect(arrowDiag.wasTruncated)

    let hugeSubgraphs = "flowchart TD\n" + String(repeating: "subgraph x; ", count: 9_000) + "\n"
    let sgDiag = MermaidParser.parse(hugeSubgraphs)
    #expect(sgDiag.wasTruncated)
    #expect(sgDiag.subgraphs.count <= MermaidParser.maxNodes)

    // 4,096-line sequenceDiagram with Note over A: lines caps notes at maxEdges.
    var seqSrc = "sequenceDiagram\n"
    for i in 0..<4_096 {
      seqSrc += "  Note over A: note-\(i)\n"
    }
    let seqDiag = MermaidParser.parse(seqSrc)
    #expect(seqDiag.notes.count <= MermaidParser.maxEdges)
    #expect(seqDiag.wasTruncated)

    // Sparse gitGraph depth = 1_000_000 and many empty branches stay compact and bounded.
    let sparseGit = MermaidDiagram(
      kind: .gitGraph,
      nodes: [
        MermaidNode(id: "c1", label: "c1", shape: .gitCommit, subgraph: "main", depth: 0, order: 0),
        MermaidNode(
          id: "c2",
          label: "c2",
          shape: .gitCommit,
          subgraph: "far",
          depth: 1_000_000,
          order: 1
        ),
      ],
      edges: [MermaidEdge(from: "c1", to: "c2", hasArrow: false)]
    )
    let sparseScene = MermaidLayout.layout(sparseGit)
    #expect(sparseScene.height.isFinite && sparseScene.height < 400)
    #expect(sparseScene.labels.count == 4)

    var manyBranches = "gitGraph\n  commit id: \"c0\"\n"
    for i in 0..<1_000 {
      manyBranches += "  branch b\(i)\n"
    }
    manyBranches += "  commit id: \"c1\"\n"
    let branchDiag = MermaidParser.parse(manyBranches)
    #expect(branchDiag.wasTruncated)
    let branchScene = MermaidLayout.layout(branchDiag)
    #expect(branchScene.height.isFinite && branchScene.height < 400)
  }

  @Test("Pie layout stacks legend cleanly below chart on narrow maxWidth without clipping")
  func pieLegendNarrowAndWideWidths() {
    let pie = MermaidParser.parse("pie\n  \"Alpha\" : 60\n  \"Beta\" : 40\n")
    let narrow = MermaidLayout.layout(pie, maxWidth: 260)
    #expect(narrow.width.isFinite && narrow.height.isFinite)
    for label in narrow.labels {
      #expect(label.position.x >= 0 && label.position.x < narrow.width)
      #expect(label.position.y >= 0 && label.position.y < narrow.height)
    }
    // Stacked below pie circle so legend y > center.y + radius.
    if let slice = narrow.slices.first, let firstLegend = narrow.labels.first {
      #expect(firstLegend.position.y > slice.center.y + slice.radius)
    }

    let medium = MermaidLayout.layout(pie, maxWidth: 360)
    #expect(medium.width >= 300)
    for label in medium.labels {
      #expect(label.position.x + 40 <= medium.width)
    }
  }

  private func assertFiniteGanttScene(_ scene: MermaidScene, expectedBars: Int) {
    #expect(scene.bars.count == expectedBars)
    #expect(scene.width.isFinite && scene.width > 0)
    #expect(scene.height.isFinite && scene.height > 0)
    for bar in scene.bars {
      #expect(bar.rect.x.isFinite && bar.rect.y.isFinite)
      #expect(bar.rect.width.isFinite && bar.rect.width > 0)
      #expect(bar.rect.height.isFinite && bar.rect.height > 0)
    }
    for label in scene.labels {
      #expect(label.position.x.isFinite && label.position.y.isFinite)
    }
  }

  private func assertAllNodesPositiveAndDisjoint(_ nodes: [MermaidLayoutNode]) {
    for node in nodes {
      #expect(node.rect.x.isFinite && node.rect.x >= 0)
      #expect(node.rect.y.isFinite && node.rect.y >= 0)
      #expect(node.rect.width.isFinite && node.rect.width > 0)
      #expect(node.rect.height.isFinite && node.rect.height > 0)
    }
    for i in 0..<nodes.count {
      for j in (i + 1)..<nodes.count {
        let a = nodes[i].rect
        let b = nodes[j].rect
        let separatedX = (a.x + a.width <= b.x + 0.5) || (b.x + b.width <= a.x + 0.5)
        let separatedY = (a.y + a.height <= b.y + 0.5) || (b.y + b.height <= a.y + 0.5)
        #expect(separatedX || separatedY)
      }
    }
  }
}
