import Observation
import SerenaA11y
import SerenaKit
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@AppActor
@Observable
private final class VirtualTableDemoModel {
  var scrollOffset = 0.0
  var sort = TableSort(columnID: "name", direction: .ascending)
  var selectedRow: Int?
  var realizedRows: [Int] = []
}

private struct VirtualTableDemoView: View {
  let model: VirtualTableDemoModel

  var body: some View {
    let columns = [
      VirtualizedTableColumn(id: "id", title: "ID", width: 80, alignment: .end, isSortable: true),
      VirtualizedTableColumn(
        id: "name", title: "Service", width: .auto, alignment: .start, isSortable: true
      ),
      VirtualizedTableColumn(id: "status", title: "Status", width: 100, alignment: .center),
    ]
    VirtualizedTable(
      columns: columns,
      rowCount: 100_000,
      rowHeight: 28,
      headerHeight: 34,
      viewportHeight: 340,
      scrollOffset: model.scrollOffset,
      overscan: 2,
      sort: model.sort,
      selectedRowIndex: model.selectedRow,
      keyPrefix: "bench-table",
      onSort: { colID in
        if model.sort.columnID == colID {
          model.sort = TableSort(columnID: colID, direction: model.sort.direction.toggled)
        } else {
          model.sort = TableSort(columnID: colID, direction: .ascending)
        }
      },
      onSelectRow: { row in
        model.selectedRow = row
      }
    ) { rowIndex, col in
      if col.id == "id" {
        model.realizedRows.append(rowIndex)
        return Text("#\(rowIndex)")
      } else if col.id == "name" {
        return Text("worker-\(rowIndex)")
      } else {
        return Text(rowIndex % 2 == 0 ? "healthy" : "degraded")
      }
    }
    .id("bench-table")
  }
}

@AppActor
@Observable
private final class DevViewsModel {
  var expandedTreeIDs: Set<String> = ["src"]
  var selectedTreeID: String? = "src"
  var diffMode: DiffMode = .split
  var openedLinkURL: String?
  var codeScrollOffset = 0.0
}

private struct DevViewsShowcase: View {
  let model: DevViewsModel
  let codeLines: [String]

  var body: some View {
    let treeRoots = [
      TreeNode(
        id: "src",
        label: "Sources",
        badge: "2",
        children: [
          TreeNode(id: "kit", label: "SerenaKit", badge: "11"),
          TreeNode(id: "ui", label: "SerenaUI"),
        ],
        isExpanded: true
      ),
      TreeNode(id: "readme", label: "README.md"),
    ]
    let diffLines = [
      DiffLine(id: "h1", kind: .hunkHeader, text: "@@ -10,4 +10,5 @@ struct App"),
      DiffLine(
        id: "c1",
        kind: .context,
        oldLineNumber: 10,
        newLineNumber: 10,
        text: "let count = 1"
      ),
      DiffLine(id: "r1", kind: .removed, oldLineNumber: 11, text: "return count"),
      DiffLine(id: "a1", kind: .added, newLineNumber: 11, text: "let next = count + 1"),
      DiffLine(id: "a2", kind: .added, newLineNumber: 12, text: "return next"),
    ]
    let markdown = """
      # Release Notes

      Updated **SerenaKit** with *streaming* `CodeView` and [docs](https://serena.dev).

      > Zero legacy Apple frameworks.

      - Virtualized tables
      1. Streaming Markdown

      ---

      ```swift
      public struct Hello {
        let value = 42
      """

    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 8) {
        TreeView(
          roots: treeRoots,
          expandedIDs: model.expandedTreeIDs,
          selectedID: model.selectedTreeID,
          keyPrefix: "dev-tree",
          onToggle: { id in
            if model.expandedTreeIDs.contains(id) {
              model.expandedTreeIDs.remove(id)
            } else {
              model.expandedTreeIDs.insert(id)
            }
          },
          onSelect: { id in
            model.selectedTreeID = id
          }
        )
        .frame(width: 190)
        .id("dev-tree")

        CodeView(
          lines: codeLines,
          language: .swift,
          highlightedLines: [2],
          scrollOffset: model.codeScrollOffset,
          viewportHeight: 140,
          keyPrefix: "dev-code"
        )
        .flexGrow(1)
        .id("dev-code")
      }
      .alignSelf(.stretch)

      SplitDiffView(
        lines: diffLines,
        language: .swift,
        mode: model.diffMode,
        title: "App.swift",
        keyPrefix: "dev-diff"
      )
      .alignSelf(.stretch)
      .id("dev-diff")

      MarkdownView(markdown, keyPrefix: "dev-md") { url in
        model.openedLinkURL = url
      }
      .alignSelf(.stretch)
      .id("dev-md")
    }
    .padding(10)
    .frame(width: .percent(1.0), height: .percent(1.0))
  }
}

@Suite("SerenaKit Tokenizer, MarkdownParser & Developer Data Views")
struct SerenaKitDeveloperViewsTests {
  init() { ensureTestGPUBackendRegistered() }

  private func assertLosslessTokens(
    _ line: String,
    language: CodeLanguage
  ) -> [SyntaxToken] {
    let tokens = CodeTokenizer.tokenize(line, language: language)
    #expect(tokens.map(\.text).joined() == line)
    var expectedOffset = 0
    for token in tokens {
      #expect(token.byteRange.lowerBound == expectedOffset)
      #expect(token.byteRange.upperBound == expectedOffset + token.text.utf8.count)
      expectedOffset = token.byteRange.upperBound
    }
    #expect(expectedOffset == line.utf8.count)
    return tokens
  }

  @Test("CodeTokenizer tokenizes Swift, Rust, TypeScript, JSON, Shell, and UTF-8 losslessly")
  func codeTokenizerMultiLanguageLossless() {
    let swiftLine = "@AppActor public func render(_ x: LayoutRect) -> Int { return 0xFF // ok }"
    let swiftTokens = assertLosslessTokens(swiftLine, language: .swift)
    #expect(swiftTokens.contains { $0.kind == .attribute && $0.text == "@AppActor" })
    #expect(swiftTokens.contains { $0.kind == .keyword && $0.text == "func" })
    #expect(swiftTokens.contains { $0.kind == .type && $0.text == "LayoutRect" })
    #expect(swiftTokens.contains { $0.kind == .number && $0.text == "0xFF" })
    #expect(swiftTokens.contains { $0.kind == .comment && $0.text == "// ok }" })

    let rustLine = "#[derive(Debug)] pub fn size<'a>(v: &'a u64) -> usize { 'x'; 42 }"
    let rustTokens = assertLosslessTokens(rustLine, language: .rust)
    #expect(rustTokens.contains { $0.kind == .attribute && $0.text == "#[derive(Debug)]" })
    #expect(rustTokens.contains { $0.kind == .attribute && $0.text == "'a" })
    #expect(rustTokens.contains { $0.kind == .keyword && $0.text == "fn" })
    #expect(rustTokens.contains { $0.kind == .type && $0.text == "usize" })
    #expect(rustTokens.contains { $0.kind == .string && $0.text == "'x'" })

    let tsLine = "export const msg: string = `hi \\`world\\``; // note"
    let tsTokens = assertLosslessTokens(tsLine, language: .typescript)
    #expect(tsTokens.contains { $0.kind == .keyword && $0.text == "export" })
    #expect(tsTokens.contains { $0.kind == .string && $0.text == "`hi \\`world\\``" })
    #expect(tsTokens.contains { $0.kind == .comment })

    let jsonLine = "{\"ok\": true, \"count\": 12.5, \"label\": \"café 🚀\"}"
    let jsonTokens = assertLosslessTokens(jsonLine, language: .json)
    #expect(jsonTokens.contains { $0.kind == .string && $0.text == "\"café 🚀\"" })
    #expect(jsonTokens.contains { $0.kind == .keyword && $0.text == "true" })
    #expect(jsonTokens.contains { $0.kind == .number && $0.text == "12.5" })

    let shellLine = "export PATH=\"$HOME/bin\" # set path"
    let shellTokens = assertLosslessTokens(shellLine, language: .shell)
    #expect(shellTokens.contains { $0.kind == .keyword && $0.text == "export" })
    #expect(shellTokens.contains { $0.kind == .string && $0.text == "\"$HOME/bin\"" })
    #expect(shellTokens.contains { $0.kind == .comment && $0.text == "# set path" })

    let unclosed = "let s = \"unterminated \\\" escape"
    let unclosedTokens = assertLosslessTokens(unclosed, language: .swift)
    #expect(unclosedTokens.last?.kind == .string)

    #expect(CodeTokenizer.tokenize("", language: .swift).isEmpty)
  }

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
      #expect(inlines.contains(.bold("Swift 6.4")))
      #expect(inlines.contains(.italic("strict")))
      #expect(inlines.contains(.code("Span")))
      #expect(inlines.contains(.link(label: "home", url: "https://example.com")))
      #expect(
        !inlines.contains {
          if case .link(_, let url) = $0 { return url.contains("javascript:") }
          return false
        })
    } else {
      Issue.record("Expected paragraph at block 1")
    }

    #expect(blocks[2] == .blockquote(inlines: [.text("Pure Swift rendering.")]))
    #expect(blocks[3] == .bulletItem(inlines: [.text("Fast layout")]))
    #expect(blocks[4] == .orderedItem(index: 2, inlines: [.text("Crisp text")]))
    #expect(blocks[5] == .divider)
    #expect(
      blocks[6]
        == .codeBlock(
          language: "rust",
          code: "pub fn main() {\n    println!(\"streaming..."
        )
    )

    let adversarial =
      String(repeating: "*", count: 4_000)
      + String(repeating: "`", count: 4_000)
      + String(repeating: "[", count: 4_000)
    let clock = ContinuousClock()
    let start = clock.now
    let parsed = MarkdownParser.parseInlines(adversarial)
    let elapsed = start.duration(to: clock.now)
    #expect(!parsed.isEmpty)
    #expect(elapsed < Duration.milliseconds(500))
  }

  @Test("VirtualizedTable renders 100,000 rows realizing <= 40 rows with sort and selection")
  @AppActor
  func virtualizedTableHundredThousandRows() async throws {
    let model = VirtualTableDemoModel()
    let host = await SerenaAppHost.start(
      root: VirtualTableDemoView(model: model),
      width: 520,
      height: 360
    )

    model.realizedRows.removeAll()
    _ = try await host.commitAndRender(at: 0.0)
    #expect(model.realizedRows.count <= 40)
    #expect(model.realizedRows.contains(0))
    #expect(!model.realizedRows.contains(50_000))

    let tableNode = try #require(host.semanticTree.node(forKey: "bench-table"))
    #expect(tableNode.role == .table)
    #expect(host.semanticTree.node(forKey: "bench-table.header") != nil)

    #expect(await host.invokeSemanticAction(.press, on: "bench-table.col.name") == true)
    #expect(model.sort == TableSort(columnID: "name", direction: .descending))

    model.realizedRows.removeAll()
    model.scrollOffset = Double(50_000) * 28.0
    _ = try await host.commitAndRender(at: 0.05)
    #expect(model.realizedRows.count <= 40)
    #expect(model.realizedRows.contains(50_000))
    #expect(!model.realizedRows.contains(0))

    #expect(await host.invokeSemanticAction(.press, on: "bench-table.row.50000") == true)
    #expect(model.selectedRow == 50_000)

    let png = try await host.capturePNG()
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 520 && meta.height == 360)
  }

  @Test("TreeView.flatten enforces cycle protection and hard maxDepth cap")
  func treeViewCycleAndDepthCap() {
    let duplicateIDTree = [
      TreeNode(
        id: "dup",
        label: "Root",
        children: [
          TreeNode(
            id: "dup",
            label: "Cyclic Child",
            children: [TreeNode(id: "never", label: "Unreachable")],
            isExpanded: true
          ),
          TreeNode(
            id: "d1",
            label: "Depth 1",
            children: [
              TreeNode(
                id: "d2",
                label: "Depth 2",
                children: [TreeNode(id: "d3", label: "Depth 3")],
                isExpanded: true
              )
            ],
            isExpanded: true
          ),
        ],
        isExpanded: true
      )
    ]
    let flattened = TreeView.flatten(duplicateIDTree, maxDepth: 3)
    #expect(flattened.map(\.id) == ["dup", "d1", "d2"])
    #expect(flattened.map(\.depth) == [0, 1, 2])
  }

  @Test("TreeView, virtualized CodeView, SplitDiffView, and MarkdownView render cleanly")
  @AppActor
  func developerViewsEndToEnd() async throws {
    let model = DevViewsModel()
    let lines = (0..<2_000).map { i in
      "public let item\(i): Int = \(i) // generated"
    }
    let host = await SerenaAppHost.start(
      root: DevViewsShowcase(model: model, codeLines: lines),
      width: 760,
      height: 620,
      theme: .light
    )

    _ = try await host.commitAndRender(at: 0.0)
    let splitPNG = try await host.capturePNG()
    let splitMeta = try PNGCodec.validate(splitPNG)
    #expect(splitMeta.width == 760 && splitMeta.height == 620)

    #expect(host.semanticTree.node(forKey: "dev-tree.row.kit") != nil)
    #expect(await host.invokeSemanticAction(.press, on: "dev-tree.row.kit") == true)
    #expect(model.selectedTreeID == "kit")
    #expect(await host.invokeSemanticAction(.press, on: "dev-tree.toggle.src") == true)
    #expect(!model.expandedTreeIDs.contains("src"))

    model.diffMode = .unified
    _ = try await host.commitAndRender(at: 0.05)
    #expect(host.semanticTree.node(forKey: "dev-tree.row.kit") == nil)
    #expect(host.semanticTree.node(forKey: "dev-diff.u.0") != nil)

    let unifiedPNG = try await host.capturePNG()
    _ = try PNGCodec.validate(unifiedPNG)
    #expect(unifiedPNG != splitPNG)

    let realizedCodeLines = host.semanticTree.nodes.values.filter { node in
      node.key?.hasPrefix("dev-code.line.") == true
    }
    #expect(!realizedCodeLines.isEmpty && realizedCodeLines.count <= 40)

    let linkNode = try #require(host.semanticTree.nodes(withRole: .link).first)
    #expect(await host.invokeSemanticAction(.press, on: linkNode.id) == true)
    #expect(model.openedLinkURL == "https://serena.dev")

    #expect(CodeLanguage.fromInfoString("rs") == .rust)
    #expect(CodeLanguage.fromInfoString("tsx") == .tsx)
    #expect(CodeLanguage.fromInfoString("bash") == .shell)
    #expect(CodeLanguage.fromInfoString("jsonc") == .jsonc)
    #expect(CodeLanguage.fromInfoString("unknown") == .plain)
    #expect(MarkdownParser.sanitizeURL("https://serena.dev/docs") == "https://serena.dev/docs")
    #expect(MarkdownParser.sanitizeURL("javascript:alert(1)") == nil)
    #expect(MarkdownParser.sanitizeURL("data:text/html,hi") == nil)
  }
}
