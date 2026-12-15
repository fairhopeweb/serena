import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMarkdown
import SerenaRender
import SerenaRuntime
import SerenaText
import SerenaUI
import Testing

enum MarkdownTestHelpers {
  static func find(_ root: NodeDescriptor, key: String) -> NodeDescriptor? {
    if root.key == key { return root }
    for child in root.children {
      if let found = Self.find(child, key: key) { return found }
    }
    return nil
  }

  static func slice(_ text: String, byteRange: Range<Int>) -> String {
    let bytes = Array(text.utf8)
    let lo = min(max(byteRange.lowerBound, 0), bytes.count)
    let hi = min(max(byteRange.upperBound, lo), bytes.count)
    return String(decoding: bytes[lo..<hi], as: UTF8.self)
  }

  static func span(in node: NodeDescriptor, matching substring: String) -> TextSpan? {
    guard let text = node.text?.0 else { return nil }
    return node.textSpans.first { Self.slice(text, byteRange: $0.range) == substring }
  }

  static func center(of rect: LayoutRect) -> SIMD2<Float> {
    SIMD2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
  }

  @AppActor
  static func click<V: View>(
    _ host: SerenaAppHost<V>,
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
}

@Suite("SerenaMarkdown — MarkdownParser & MarkdownView Rendering")
struct MarkdownParserAndViewTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("MarkdownParser handles headings, inlines, safe URLs, streaming fences, and O(n) stress")
  func markdownParserFullAndStreaming() {
    let doc = """
      ## Architecture

      Built with **Swift 6.4**, *strict* `Span`, [home](https://example.com),
      and [bad](javascript:alert(1)).

      > Pure Swift rendering.

      - Fast layout
      2. Crisp text

      ---

      ```rust
      pub fn main() {
          println!("streaming...
      """
    let blocks = MarkdownParser.parse(doc)
    #expect(blocks.count == 7)
    #expect(blocks[0] == .heading(level: 2, inlines: [.text("Architecture")]))

    if case .paragraph(let inlines) = blocks[1] {
      #expect(inlines.contains(.bold([.text("Swift 6.4")])))
      #expect(inlines.contains(.italic([.text("strict")])))
      #expect(inlines.contains(.code("Span")))
      #expect(inlines.contains(.link(label: [.text("home")], url: "https://example.com")))
      #expect(
        !inlines.contains {
          if case .link(_, let url) = $0 { return url.contains("javascript:") }
          return false
        })
    } else {
      Issue.record("Expected paragraph at block 1")
    }

    #expect(
      blocks[2] == .blockquote(blocks: [.paragraph(inlines: [.text("Pure Swift rendering.")])]))
    #expect(blocks[3] == .listItem(blocks: [.paragraph(inlines: [.text("Fast layout")])]))
    #expect(blocks[4] == .listItem(index: 2, blocks: [.paragraph(inlines: [.text("Crisp text")])]))
    #expect(blocks[5] == .divider)
    #expect(
      blocks[6]
        == .codeBlock(language: "rust", code: "pub fn main() {\n    println!(\"streaming...")
    )

    let adversarial =
      String(repeating: "*", count: 4_000)
      + String(repeating: "`", count: 4_000)
      + String(repeating: "[", count: 4_000)
    let clock = ContinuousClock()
    let start = clock.now
    let parsed = MarkdownParser.parseInlines(adversarial)
    #expect(!parsed.isEmpty)
    #expect(start.duration(to: clock.now) < Duration.milliseconds(500))
  }

  @Test("MarkdownParser.sanitizeURL rejects dangerous vectors, merges fallback text, handles CRLF")
  @AppActor
  func markdownURLSanitizationAndDefenseInDepth() async throws {
    let rejected = [
      "JaVaScRiPt:alert(1)", "//evil.com/phish", "/\\evil.com/phish", "\\evil.com/phish",
      "https://example.com/a\u{0085}b", "https://example.com/with space",
      "https://", "http://", "mailto:", String(repeating: "a", count: 72) + ":payload",
    ]
    for candidate in rejected {
      #expect(MarkdownParser.sanitizeURL(candidate) == nil, "Must reject \(candidate)")
    }

    #expect(MarkdownParser.sanitizeURL("https://serena.dev") == "https://serena.dev")
    #expect(MarkdownParser.sanitizeURL("mailto:hi@serena.dev") == "mailto:hi@serena.dev")
    #expect(MarkdownParser.sanitizeURL("/docs/guide") == "/docs/guide")
    #expect(MarkdownParser.sanitizeURL("#section-1") == "#section-1")

    let inlines = MarkdownParser.parseInlines("see [click](javascript:void(0)) now")
    #expect(inlines == [.text("see click now")])

    let crlfBlocks = MarkdownParser.parse(
      "# Title\r\n\r\nParagraph line\r\n\r\n```swift\r\nlet x = 1\r\n```")
    #expect(crlfBlocks.count == 3)
    #expect(crlfBlocks[2] == .codeBlock(language: "swift", code: "let x = 1"))

    var opened: String?
    let rawBlocks: [MarkdownBlock] = [
      .paragraph(inlines: [.link(label: [.text("Unsafe")], url: "//evil.com")])
    ]
    let host = await SerenaAppHost.start(
      root: MarkdownView(blocks: rawBlocks) { url in opened = url },
      width: 300,
      height: 120
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.nodes(withRole: .link).isEmpty)
    #expect(opened == nil)
  }

  @Test("A Studio preview routes the open fence and only the safe link to app callbacks")
  @AppActor
  func studioPreviewCallbacks() async throws {
    let input = "[Docs](https://serena.dev) [skip](javascript:void(0))\n\n```swift\nlet x = 1"
    var opened: [String] = []
    let host = await SerenaAppHost.start(
      root: MarkdownView(
        input, keyPrefix: "studio-md", onOpenLink: { opened.append($0) },
        codeBlockRenderer: { language, code in AnyView(Text("\(language): \(code)")) }
      ), width: 480, height: 160
    )
    _ = try await host.commitAndRender(at: 0)
    let tree = host.lowerDescriptor()
    let code = try #require(MarkdownTestHelpers.find(tree, key: "studio-md.codeblock.1"))
    #expect(code.text?.0 == "swift: let x = 1")
    let links = host.semanticTree.nodes(withRole: .link)
    #expect(links.map(\.value) == ["https://serena.dev"])
    let link = try #require(links.first)
    try await MarkdownTestHelpers.click(
      host, at: MarkdownTestHelpers.center(of: link.bounds), timestamp: 0.1
    )
    #expect(opened == ["https://serena.dev"])
  }

  @Test("MarkdownView composes rich inline spans, pointer clicks, and empty direct blocks")
  @AppActor
  func markdownViewRichInlineSpansAndClicks() async throws {
    let doc = """
      Use **SerenaMarkdown** with *italic* `Code` and [Single Docs](https://single.dev).

      Compare [Alpha Link](https://first.dev) with [Beta Link](https://second.dev).

      # Open [Heading Guide](https://heading.dev)
      """
    var opened: [String] = []
    let theme = Theme.dark
    let host = await SerenaAppHost.start(
      root: VStack(alignment: .leading, spacing: 12) {
        MarkdownView(doc, keyPrefix: "md-rt") { url in opened.append(url) }
          .fillCrossAxis()
      }
      .padding(16)
      .background(theme.palette.canvas),
      width: 520,
      height: 240,
      theme: theme,
      preferNativeWebGPU: true
    )

    let desc = host.lowerDescriptor()
    let para0 = try #require(MarkdownTestHelpers.find(desc, key: "md-rt.p.0"))
    #expect(MarkdownTestHelpers.span(in: para0, matching: "SerenaMarkdown")?.weight == .bold)
    #expect(MarkdownTestHelpers.span(in: para0, matching: "italic")?.style == .italic)
    #expect(MarkdownTestHelpers.span(in: para0, matching: "Code")?.color == theme.palette.accent)
    #expect(MarkdownTestHelpers.span(in: para0, matching: "Single Docs")?.underline == true)

    _ = try await host.commitAndRender(at: 0.0)
    let linkNodes = host.semanticTree.nodes(withRole: .link)
    let singleLink = try #require(linkNodes.first { $0.value == "https://single.dev" })
    let firstLink = try #require(linkNodes.first { $0.value == "https://first.dev" })
    let secondLink = try #require(linkNodes.first { $0.value == "https://second.dev" })
    let headingLink = try #require(linkNodes.first { $0.value == "https://heading.dev" })

    try await MarkdownTestHelpers.click(
      host, at: MarkdownTestHelpers.center(of: singleLink.bounds), timestamp: 0.1
    )
    try await MarkdownTestHelpers.click(
      host, at: MarkdownTestHelpers.center(of: firstLink.bounds), timestamp: 0.2
    )
    try await MarkdownTestHelpers.click(
      host, at: MarkdownTestHelpers.center(of: secondLink.bounds), timestamp: 0.3
    )
    try await MarkdownTestHelpers.click(
      host, at: MarkdownTestHelpers.center(of: headingLink.bounds), timestamp: 0.4
    )
    #expect(
      opened == [
        "https://single.dev", "https://first.dev", "https://second.dev", "https://heading.dev",
      ]
    )

    let directBlocks: [MarkdownBlock] = [
      .paragraph(inlines: [.link(label: [], url: "https://serena.dev")]),
      .paragraph(inlines: []),
    ]
    let directHost = await SerenaAppHost.start(
      root: MarkdownView(blocks: directBlocks, keyPrefix: "direct-md"),
      width: 360,
      height: 120
    )
    let directDesc = directHost.lowerDescriptor()
    #expect(
      MarkdownTestHelpers.find(directDesc, key: "direct-md.p.0")?.text?.0 == "https://serena.dev"
    )
    #expect(MarkdownTestHelpers.find(directDesc, key: "direct-md.p.1")?.text?.0 == "")
  }
}
