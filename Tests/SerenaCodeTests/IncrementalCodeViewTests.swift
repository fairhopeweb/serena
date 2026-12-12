import SerenaCore
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@testable import SerenaCode

@Suite("SerenaCode — retained syntax highlighting")
struct IncrementalCodeViewTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  private func wheel<Root: View>(
    _ host: SerenaAppHost<Root>, rows: Int, at timestamp: Double
  ) async throws {
    try await host.dispatch(
      .scroll(
        .init(
          position: SIMD2(90, 50), delta: SIMD2(0, Float(rows * 20)),
          phase: .discrete, isPrecise: false
        )
      ), at: timestamp
    )
  }

  @Test("Starting at Int.max keeps rows distinctly numbered without overflow")
  @AppActor
  func lineNumberBoundary() async throws {
    let host = await SerenaAppHost.start(
      root: CodeView("/*\nlet value = 0\n*/", startingLineNumber: Int.max),
      width: 420, height: 98
    )
    try await host.commitAndRender(at: 0)
    for offset in 0...2 {
      #expect(host.nodeID(forKey: "code.line.\(Int.max - offset)") != nil)
    }
  }

  @Test("An offscreen opener changes visible code after scrolling", arguments: [false, true])
  @AppActor
  func editedCommentAfterScroll(useSource: Bool) async throws {
    var lines = (0..<120).map { "let value = \($0)" }
    lines[42] = "*/ let end = 42"
    func view() -> CodeView {
      if useSource {
        return CodeView(
          lines.joined(separator: "\r\n"), startingLineNumber: 101,
          viewportHeight: 100, keyPrefix: "editor"
        )
      }
      return CodeView(
        lines: lines, startingLineNumber: 101,
        viewportHeight: 100, keyPrefix: "editor"
      )
    }
    let host = await SerenaAppHost.start(root: view(), width: 300, height: 120, theme: .dark)
    try await host.commitAndRender(at: 0)
    let cache = host.root.highlighting
    #expect(host.nodeID(forKey: "editor.line.141") == nil)

    lines[1] = "/* open"
    host.root = view()
    try await host.commitAndRender(at: 0.1)
    #expect(host.root.highlighting === cache)
    #expect(cache.document.lastRelexedLineCount == 42)
    try await wheel(host, rows: 39, at: 0.15)
    try await host.commitAndRender(at: 0.2)
    #expect(host.root.highlighting === cache)
    #expect(cache.document.lastRelexedLineCount == 0)
    #expect(host.nodeID(forKey: "editor.line.102") == nil)
    let before = await host.pipeline.framebuffer()
    let syntax = SyntaxPalette.forTheme(.dark)
    let desc = host.lowerDescriptor()
    let row = try #require(CodeTestHelpers.find(desc, key: "editor.line.141")?.children.last)
    #expect(CodeTestHelpers.span(in: row, matching: lines[40])?.color == syntax.comment)
    let end = try #require(CodeTestHelpers.find(desc, key: "editor.line.143")?.children.last)
    #expect(CodeTestHelpers.span(in: end, matching: "let")?.color == syntax.keyword)

    // Restore the opener while it is outside the materialized list. The viewport text, row
    // numbers and scroll position stay fixed; only the highlighting changes.
    lines[1] = "// closed"
    host.root = view()
    try await host.commitAndRender(at: 0.3)
    #expect(cache.document.lastRelexedLineCount == 42)
    let after = await host.pipeline.framebuffer()
    #expect(PixelDiff.compare(before, after).mismatchedPixels > 0)
    let changed = try #require(
      CodeTestHelpers.find(host.lowerDescriptor(), key: "editor.line.141")?.children.last
    )
    #expect(CodeTestHelpers.span(in: changed, matching: "let")?.color == syntax.keyword)
  }

  @Test("Code snapshots preserve exact bytes, line insertion and deletion, and language changes")
  @AppActor
  func incrementalSnapshotEdits() {
    let cache = CodeHighlighting()
    var lines = ["let x = 0", "let y = 1", "*/", "let z = 2"]
    let original = cache.resolve(.lines(lines), language: .swift)
    lines.insert("/*", at: 1)
    let inserted = cache.resolve(.lines(lines), language: .swift)
    #expect(inserted.lastRelexedLineCount == 3)
    #expect(inserted.tokens(forLine: 2).first?.kind == .comment)
    #expect(original.tokens(forLine: 1).first?.kind == .keyword)
    lines.remove(at: 1)
    let deleted = cache.resolve(.lines(lines), language: .swift)
    #expect(deleted.lastRelexedLineCount == 2)
    #expect(deleted.cache == original.cache)
    let plain = cache.resolve(.lines(lines), language: .plain)
    #expect(plain.lastRelexedLineCount == lines.count)
    #expect(plain.tokens(forLine: 1).first?.kind == .plain)
    let empty = cache.resolve(.lines([]), language: .plain)
    #expect(empty.lineCount == 0 && empty.cache.isEmpty)

    let decomposed = "// cafe\u{301}"
    _ = cache.resolve(.source("// caf\u{e9}"), language: .swift)
    let edited = cache.resolve(.source(decomposed), language: .swift)
    #expect(edited.lastRelexedLineCount == 1)
    #expect(edited.tokens(forLine: 0).first?.byteRange == 0..<decomposed.utf8.count)
    #expect(edited.tokens(forLine: 0).first?.text.utf8.elementsEqual(decomposed.utf8) == true)
  }

  @Test("Scrolling a large document reuses the token cache; a local edit lexes one line")
  @AppActor
  func largeDocumentScroll() async throws {
    var lines = Array(repeating: "let x = 42", count: 10_000)
    func view(at row: Int) -> CodeView {
      CodeView(lines: lines, scrollOffset: Double(row * 20), viewportHeight: 80)
    }
    let host = await SerenaAppHost.start(root: view(at: 0), width: 250, height: 100)
    try await host.commitAndRender(at: 0)
    let initial = host.root.highlighting.document
    #expect(initial.lastRelexedLineCount == lines.count)
    for (frame, row) in [150, 3_000, 9_900, 300].enumerated() {
      host.root = view(at: row)
      try await host.commitAndRender(at: Double(frame + 1) / 10)
      let document = host.root.highlighting.document
      #expect(document.lastRelexedLineCount == 0)
      let reused = document.cache.span.isIdentical(to: initial.cache.span)
      #expect(reused)
      #expect(host.nodeID(forKey: "code.line.\(row + 1)") != nil)
    }
    lines[301] = "let x = 43"
    host.root = view(at: 300)
    try await host.commitAndRender(at: 1.1)
    #expect(host.root.highlighting.document.lastRelexedLineCount == 1)
  }

  @Test("Eager rows render multiline strings and refresh their styling on language changes")
  @AppActor
  func eagerMultilineString() async throws {
    let source = "let text = \"\"\"\nlet x = 0\n\"\"\""
    let host = await SerenaAppHost.start(root: CodeView(source), width: 240, height: 96)
    try await host.commitAndRender(at: 0)
    let row = try #require(
      CodeTestHelpers.find(host.lowerDescriptor(), key: "code.line.2")?.children.last
    )
    let span = try #require(CodeTestHelpers.span(in: row, matching: "let x = 0"))
    #expect(span.color == SyntaxPalette.forTheme(.light).string)
    host.root = CodeView(source, language: .plain)
    try await host.commitAndRender(at: 0.1)
    let plain = try #require(
      CodeTestHelpers.find(host.lowerDescriptor(), key: "code.line.2")?.children.last
    )
    #expect(plain.text?.0 == row.text?.0 && plain.textSpans.isEmpty)
  }

  @Test(
    "Diff edits respect side-specific multiline state and reset at hunk boundaries",
    arguments: [DiffMode.split, .unified])
  @AppActor
  func diffScrollAndEdit(mode: DiffMode) async throws {
    var lines = [
      DiffLine(id: "h", kind: .hunkHeader, text: "@@"),
      DiffLine(id: "r", kind: .removed, text: "/* old"),
      DiffLine(id: "r2", kind: .removed, text: "let gone = 1"),
      DiffLine(id: "a", kind: .added, text: "let added = 2"),
    ]
    let text = "let shared = 3"
    lines += (0..<40).map { DiffLine(id: "c\($0)", kind: .context, text: text) }
    lines.append(DiffLine(id: "h2", kind: .hunkHeader, text: "@@"))
    lines.append(DiffLine(id: "next", kind: .context, text: "let next = 4"))
    func view() -> SplitDiffView {
      SplitDiffView(lines: lines, language: .swift, mode: mode, viewportHeight: 120)
    }
    let host = await SerenaAppHost.start(root: view(), width: 540, height: 144)
    try await host.commitAndRender(at: 0)
    let cache = host.root.highlighting
    let syntax = SyntaxPalette.forTheme(.light)
    let top = CodeTestHelpers.collectTextNodes(in: host.lowerDescriptor())
    let removed = try #require(top.first { $0.text?.0 == "let gone = 1" })
    let added = try #require(top.first { $0.text?.0 == "let added = 2" })
    #expect(removed.textSpans.first?.color == syntax.comment)
    #expect(added.textSpans.first?.color == syntax.keyword)
    let last = mode == .split ? 42 : 43
    let key = mode == .split ? "diff.s.\(last)" : "diff.u.\(last)"
    #expect(host.nodeID(forKey: key) == nil)
    let previous = cache.snapshot.newTokens(at: last)
    try await wheel(host, rows: last - 3, at: 0.05)
    try await host.commitAndRender(at: 0.1)
    #expect(host.root.highlighting === cache)
    let current = cache.snapshot.newTokens(at: last)
    let reused = previous.span.isIdentical(to: current.span)
    #expect(reused)
    let row = try #require(CodeTestHelpers.find(host.lowerDescriptor(), key: key))
    let colors = CodeTestHelpers.collectTextNodes(in: row).filter { $0.text?.0 == text }
      .compactMap { $0.textSpans.first?.color }
    #expect(colors == (mode == .split ? [syntax.comment, syntax.keyword] : [syntax.keyword]))
    let before = await host.pipeline.framebuffer()
    lines[3] = DiffLine(id: "a", kind: .added, text: "/* new")
    host.root = view()
    try await host.commitAndRender(at: 0.2)
    let after = await host.pipeline.framebuffer()
    #expect(PixelDiff.compare(before, after).mismatchedPixels > 0)
    let desc = host.lowerDescriptor()
    let changed = try #require(CodeTestHelpers.find(desc, key: key))
    let context = CodeTestHelpers.collectTextNodes(in: changed).filter { $0.text?.0 == text }
    #expect(context.count == (mode == .split ? 2 : 1))
    #expect(context.allSatisfy { $0.textSpans.first?.color == syntax.comment })
    let next = CodeTestHelpers.collectTextNodes(in: desc).filter { $0.text?.0 == "let next = 4" }
    #expect(next.count == context.count)
    #expect(next.allSatisfy { $0.textSpans.first?.color == syntax.keyword })
  }
}
