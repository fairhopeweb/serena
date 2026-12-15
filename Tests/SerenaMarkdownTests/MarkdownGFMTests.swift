import SerenaA11y
import SerenaCore
import SerenaLayout
import SerenaMarkdown
import SerenaRuntime
import SerenaText
import SerenaUI
import Testing

@Suite("GFM inline and container corpus")
struct MarkdownGFMTests {
  @Test("CommonMark flanking, nesting, matching backtick runs and the multiple-of-three rule")
  func delimiters() {
    let input = "**start _[one ~~two~~](https://example.org/a(b))_ and `` *a* `x` ``**"
    let link = MarkdownInline.link(
      label: [.text("one "), .strikethrough([.text("two")])], url: "https://example.org/a(b)"
    )
    #expect(
      MarkdownParser.parseInlines(input) == [
        .bold([.text("start "), .italic([link]), .text(" and "), .code("*a* `x`")])
      ]
    )
    #expect(MarkdownParser.parseInlines("***x***") == [.italic([.bold([.text("x")])])])
    #expect(
      MarkdownParser.parseInlines("**a *b*** + *a **b***") == [
        .bold([.text("a "), .italic([.text("b")])]), .text(" + "),
        .italic([.text("a "), .bold([.text("b")])]),
      ]
    )
    let literal = "a**b*c naïve_élan_中 * space * ~~ x ~~ ~~~not~~~"
    #expect(MarkdownParser.parseInlines(literal) == [.text(literal)])
    #expect(
      MarkdownParser.parseInlines(#"\*a\* ~~`~~` and **b**~~"#) == [
        .text("*a* "), .strikethrough([.code("~~"), .text(" and "), .bold([.text("b")])]),
      ]
    )
    #expect(
      MarkdownParser.parseInlines("[a [b] `]`](#ok)") == [
        .link(label: [.text("a [b] "), .code("]")], url: "#ok")
      ]
    )
  }

  @Test("Quotes, nested ordered and unordered task items, hard breaks and soft line folding")
  func containers() {
    let source = "> - [X] a  \r\n>   b\\\r\n>   c\r\n>   d\r\n>   2. [ ] next\r\n>      > deep"
    let text = MarkdownBlock.paragraph(inlines: [
      .text("a"), .hardBreak, .text("b"), .hardBreak, .text("c d"),
    ])
    let nested = MarkdownBlock.listItem(
      index: 2, checked: false,
      blocks: [
        .paragraph(inlines: [.text("next")]),
        .blockquote(blocks: [.paragraph(inlines: [.text("deep")])]),
      ])
    #expect(
      MarkdownParser.parse(source) == [
        .blockquote(blocks: [.listItem(checked: true, blocks: [text, nested])])
      ])
    #expect(
      MarkdownParser.parse("a\\\\\nb") == [.paragraph(inlines: [.text("a\\ b")])]
    )
    #expect(
      MarkdownParser.parse("- [x]ray") == [
        .listItem(blocks: [.paragraph(inlines: [.text("[x]ray")])])
      ]
    )
  }

  @Test("Tabs retain grandchildren and lazy continuation preserves hard breaks")
  func lazyContainers() {
    let grandchild = MarkdownBlock.listItem(blocks: [.paragraph(inlines: [.text("grandchild")])])
    let child = MarkdownBlock.listItem(blocks: [.paragraph(inlines: [.text("child")]), grandchild])
    let expected = MarkdownBlock.paragraph(inlines: [.text("first"), .hardBreak, .text("second")])
    #expect(
      MarkdownParser.parse("- first  \nsecond\n\t- child\n\t\t- grandchild") == [
        .listItem(blocks: [expected, child])
      ])
    #expect(
      MarkdownParser.parse("> first\\\nsecond\n\nthird") == [
        .blockquote(blocks: [expected]), .paragraph(inlines: [.text("third")]),
      ])
    #expect(
      MarkdownParser.parse("> ```\n> code\nplain") == [
        .blockquote(blocks: [.codeBlock(language: nil, code: "code")]),
        .paragraph(inlines: [.text("plain")]),
      ])
  }

  @Test("Pipe escape, alignment, table boundaries and ragged rows")
  func tables() {
    let input = """
      A | B | C
      :--- | :--: | --:
      a\\|b | `c\\|d` | **e** | ignore
      x | y
      lone
      # End
      """
    #expect(
      MarkdownParser.parse(input) == [
        .table(
          header: [[.text("A")], [.text("B")], [.text("C")]],
          alignments: [.leading, .center, .trailing],
          rows: [
            [[.text("a|b")], [.code("c|d")], [.bold([.text("e")])]],
            [[.text("x")], [.text("y")], []],
            [[.text("lone")], [], []],
          ]),
        .heading(level: 1, inlines: [.text("End")]),
      ]
    )
    #expect(
      MarkdownParser.parse("A|B\n---|---|---") == [.paragraph(inlines: [.text("A|B ---|---|---")])]
    )
  }

  @Test("Sparse and dense tables stop at their cell budgets without losing excess lines")
  func tableBudgets() throws {
    let headings = String(repeating: "|h", count: 128)
    let delimiters = String(repeating: "|-", count: 128)
    let sparse = MarkdownParser.parse(
      headings + "\n" + delimiters + String(repeating: "\nx", count: 5_000))
    #expect(sparse.count == 2)
    guard case .table(_, _, let rows) = sparse.first,
      case .paragraph(let trailing) = sparse.last
    else {
      Issue.record("Expected a bounded table followed by ordinary text")
      return
    }
    #expect(rows.count == 8)
    #expect(rows.allSatisfy { $0.count == 128 && $0.first == [.text("x")] })
    let remaining = Array(repeating: "x", count: 5_000 - rows.count).joined(separator: " ")
    #expect(trailing == [.text(remaining)])
    let dense = MarkdownParser.parse(
      headings + "\n" + delimiters + String(repeating: "\n" + headings, count: 128))
    guard case .table(_, _, let denseRows) = dense.first else {
      Issue.record("Expected a table")
      return
    }
    #expect(denseRows.count == 127)
    #expect(dense.last == .paragraph(inlines: [.text(headings)]))
  }

  @Test("Script schemes stay blocked even when registered, including inside emphasis and tables")
  func schemePolicy() {
    let schemes: Set<String> = ["hub", "file", "javascript", "vbscript", "data"]
    for url in ["hub://thread/id", "file:///project/File.swift"] {
      let input = "[**go**](\(url))"
      let label: [MarkdownInline] = [.bold([.text("go")])]
      #expect(MarkdownParser.parseInlines(input) == label)
      #expect(
        MarkdownParser.parseInlines(input, allowedSchemes: schemes) == [
          .link(label: label, url: url)
        ])
    }
    for url in ["JaVaScript:alert(1)", "vBsCrIpT:msgbox(1)", "data:text/plain,test"] {
      let source = "[*safe*](\(url))"
      let safe: [MarkdownInline] = [.italic([.text("safe")])]
      #expect(MarkdownParser.parseInlines(source, allowedSchemes: schemes) == safe)
      #expect(
        MarkdownParser.parse("|H|\n|---|\n|\(source)|", allowedSchemes: schemes) == [
          .table(header: [[.text("H")]], alignments: [.leading], rows: [[safe]])
        ])
    }
  }

  @Test("Formatting depth is bounded under adversarial input")
  func depth() throws {
    let marks = String(repeating: "*", count: 40_000)
    var nodes = MarkdownParser.parseInlines(marks + "x" + marks)
    let leftover = String(marks.dropFirst(64))
    #expect(nodes.first == .text(leftover))
    #expect(nodes.last == .text(leftover))
    for i in 0..<32 {
      let node = try #require(nodes.dropFirst(i == 0 ? 1 : 0).first)
      guard case .bold(let children) = node else {
        Issue.record("Expected strong emphasis")
        return
      }
      nodes = children
    }
    #expect(nodes == [.text("x")])
    let opener = String(repeating: "_a ", count: 12_000)
    #expect(MarkdownParser.parseInlines(opener) == [.text(opener)])
    #expect(
      MarkdownParser.parseInlines("**start " + opener + "end**") == [
        .bold([.text("start " + opener + "end")])
      ])
  }
}

@Suite("GFM rendering and wrapping")
struct MarkdownGFMViewTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Resolver creates clickable opt-in chips with inherited rich formatting")
  @AppActor
  func resolver() async throws {
    var opened: [String] = []
    let host = await SerenaAppHost.start(
      root: MarkdownView(
        "> - [X] **~~*@ada*~~**  \n>   [open](hub://thread/id)", allowedSchemes: ["hub"]
      ) { opened.append($0) }
      .markdownInlineResolver { node in
        guard case .text("@ada") = node else { return nil }
        return [
          StyledTextRun(
            "Ada", link: "hub://person/ada", keepTogether: true, maxInlineWidth: 260,
            selectionGranularity: .atomic, copyReplacement: "@ada")
        ]
      },
      width: 400, height: 150)
    _ = try await host.commitAndRender(at: 0)
    let root = host.lowerDescriptor()
    let paragraph = try #require(MarkdownTestHelpers.find(root, key: "md.quote.0.item.0.p.0"))
    #expect(paragraph.text?.0 == "Ada\nopen")
    let ada = try #require(MarkdownTestHelpers.span(in: paragraph, matching: "Ada"))
    #expect(ada.keepTogether && ada.maxInlineWidth == 260)
    #expect(ada.weight == .bold && ada.style == .italic && ada.strikethrough == true)
    #expect(host.semanticTree.nodes(withRole: .checkbox).count == 1)
    let links = host.semanticTree.nodes(withRole: .link)
    for (i, url) in ["hub://person/ada", "hub://thread/id"].enumerated() {
      let link = try #require(links.first(where: { $0.value == url }))
      try await MarkdownTestHelpers.click(
        host, at: MarkdownTestHelpers.center(of: link.bounds), timestamp: Double(i + 1))
    }
    #expect(opened == ["hub://person/ada", "hub://thread/id"])
  }

  @Test("Direct blocks and resolver output both pass through the URL policy")
  @AppActor
  func unsafeOverrides() async throws {
    let blocks: [MarkdownBlock] = [
      .paragraph(inlines: [
        .link(label: [.text("unsafe")], url: "JaVaScRiPt:alert(1)"),
        .text("custom"),
      ])
    ]
    let host = await SerenaAppHost.start(
      root: MarkdownView(blocks: blocks, allowedSchemes: ["javascript", "data", "vbscript"])
        .markdownInlineResolver { node in
          switch node {
          case .link: return [StyledTextRun("wrong", link: "https://example.org")]
          case .text("custom"): return [StyledTextRun("chip", link: "data:text/plain,hi")]
          default: return nil
          }
        },
      width: 400, height: 100)
    _ = try await host.commitAndRender(at: 0)
    let text = try #require(MarkdownTestHelpers.find(host.lowerDescriptor(), key: "md.p.0"))
    #expect(text.text?.0 == "unsafechip")
    #expect(host.semanticTree.nodes(withRole: .link).isEmpty)
  }

  @Test("Table columns share row geometry, wrap at 400/600/900 pt and keep inline code together")
  @AppActor
  func wrappingTable() async throws {
    let source = """
      | Name | Command | Description |
      | :--- | :---: | ---: |
      | Swift | `swift test -j 4` | \(String(repeating: "Check the package build. ", count: 8)) |
      | Rust | `cargo test` | Fast |
      """
    var heights: [Float] = []
    for width in [400, 600, 900] {
      let host = await SerenaAppHost.start(root: MarkdownView(source), width: width, height: 540)
      _ = try await host.commitAndRender(at: 0)
      let grid = try #require(host.layoutRect(forKey: "md.table.0.grid"))
      let title = try #require(host.layoutRect(forKey: "md.table.0.0.2"))
      let command = try #require(host.layoutRect(forKey: "md.table.0.1.1"))
      let prose = try #require(host.layoutRect(forKey: "md.table.0.1.2"))
      let last = try #require(host.layoutRect(forKey: "md.table.0.2.2"))
      #expect(abs(grid.width - Float(width)) < 1)
      #expect(abs(title.x - prose.x) < 1)
      #expect(abs(prose.height - command.height) < 1)
      #expect(last.y >= prose.y + prose.height - 1)
      #expect(prose.height > title.height)
      let text = try #require(
        MarkdownTestHelpers.find(host.lowerDescriptor(), key: "md.table.0.1.1"))
      let run = try #require(text.textSpans.first)
      #expect(run.keepTogether && run.fontFamily == Theme.light.typography.mono.fontFamily)
      let measured = TextMeasurer().measure(
        "swift test -j 4", spans: [run], style: Theme.light.typography.body)
      #expect(command.width >= measured.width + 2 * Theme.light.spacing.sm - 1)
      heights.append(prose.height)
    }
    #expect(heights[0] > heights[1] && heights[1] > heights[2])
  }

  @Test("Long unbreakable code creates a usable horizontal scroll range")
  @AppActor
  func overflow() async throws {
    let source = "| A | B |\n|---|---|\n| `\(String(repeating: "a b ", count: 30))` | c |"
    let host = await SerenaAppHost.start(root: MarkdownView(source), width: 400, height: 220)
    _ = try await host.commitAndRender(at: 0)
    let before = try #require(await host.scrollGeometry(forKey: "md.table.0"))
    #expect(before.containerSize.x == 400)
    #expect(before.contentSize.x > before.containerSize.x)
    await host.setScrollOffset(forKey: "md.table.0", offset: SIMD2(120, 0))
    let after = try #require(await host.scrollGeometry(forKey: "md.table.0"))
    #expect(after.contentOffset.x == 120)
  }
}
