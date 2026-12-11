import SerenaA11y
import SerenaCore
import SerenaKit
import SerenaRuntime
import SerenaUI
import Testing

@Suite("Phase 41 — MarkdownView Mermaid Block Integration")
struct Phase41MarkdownMermaidTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("MarkdownView renders mermaid fences as MermaidDiagramView and swift fences as CodeView")
  @AppActor
  func markdownViewDispatchesMermaidAndCodeFences() async throws {
    let document = """
      # Architecture

      ```mermaid
      flowchart LR
        Client[Client App] --> API(Gateway)
        API --> DB[(Database)]
      ```

      ```swift
      let answer = 42
      ```
      """

    let host = await SerenaAppHost.start(
      root: MarkdownView(document, keyPrefix: "p41-md"),
      width: 680,
      height: 520,
      theme: .dark
    )
    _ = try await host.commitAndRender(at: 0.0)

    let desc = host.lowerDescriptor()
    let mermaidNode = try #require(findDescriptor(desc, key: "p41-md.mermaid.1"))
    #expect(hasCanvasPrimitives(mermaidNode))

    let codeNode = try #require(findDescriptor(desc, key: "p41-md.codeblock.2"))
    #expect(containsText(codeNode, substring: "let answer = 42"))
    #expect(!containsText(mermaidNode, substring: "flowchart LR"))

    let imageSemantics = host.semanticTree.nodes(withRole: .image)
    #expect(imageSemantics.contains { ($0.label ?? "").contains("Mermaid Flowchart diagram") })
  }

  @Test("MarkdownView handles uppercase MERMAID info string and empty streaming fallback")
  @AppActor
  func markdownViewCaseInsensitiveAndEmptyMermaidFallback() async throws {
    let document = """
      ```  MERMAID  
      pie title Distribution
        "A" : 60
        "B" : 40
      ```

      ```mermaid
      ```
      """

    let host = await SerenaAppHost.start(
      root: MarkdownView(document, keyPrefix: "p41-edge"),
      width: 600,
      height: 440,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    let desc = host.lowerDescriptor()
    let pieNode = try #require(findDescriptor(desc, key: "p41-edge.mermaid.0"))
    #expect(hasCanvasPrimitives(pieNode))

    // Empty mermaid block falls back cleanly to CodeView instead of breaking layout.
    let emptyFallback = findDescriptor(desc, key: "p41-edge.codeblock.1")
    #expect(emptyFallback != nil)
  }

  private func findDescriptor(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children {
      if let found = findDescriptor(child, key: key) { return found }
    }
    return nil
  }

  private func hasCanvasPrimitives(_ node: NodeDescriptor) -> Bool {
    if !node.visual.canvasPrimitives.isEmpty { return true }
    for child in node.children where hasCanvasPrimitives(child) {
      return true
    }
    return false
  }

  private func containsText(_ node: NodeDescriptor, substring: String) -> Bool {
    if let text = node.text?.0, text.contains(substring) { return true }
    for child in node.children where containsText(child, substring: substring) {
      return true
    }
    return false
  }
}
