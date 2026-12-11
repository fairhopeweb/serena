import SerenaA11y
import SerenaCore
import SerenaMermaid
import SerenaRuntime
import SerenaUI
import Testing

@Suite("Phase 41 — Streaming SerenaMermaid Engine")
struct SerenaMermaidTests {
  init() { ensureTestGPUBackendRegistered() }

  private static let allTenSamples: [(kind: MermaidDiagramKind, source: String)] = [
    (
      .flowchart,
      """
      flowchart LR
        subgraph Pipeline [Build Pipeline]
          A[Start] --> B(Parse)
          B -->|ok| C{Valid?}
          C ==>|yes| D([Emit])
          C -.->|retry| B
          D --> E((Done))
        end
      """
    ),
    (
      .sequence,
      """
      sequenceDiagram
        participant U as User
        actor S as Server
        U->>S: Request /api
        Note over U,S: TLS 1.3 handshake
        S-->>U: 200 OK
        S->>S: Audit log
      """
    ),
    (
      .state,
      """
      stateDiagram-v2
        [*] --> Idle
        Idle --> Running : start
        Running --> Paused : pause
        Paused --> Running : resume
        Running --> [*]
      """
    ),
    (
      .classDiagram,
      """
      classDiagram
        class Widget {
          +String id
          +render()
        }
        class Button {
          +String title
          +press()
        }
        Widget <|-- Button : inherits
        Button *-- Icon : contains
      """
    ),
    (
      .erDiagram,
      """
      erDiagram
        CUSTOMER {
          int id
          string email
        }
        ORDER {
          int id
          float total
        }
        CUSTOMER ||--o{ ORDER : places
      """
    ),
    (
      .pie,
      """
      pie showData
        title Frame Budget Breakdown
        "Layout" : 25
        "Render" : 45.5
        "Text" : 19.5
        "Idle" : 10
      """
    ),
    (
      .gantt,
      """
      gantt
        title Release Schedule
        dateFormat YYYY-MM-DD
        section Core
        Parser :done, p1, 2026-01-01, 4d
        Layout :active, p2, after p1, 5d
        section QA
        Ship :crit, milestone, after p2, 1d
      """
    ),
    (
      .mindmap,
      """
      mindmap
        root((Serena))
          Rendering
            Metal
            WebGPU
          Widgets
            Markdown
            Mermaid
      """
    ),
    (
      .timeline,
      """
      timeline
        title Serena Milestones
        2025 : Core ABI : Layout Engine
        2026 : Metal Backend
             : Streaming Mermaid
      """
    ),
    (
      .gitGraph,
      """
      gitGraph
        commit id: "init"
        branch feature
        checkout feature
        commit id: "feat-1"
        checkout main
        commit id: "hotfix" tag: "v0.9"
        merge feature id: "merge-1"
      """
    ),
  ]

  @Test("Parses and lays out all 10 Mermaid diagram types with finite non-overlapping geometry")
  func parsesAndLaysOutAllTenDiagramTypes() {
    for sample in Self.allTenSamples {
      let diagram = MermaidParser.parse(sample.source)
      #expect(diagram.kind == sample.kind)
      #expect(!diagram.isEmpty)
      #expect(diagram.isComplete)
      #expect(!diagram.wasTruncated)

      let scene = MermaidLayout.layout(diagram, maxWidth: 680)
      assertValidScene(scene, expectedKind: sample.kind)
    }

    let flow = MermaidParser.parse(Self.allTenSamples[0].source)
    #expect(flow.direction == .leftToRight)
    #expect(flow.subgraphs.count == 1)
    #expect(flow.nodes.count == 5)
    #expect(flow.edges.count == 5)
    let flowScene = MermaidLayout.layout(flow)
    #expect(flowScene.groups.count == 1)
    assertNoNodeOverlaps(flowScene.nodes)

    let pie = MermaidParser.parse(Self.allTenSamples[5].source)
    #expect(pie.showData)
    #expect(pie.pieItems.count == 4)
    let pieScene = MermaidLayout.layout(pie)
    #expect(pieScene.slices.count == 4)

    let gantt = MermaidParser.parse(Self.allTenSamples[6].source)
    #expect(gantt.ganttTasks.count == 3)
    let ganttScene = MermaidLayout.layout(gantt)
    #expect(ganttScene.bars.count == 3)
    #expect(ganttScene.bars[2].isMilestone)

    // Lowercase entity names starting or ending with 'o' are preserved intact.
    let erLower = MermaidParser.parse("erDiagram\n  foo ||--o{ order : owns\n")
    #expect(erLower.nodes.map(\.id) == ["foo", "order"])
    #expect(erLower.edges.count == 1)
  }

  @Test("Token-by-token streaming prefixes never crash or yield NaN or negative bounds")
  func streamingPrefixStabilityAcrossAllTenDiagrams() {
    for sample in Self.allTenSamples {
      let chars = Array(sample.source)
      var prefix = ""
      prefix.reserveCapacity(chars.count)
      for ch in chars {
        prefix.append(ch)
        let diagram = MermaidParser.parse(prefix)
        let scene = MermaidLayout.layout(diagram, maxWidth: 640)
        #expect(scene.width.isFinite && scene.width >= 0)
        #expect(scene.height.isFinite && scene.height >= 0)
        for node in scene.nodes {
          #expect(node.rect.x.isFinite && node.rect.y.isFinite)
          #expect(node.rect.width.isFinite && node.rect.width > 0)
          #expect(node.rect.height.isFinite && node.rect.height > 0)
        }
        for edge in scene.edges {
          for pt in edge.points {
            #expect(pt.x.isFinite && pt.y.isFinite)
          }
        }
        for slice in scene.slices {
          #expect(slice.radius.isFinite && slice.radius > 0)
          #expect(slice.startAngle.isFinite && slice.endAngle.isFinite)
        }
        for bar in scene.bars {
          #expect(bar.rect.width.isFinite && bar.rect.width > 0)
          #expect(bar.rect.height.isFinite && bar.rect.height > 0)
        }
      }
    }
  }

  @Test("Bounded parser caps guard huge and cyclic adversarial inputs against OOM or hang")
  func adversarialCapGuardsAndCyclicGraphs() {
    var huge = "flowchart TD\n"
    for i in 0..<1_500 {
      huge += "  N\(i)[Node \(i)] --> N\((i + 1) % 1_500)\n"
    }
    let diagram = MermaidParser.parse(huge)
    #expect(diagram.nodes.count <= MermaidParser.maxNodes)
    #expect(diagram.edges.count <= MermaidParser.maxEdges)
    #expect(diagram.wasTruncated)

    let scene = MermaidLayout.layout(diagram)
    assertValidScene(scene, expectedKind: .flowchart)
    #expect(scene.nodes.count == diagram.nodes.count)

    // Dense mutual cycle stays cycle-safe with finite layout.
    let cyclic = """
      graph TD
        A --> B
        B --> C
        C --> A
        B --> A
        A --> A
      """
    let cyclicDiagram = MermaidParser.parse(cyclic)
    #expect(cyclicDiagram.nodes.count == 3)
    #expect(cyclicDiagram.edges.count == 5)
    let cyclicScene = MermaidLayout.layout(cyclicDiagram)
    assertValidScene(cyclicScene, expectedKind: .flowchart)
    assertNoNodeOverlaps(cyclicScene.nodes)
  }

  @Test("MermaidDiagramView renders cleanly inside SerenaAppHost across themes and diagram types")
  @AppActor
  func mermaidDiagramViewRendersInAppHost() async throws {
    for sample in Self.allTenSamples {
      let host = await SerenaAppHost.start(
        root: MermaidDiagramView(sample.source, maxWidth: 640).id("mermaid-root"),
        width: 720,
        height: 480,
        theme: .dark
      )
      _ = try await host.commitAndRender(at: 0.0)
      let imageNodes = host.semanticTree.nodes(withRole: .image)
      #expect(
        imageNodes.contains { node in
          let lbl = node.label ?? ""
          return lbl.contains("Mermaid") && lbl.contains(sample.kind.displayName)
        }
      )
      let desc = host.lowerDescriptor()
      #expect(hasNonEmptyCanvasPrimitives(desc))
    }

    // Empty/streaming incomplete input renders safe placeholder without crashing.
    let emptyHost = await SerenaAppHost.start(
      root: MermaidDiagramView("flowchart", maxWidth: 400),
      width: 480,
      height: 200,
      theme: .light
    )
    _ = try await emptyHost.commitAndRender(at: 0.0)
    #expect(!emptyHost.semanticTree.nodes(withRole: .image).isEmpty)
  }

  private func assertValidScene(_ scene: MermaidScene, expectedKind: MermaidDiagramKind) {
    #expect(scene.kind == expectedKind)
    #expect(!scene.isEmpty)
    #expect(scene.width.isFinite && scene.width > 0)
    #expect(scene.height.isFinite && scene.height > 0)
    for node in scene.nodes {
      #expect(node.rect.x.isFinite && node.rect.y.isFinite)
      #expect(node.rect.width.isFinite && node.rect.width > 0)
      #expect(node.rect.height.isFinite && node.rect.height > 0)
    }
    for edge in scene.edges {
      #expect(edge.points.count >= 2)
      for pt in edge.points {
        #expect(pt.x.isFinite && pt.y.isFinite)
      }
    }
  }

  private func assertNoNodeOverlaps(_ nodes: [MermaidLayoutNode]) {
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

  private func hasNonEmptyCanvasPrimitives(_ node: NodeDescriptor) -> Bool {
    if !node.visual.canvasPrimitives.isEmpty { return true }
    for child in node.children where hasNonEmptyCanvasPrimitives(child) {
      return true
    }
    return false
  }
}
