import Observation
import SerenaCode
import SerenaCore
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import SerenaUI
import Testing

@AppActor
@Observable
private final class ThemeToggleCodeModel {
  var isDark = false
}

private struct ThemeToggleCodeView: View {
  let model: ThemeToggleCodeModel

  var body: some View {
    let resolvedTheme: Theme = model.isDark ? .dark : .light
    VStack(alignment: .leading, spacing: 8) {
      ObservedSubtree(id: "themed-code") {
        CodeView("let value = 42", language: .swift, keyPrefix: "theme-code")
          .id("theme-code-box")
      }
      .alignSelf(.stretch)
    }
    .padding(12)
    .background(resolvedTheme.palette.canvas)
    .preferredTheme(resolvedTheme)
  }
}

private enum CodeTestHelpers {
  static func find(_ root: NodeDescriptor, key: String) -> NodeDescriptor? {
    if root.key == key { return root }
    for child in root.children {
      if let found = Self.find(child, key: key) { return found }
    }
    return nil
  }

  static func collectTextNodes(in root: NodeDescriptor) -> [NodeDescriptor] {
    var result: [NodeDescriptor] = []
    if root.text != nil { result.append(root) }
    for child in root.children {
      result.append(contentsOf: Self.collectTextNodes(in: child))
    }
    return result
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

  static func countPixels(
    in fb: RGBA8Framebuffer,
    where predicate: (RGBA8Pixel) -> Bool
  ) -> Int {
    var count = 0
    for y in 0..<fb.height {
      for x in 0..<fb.width where predicate(fb.pixel(x: x, y: y)) {
        count += 1
      }
    }
    return count
  }
}

private let languageSamples: [CodeLanguage: String] = [
  .swift: "@AppActor public func run(_ n: Int) -> Bool { return n == 42 } // ok",
  .rust: "#[inline] pub fn sum<'a>(x: &'a usize) -> u64 { r#\"raw\"#; 10 }",
  .typescript: "export const id: number = `hi`; // ts",
  .javascript: "function greet(x) { return 'hello ' + x; }",
  .tsx: "export const View = () => <Button label=\"ok\" />;",
  .jsx: "const el = <div className='box'>42</div>;",
  .python: "@staticmethod def fib(n: int) -> int: return n # comment",
  .go: "package main; func add(a int) int { return a + 1 }",
  .c: "#include <stdio.h> int main(void) { return 0; }",
  .cpp: "constexpr auto x = nullptr; // c++",
  .objc: "@interface Foo : NSObject; BOOL ok = YES;",
  .csharp: "public sealed record Item(int Count);",
  .java: "@Override public final class App { int x = 7; }",
  .kotlin: "data class User(val id: Int) /* nested */",
  .scala: "sealed trait Expr; case class Num(v: Int)",
  .zig: "pub fn main() void { const x: u32 = 9; }",
  .ruby: "def greet(name) return :ok if name end # rb",
  .php: "function run($count) { return $count + 1; }",
  .lua: "local function f(x) return x + 1 end -- lua",
  .elixir: "defmodule App do def run, do: :ok end",
  .erlang: "run(X) -> case X of true -> 1 end. % erl",
  .haskell: "data Maybe a = Nothing | Just a {- hs -}",
  .ocaml: "let rec fact n = if n <= 1 then 1 else n (* ml *)",
  .fsharp: "let value = async { return 42 } // fs",
  .clojure: "(defn add [a b] (+ a b)) ; clj",
  .dart: "final class Box { Future<int> load() async => 1; }",
  .julia: "struct Vec; x::Float64 end #= jl =#",
  .r: "fn <- function(x) { if (TRUE) return(x) }",
  .sql: "SELECT id, name FROM users WHERE active = TRUE; -- q",
  .graphql: "type Query { user(id: ID!): String @auth }",
  .html: "<div class=\"card\"><!-- hi -->Hello</div>",
  .xml: "<svg viewBox=\"0 0 24 24\"><path d=\"M0 0\"/></svg>",
  .css: "@media screen { color: #FF8800; width: 12px; }",
  .scss: "$primary: #3366FF; // scss comment",
  .json: "{\"enabled\": true, \"count\": 12}",
  .jsonc: "{ \"ok\": true } // comment",
  .yaml: "enabled: true # yaml config",
  .toml: "[package] # toml header",
  .ini: "[section] ; ini section",
  .markdown: "# Heading with `inline`",
  .shell: "export PATH=\"$HOME/bin\" # sh",
  .fish: "set -gx EDITOR nvim # fish",
  .powershell: "function Test-Run { $x = 1 } <# ps #>",
  .dockerfile: "FROM swift:6.4 AS builder",
  .makefile: "build: $(SRCS) # make target",
  .cmake: "cmake_minimum_required(VERSION 3.28)",
  .nix: "let x = ''hello''; in if true then x else \"\"",
  .hcl: "resource \"aws_s3_bucket\" \"logs\" { count = 1 }",
  .protobuf: "message Event { repeated string tags = 1; }",
  .wgsl: "@vertex fn vs_main() -> vec4f { return vec4f(0.0); }",
  .msl: "vertex float4 vert_main(constant float4 *p) { return *p; }",
  .glsl: "uniform vec4 uColor; void main() { float x = 1.0; }",
  .regex: "^[a-z0-9_]+\\d{2,4}$",
  .diff: "+let added = true",
  .csv: "\"Alpha, Inc.\",42,ready",
  .plain: "plain unhighlighted text 123",
]

@Suite("SerenaCode — Tokenizer, Incremental Highlighting, CodeView & SplitDiffView")
struct CodeTokenizerAndViewsTests {
  init() { ensureTestGPUBackendRegistered() }

  private func assertValidUTF8Lossless(_ line: String, language: CodeLanguage) -> [SyntaxToken] {
    let bytes = Array(line.utf8)
    let tokens = CodeTokenizer.tokenize(line, language: language)
    #expect(tokens.map(\.text).joined() == line, "Lossless mismatch for \(language.rawValue)")
    var cursor = 0
    for token in tokens {
      let lo = token.byteRange.lowerBound
      let hi = token.byteRange.upperBound
      #expect(lo == cursor)
      #expect(hi <= bytes.count && hi >= lo)
      if lo < bytes.count { #expect((bytes[lo] & 0xC0) != 0x80) }
      if hi < bytes.count { #expect((bytes[hi] & 0xC0) != 0x80) }
      #expect(!token.text.unicodeScalars.contains("\u{FFFD}"))
      cursor = hi
    }
    #expect(cursor == bytes.count)
    return tokens
  }

  @Test("All 56 CodeLanguage cases tokenize losslessly with alias/extension resolution & UTF-8")
  func allFiftySixLanguagesLosslessAndUTF8() {
    #expect(CodeLanguage.allCases.count == 56)
    let utf8Line = "let caf\u{00E9} = \"\u{1F680} \u{65E5}\u{672C}\u{8A9E}\" // caf\u{00E9}"
    for lang in CodeLanguage.allCases {
      let sample = languageSamples[lang] ?? "sample"
      let tokens = assertValidUTF8Lossless(sample, language: lang)
      if lang != .plain {
        #expect(tokens.contains { $0.kind != .plain })
      }
      _ = assertValidUTF8Lossless(utf8Line, language: lang)
    }

    #expect(CodeLanguage.fromInfoString("tsx") == .tsx)
    #expect(CodeLanguage.fromInfoString("jsonc") == .jsonc)
    #expect(CodeLanguage.fromInfoString("py") == .python)
    #expect(CodeLanguage.fromInfoString("c++") == .cpp)
    #expect(CodeLanguage.fromInfoString("metal") == .msl)
    #expect(CodeLanguage.fromInfoString("tf") == .hcl)
    #expect(CodeLanguage.fromFileExtension("Sources/App.swift") == .swift)
    #expect(CodeLanguage.fromFileExtension("Dockerfile") == .dockerfile)
    #expect(CodeLanguage.fromFileExtension("Makefile") == .makefile)
    #expect(CodeLanguage.fromFileExtension("CMakeLists.txt") == .cmake)
    #expect(CodeLanguage.fromFileExtension(".wgsl") == .wgsl)
    #expect(CodeLanguage.fromFileExtension("patch.diff") == .diff)
  }

  @Test("Multiline LineLexState handles nested comments, fences, incremental edits & StepBudget")
  func multilineIncrementalAndStepBudget() {
    let swiftLines = ["/* outer", "  /* inner", "  nested */", "outer */", "let x = 1"]
    let swiftRes = CodeTokenizer.tokenizeLines(swiftLines, language: .swift)
    #expect(swiftRes[0].endState.mode == .blockComment && swiftRes[0].endState.nestingDepth == 1)
    #expect(swiftRes[1].endState.mode == .blockComment && swiftRes[1].endState.nestingDepth == 2)
    #expect(swiftRes[2].endState.mode == .blockComment && swiftRes[2].endState.nestingDepth == 1)
    #expect(swiftRes[3].endState.mode == .normal)
    #expect(swiftRes[4].tokens.contains { $0.kind == .keyword && $0.text == "let" })

    let mdRes = CodeTokenizer.tokenizeLines(
      ["```swift", "let count = 42", "```", "plain text"], language: .markdown
    )
    #expect(mdRes[0].endState.mode == .markdownFence)
    #expect(mdRes[1].tokens.contains { $0.kind == .keyword && $0.text == "let" })
    #expect(mdRes[2].endState.mode == .normal)

    var doc = IncrementalSyntaxDocument(
      lines: ["let a = 1", "let b = 2", "end */", "let c = 3", "let d = 4"], language: .swift
    )
    let r = doc.replaceLine(at: 0, with: "/* open")
    #expect(r == 0..<3 && doc.lastRelexedLineCount == 3)
    #expect(doc.tokens(forLine: 1).allSatisfy { $0.kind == .comment })
    #expect(doc.state(afterLine: 2) == .initial)

    let huge = String(repeating: "const a=1+2;", count: 9_000)
    let budgeted = CodeTokenizer.tokenizeLine(
      huge, language: .javascript, initialState: .initial, stepBudget: StepBudget(maxSteps: 512)
    )
    #expect(budgeted.hitBudget == true)
    #expect(budgeted.tokens.map(\.text).joined() == huge)
    #expect(budgeted.tokens.last?.byteRange.upperBound == huge.utf8.count)
  }

  @Test("CodeView.splitSourceLines handles CRLF, standalone CR, mixed endings, and 50k O(n)")
  func splitSourceLinesAndLinearTime() {
    #expect(CodeView.splitSourceLines("") == [])
    #expect(CodeView.splitSourceLines("a\r\nb\r\nc") == ["a", "b", "c"])
    #expect(CodeView.splitSourceLines("a\rb\rc") == ["a", "b", "c"])
    #expect(CodeView.splitSourceLines("a\r\nb\nc\rd") == ["a", "b", "c", "d"])
    #expect(CodeView.splitSourceLines("line1\r\n") == ["line1", ""])
    #expect(CodeView.splitSourceLines("a\r\n\r\nb") == ["a", "", "b"])

    let trailing = "let s = \"abc\\"
    let escaped = assertValidUTF8Lossless(trailing, language: .swift)
    #expect(escaped.last?.kind == .string)

    let fiftyK = String(repeating: "$", count: 50_000)
    let clock = ContinuousClock()
    let start = clock.now
    let tokens = CodeTokenizer.tokenize(fiftyK, language: .swift)
    #expect(tokens.count == 1 && tokens[0].kind == .plain)
    #expect(start.duration(to: clock.now) < Duration.milliseconds(500))
  }

  @Test("CodeView lowers each line to one rich Text node with spans, coalescing, and theming")
  @AppActor
  func codeViewRichTextGPUAndTheme() async throws {
    let sampleLine = "let git = await StudioGitService.load()"
    let indentedLine = "  return 42 // done"
    let theme = Theme.dark
    let syntax = SyntaxPalette.forTheme(theme)

    let host = await SerenaAppHost.start(
      root: VStack(alignment: .leading, spacing: 8) {
        CodeView(
          lines: [sampleLine, indentedLine, ""],
          language: .swift,
          showLineNumbers: true,
          fontSize: 14,
          lineHeight: 22,
          keyPrefix: "code-rt"
        )
        .alignSelf(.stretch)
        CodeView(
          lines: ["plain text with spaces"],
          language: .plain,
          showLineNumbers: false,
          keyPrefix: "code-plain"
        )
        .alignSelf(.stretch)
        CodeView(
          lines: ["foo(())"],
          language: .swift,
          showLineNumbers: false,
          keyPrefix: "code-coal"
        )
        .alignSelf(.stretch)
      }
      .padding(12)
      .background(theme.palette.canvas),
      width: 520,
      height: 220,
      theme: theme,
      preferNativeWebGPU: true
    )

    let desc = host.lowerDescriptor()
    let line1 = try #require(CodeTestHelpers.find(desc, key: "code-rt.line.1"))
    let codeNode1 = line1.children[1]
    #expect(codeNode1.children.isEmpty && codeNode1.text?.0 == sampleLine)
    #expect(CodeTestHelpers.span(in: codeNode1, matching: "let")?.color == syntax.keyword)
    #expect(CodeTestHelpers.span(in: codeNode1, matching: "StudioGitService")?.color == syntax.type)

    let plainLine = try #require(CodeTestHelpers.find(desc, key: "code-plain.line.1"))
    #expect(plainLine.children.first?.textSpans.isEmpty == true)

    let coalLine = try #require(CodeTestHelpers.find(desc, key: "code-coal.line.1"))
    #expect(coalLine.children.first?.textSpans.count == 1)
    #expect(coalLine.children.first?.textSpans[0].range == 3..<7)

    _ = try await host.commitAndRender(at: 0.0)
    let meta = try PNGCodec.validate(try await host.capturePNG())
    #expect(meta.width == 520 && meta.height == 220)
    let fb = await host.pipeline.framebuffer()
    #expect(CodeTestHelpers.countPixels(in: fb) { Int($0.r) + Int($0.g) + Int($0.b) > 260 } > 120)

    let themeModel = ThemeToggleCodeModel()
    let themeHost = await SerenaAppHost.start(
      root: ThemeToggleCodeView(model: themeModel),
      width: 320,
      height: 120,
      theme: .light
    )
    _ = try await themeHost.commitAndRender(at: 0.0)
    let lightNode = try #require(
      CodeTestHelpers.find(themeHost.lowerDescriptor(), key: "theme-code-box")
    )
    #expect(lightNode.visual.background == Theme.light.palette.surfaceSubtle)
    themeModel.isDark = true
    _ = try await themeHost.commitAndRender(at: 0.05)
    let darkNode = try #require(
      CodeTestHelpers.find(themeHost.lowerDescriptor(), key: "theme-code-box")
    )
    #expect(darkNode.visual.background == Theme.dark.palette.surfaceSubtle)
  }

  @Test("SplitDiffView pairs changes and emits rich Text nodes in split and unified modes")
  @AppActor
  func splitDiffViewModesAndRichText() async throws {
    let diffLines = [
      DiffLine(id: "h1", kind: .hunkHeader, text: "@@ -1,2 +1,3 @@"),
      DiffLine(id: "r1", kind: .removed, oldLineNumber: 1, text: "let old = load()"),
      DiffLine(
        id: "a1", kind: .added, newLineNumber: 1, text: "let git = await StudioGitService.load()"
      ),
      DiffLine(id: "a2", kind: .added, newLineNumber: 2, text: "return git"),
    ]
    let splitRows = SplitDiffView.buildSplitRows(from: diffLines)
    #expect(splitRows.count == 3)
    #expect(splitRows[0].hunkHeader == "@@ -1,2 +1,3 @@")
    #expect(splitRows[1].left?.id == "r1" && splitRows[1].right?.id == "a1")
    #expect(splitRows[2].left == nil && splitRows[2].right?.id == "a2")

    let host = await SerenaAppHost.start(
      root: VStack(alignment: .leading, spacing: 8) {
        SplitDiffView(
          lines: diffLines, language: .swift, mode: .split, title: "App.swift", keyPrefix: "sd"
        )
        .alignSelf(.stretch)
        SplitDiffView(
          lines: diffLines, language: .swift, mode: .unified, title: "App.swift", keyPrefix: "ud"
        )
        .alignSelf(.stretch)
      }
      .padding(8),
      width: 680,
      height: 300,
      theme: .dark
    )

    let desc = host.lowerDescriptor()
    let splitRow = try #require(CodeTestHelpers.find(desc, key: "sd.s.1"))
    let splitAdded = try #require(
      CodeTestHelpers.collectTextNodes(in: splitRow).first {
        $0.text?.0 == "let git = await StudioGitService.load()"
      }
    )
    #expect(splitAdded.children.isEmpty && !splitAdded.textSpans.isEmpty)

    let unifiedRow = try #require(CodeTestHelpers.find(desc, key: "ud.u.2"))
    let unifiedAdded = try #require(
      CodeTestHelpers.collectTextNodes(in: unifiedRow).first {
        $0.text?.0 == "let git = await StudioGitService.load()"
      }
    )
    #expect(unifiedAdded.children.isEmpty && !unifiedAdded.textSpans.isEmpty)

    _ = try await host.commitAndRender(at: 0.0)
    let meta = try PNGCodec.validate(try await host.capturePNG())
    #expect(meta.width == 680 && meta.height == 300)
  }
}
