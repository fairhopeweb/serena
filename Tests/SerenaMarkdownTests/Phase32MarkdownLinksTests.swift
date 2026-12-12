import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMarkdown
import SerenaRuntime
import SerenaUI
import Testing

@Suite("Phase 32 — MarkdownView Glyph-Accurate Inline Links")
struct Phase32MarkdownLinksTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  private func click(
    _ host: SerenaAppHost<some View>,
    at point: SIMD2<Float>,
    timestamp: Double
  ) async throws {
    try await host.dispatch(
      .pointer(PointerEvent(position: point, button: .primary, phase: .down, timestamp: timestamp)),
      at: timestamp
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(position: point, button: .primary, phase: .up, timestamp: timestamp + 0.01)
      ),
      at: timestamp + 0.01
    )
  }

  @Test("MarkdownView emits single rich Text node per multi-link paragraph with zero overlay boxes")
  @AppActor
  func markdownViewZeroOverlayBoxesAndExactInlineHits() async throws {
    var opened: [String] = []
    let doc =
      "Inspect [Link One](https://alpha.example) plain words [Link Two](https://beta.example)."
    let host = await SerenaAppHost.start(
      root: MarkdownView(doc, keyPrefix: "p32-md") { url in opened.append(url) },
      width: 480,
      height: 120,
      theme: .dark
    )
    _ = try await host.commitAndRender(at: 0.0)

    let desc = host.lowerDescriptor()
    let para = try #require(findDescriptor(desc, key: "p32-md.p.0"))
    #expect(para.children.isEmpty)
    #expect(para.text?.0 == "Inspect Link One plain words Link Two.")

    let links = host.semanticTree.nodes(withRole: .link)
    let l1 = try #require(links.first { $0.value == "https://alpha.example" })
    let l2 = try #require(links.first { $0.value == "https://beta.example" })
    #expect(l2.bounds.x - (l1.bounds.x + l1.bounds.width) > 40.0)

    let plainMid = SIMD2(
      (l1.bounds.x + l1.bounds.width + l2.bounds.x) * 0.5,
      l1.bounds.y + l1.bounds.height * 0.5
    )
    try await click(host, at: plainMid, timestamp: 0.1)
    #expect(opened.isEmpty)

    try await click(
      host,
      at: SIMD2(l1.bounds.x + l1.bounds.width * 0.5, l1.bounds.y + l1.bounds.height * 0.5),
      timestamp: 0.2
    )
    try await click(
      host,
      at: SIMD2(l2.bounds.x + l2.bounds.width * 0.5, l2.bounds.y + l2.bounds.height * 0.5),
      timestamp: 0.3
    )
    #expect(opened == ["https://alpha.example", "https://beta.example"])
  }

  @Test("Blocker 6: Tab-focusing single-link MarkdownView activates link on Enter and Space")
  @AppActor
  func tabFocusedSingleLinkMarkdownActivatesOnEnterAndSpace() async throws {
    var opened: [String] = []
    let md = "Visit [Serena Docs](https://docs.serena.dev) now."
    let host = await SerenaAppHost.start(
      root: MarkdownView(md, onOpenLink: { opened.append($0) }).id("md-key"),
      width: 320,
      height: 100
    )
    _ = try await host.commitAndRender(at: 0.0)

    try await host.dispatch(.key(KeyEvent(code: .tab, isDown: true, timestamp: 0.05)), at: 0.05)
    #expect(host.focusedNodeID != nil)
    try await host.dispatch(.key(KeyEvent(code: .enter, isDown: true, timestamp: 0.1)), at: 0.1)
    try await host.dispatch(.key(KeyEvent(code: .space, isDown: true, timestamp: 0.2)), at: 0.2)
    #expect(opened == ["https://docs.serena.dev", "https://docs.serena.dev"])
  }

  private func findDescriptor(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children {
      if let found = findDescriptor(child, key: key) { return found }
    }
    return nil
  }
}
