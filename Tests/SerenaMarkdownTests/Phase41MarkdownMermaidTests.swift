import SerenaA11y
import SerenaCode
import SerenaCore
import SerenaMarkdown
import SerenaMermaid
import SerenaRuntime
import SerenaUI
import Testing

@Suite("Phase 41 — MarkdownView Pluggable CodeBlock & Mermaid Integration")
struct Phase41MarkdownMermaidTests {
  init() { ensureTestGPUBackendRegistered() }

  private static let mermaidAndCodeRenderer: MarkdownCodeBlockRenderer = { info, code in
    if info.lowercasedASCII() == "mermaid" {
      let diagram = MermaidParser.parse(code)
      if !diagram.isEmpty {
        return AnyView(MermaidDiagramView(diagram: diagram).id("pluggable-mermaid"))
      }
      return nil
    }
    return AnyView(
      CodeView(code, language: CodeLanguage.fromInfoString(info), showLineNumbers: true)
    )
  }

  @Test("MarkdownView dispatches mermaid & code fences via codeBlockRenderer parameter")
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
      root: MarkdownView(
        document,
        keyPrefix: "p41-md",
        codeBlockRenderer: Self.mermaidAndCodeRenderer
      ),
      width: 680,
      height: 520,
      theme: .dark
    )
    _ = try await host.commitAndRender(at: 0.0)

    let desc = host.lowerDescriptor()
    let mermaidNode = try #require(findDescriptor(desc, key: "p41-md.codeblock.1"))
    #expect(hasCanvasPrimitives(mermaidNode))
    #expect(!containsText(mermaidNode, substring: "flowchart LR"))

    let codeNode = try #require(findDescriptor(desc, key: "p41-md.codeblock.2"))
    #expect(containsText(codeNode, substring: "let answer = 42"))

    let imageSemantics = host.semanticTree.nodes(withRole: .image)
    #expect(imageSemantics.contains { ($0.label ?? "").contains("Mermaid Flowchart diagram") })
  }

  @Test("MarkdownView supports EnvironmentValues.markdownCodeBlockRenderer and empty fallback")
  @AppActor
  func markdownViewEnvironmentRendererAndFallback() async throws {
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
      root: MarkdownView(document, keyPrefix: "p41-edge")
        .markdownCodeBlockRenderer(Self.mermaidAndCodeRenderer),
      width: 600,
      height: 440,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    let desc = host.lowerDescriptor()
    let pieNode = try #require(findDescriptor(desc, key: "p41-edge.codeblock.0"))
    #expect(hasCanvasPrimitives(pieNode))

    let emptyFallback = findDescriptor(desc, key: "p41-edge.codeblock.1")
    #expect(emptyFallback != nil)
    #expect(!hasCanvasPrimitives(try #require(emptyFallback)))

    // Without any custom renderer, MarkdownView still renders code fences via built-in monospace.
    let plainHost = await SerenaAppHost.start(
      root: MarkdownView("```swift\nlet fallback = true\n```", keyPrefix: "p41-plain"),
      width: 400,
      height: 160,
      theme: .dark
    )
    _ = try await plainHost.commitAndRender(at: 0.0)
    let plainCode = try #require(
      findDescriptor(plainHost.lowerDescriptor(), key: "p41-plain.codeblock.0")
    )
    #expect(containsText(plainCode, substring: "let fallback = true"))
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
