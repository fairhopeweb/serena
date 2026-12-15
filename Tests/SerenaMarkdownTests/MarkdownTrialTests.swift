import SerenaMarkdown
import Testing

@Suite("Studio Markdown subset and streaming acceptance")
struct MarkdownTrialTests {
  @Test("Every link prefix stays literal until the outer parenthesis closes")
  func linkPrefixes() {
    let label = "café"
    for url in ["https://serena.dev/a(b)", "javascript:void(0)", "data:text/plain,bad", "//host"] {
      let source = "[\(label)](\(url))"
      for end in source.indices.dropFirst() {
        let prefix = String(source[..<end])
        #expect(MarkdownParser.parse(prefix) == [.paragraph(inlines: [.text(prefix)])])
      }
      let expected: MarkdownInline =
        url.hasPrefix("https:") ? .link(label: [.text(label)], url: url) : .text(label)
      #expect(MarkdownParser.parse(source) == [.paragraph(inlines: [expected])])
    }
  }

  @Test("An open fence previews code, including incomplete or nonmatching closing lines")
  func fencePrefixes() {
    let first = "# Docs\r\n\r\n````swift\r\n"
    let body = "let café = 1\r\n```\r\n~~~\r\n[Docs](https://serena.dev)"
    let normalized = "let café = 1\n```\n~~~\n[Docs](https://serena.dev)"
    let title = MarkdownBlock.heading(level: 1, inlines: [.text("Docs")])
    for length in 0...4 {
      let closing = String(repeating: "`", count: length)
      let code = length == 4 ? normalized : normalized + "\n" + closing
      let blocks = MarkdownParser.parse(first + body + "\r\n" + closing)
      #expect(blocks == [title, .codeBlock(language: "swift", code: code)])
    }
  }

  @Test("Nested bullets and pipe tables preserve their structure")
  func nestedBlocks() {
    let source = "- parent\n  - child\n\n| A | B |\n| --- | --- |\n| x | y |"
    #expect(
      MarkdownParser.parse(source) == [
        .listItem(blocks: [
          .paragraph(inlines: [.text("parent")]),
          .listItem(blocks: [.paragraph(inlines: [.text("child")])]),
        ]),
        .table(
          header: [[.text("A")], [.text("B")]], alignments: [.leading, .leading],
          rows: [[[.text("x")], [.text("y")]]]
        ),
      ])
  }

  @Test("Unclosed destinations preserve complete inner links and resume at a newline")
  func unfinishedLinks() {
    let prefix = String(repeating: "[a]((", count: 12_000)
    let link = MarkdownInline.link(label: [.text("docs")], url: "https://serena.dev/a(b)")
    let source = prefix + "[docs](https://serena.dev/a(b))[b](\n[c](#ok)"
    #expect(
      MarkdownParser.parseInlines(source) == [
        .text(prefix), link, .text("[b](\n"), .link(label: [.text("c")], url: "#ok"),
      ])
  }

  @Test("Repeated rejected destinations fold into a single literal run")
  func rejectedLinks() {
    let source = String(repeating: "a[no](javascript:void(0))", count: 4_096)
    #expect(MarkdownParser.parseInlines(source) == [.text(String(repeating: "ano", count: 4_096))])
  }
}
