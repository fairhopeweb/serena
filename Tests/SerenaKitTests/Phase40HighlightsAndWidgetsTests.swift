import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaImage
import SerenaKit
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@AppActor
@Observable
private final class Phase40WidgetsModel {
  var date = CalendarDate(clampingYear: 2024, month: 2, day: 28)
  var time = ClockTime(hour: 14, minute: 30, second: 0)
  var color = OKLCHColor(lightness: 0.62, chroma: 0.18, hue: 250).toColor()
  var selectedLang: String? = "swift"
  var numericValue: Double = 25.0
  var sliderRange: ClosedRange<Double> = 20.0...80.0
  var shortcut: ShortcutSpec? = ShortcutSpec(key: .k, modifiers: [.meta, .shift])
  var zoomState = ZoomPanState(scale: 1.0, offset: .zero, minScale: 0.5, maxScale: 4.0)
}

private struct Phase40WidgetsHarnessView: View {
  let model: Phase40WidgetsModel
  let dockModel: DockWorkspaceModel

  var body: some View {
    let options = [
      ComboboxOption(id: "swift", label: "Swift", detail: "6.4"),
      ComboboxOption(id: "rust", label: "Rust", detail: "1.85"),
      ComboboxOption(id: "zig", label: "Zig", detail: "0.14"),
    ]
    let minDate = CalendarDate(clampingYear: 2024, month: 2, day: 10)
    let maxDate = CalendarDate(clampingYear: 2024, month: 3, day: 15)

    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 8) {
        DatePicker(
          "Release",
          selection: Binding(get: { model.date }, set: { model.date = $0 }),
          in: minDate...maxDate,
          keyPrefix: "dp"
        )
        VStack(alignment: .leading, spacing: 6) {
          TimeField(
            "Alarm",
            time: Binding(get: { model.time }, set: { model.time = $0 }),
            use24Hour: false,
            showSeconds: true,
            keyPrefix: "tf"
          )
          ColorPicker(
            "Accent",
            selection: Binding(get: { model.color }, set: { model.color = $0 }),
            keyPrefix: "cp"
          )
        }
      }
      HStack(alignment: .top, spacing: 8) {
        Combobox(
          "Language",
          selection: Binding(get: { model.selectedLang }, set: { model.selectedLang = $0 }),
          options: options,
          keyPrefix: "cb"
        )
        NumberField(
          "Opacity",
          value: Binding(get: { model.numericValue }, set: { model.numericValue = $0 }),
          in: 0.0...100.0,
          step: 5.0,
          precision: 1,
          keyPrefix: "nf"
        )
        RangeSlider(
          "Budget",
          range: Binding(get: { model.sliderRange }, set: { model.sliderRange = $0 }),
          in: 0.0...100.0,
          step: 5.0,
          minSeparation: 10.0,
          keyPrefix: "rs"
        )
        ShortcutRecorder(
          "Palette",
          shortcut: Binding(get: { model.shortcut }, set: { model.shortcut = $0 }),
          conflictPredicate: { spec in
            spec == ShortcutSpec(key: .k, modifiers: [.meta, .shift])
              ? "Conflicts with Search" : nil
          },
          keyPrefix: "sr"
        )
      }
      HStack(alignment: .top, spacing: 8) {
        ZoomPanView(
          state: Binding(get: { model.zoomState }, set: { model.zoomState = $0 }),
          keyPrefix: "zp"
        ) {
          Text("Canvas Content").padding(12)
        }
        .frame(width: 220, height: 120)

        DockWorkspace(model: dockModel, keyPrefix: "dk") { tab in
          Text("Body: \(tab.title)").padding(6)
        }
        .frame(width: 340, height: 120)
      }
    }
    .padding(8)
    .frame(width: .percent(1.0), height: .percent(1.0))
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

@Suite("Wave 40B — 55-Language Incremental Highlighter")
struct Phase40SyntaxHighlighterTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("All 56 CodeLanguage cases tokenize cleanly and losslessly with alias/extension resolution")
  func allFiftySixLanguagesLossless() {
    #expect(CodeLanguage.allCases.count == 56)
    for lang in CodeLanguage.allCases {
      let sample = languageSamples[lang] ?? "sample"
      let tokens = CodeTokenizer.tokenize(sample, language: lang)
      #expect(tokens.map(\.text).joined() == sample, "Lossless check failed for \(lang.rawValue)")
      var cursor = 0
      for tok in tokens {
        #expect(tok.byteRange.lowerBound == cursor)
        #expect(tok.byteRange.upperBound == cursor + tok.text.utf8.count)
        cursor = tok.byteRange.upperBound
      }
      #expect(cursor == sample.utf8.count)
      if lang != .plain {
        #expect(
          tokens.contains { $0.kind != .plain },
          "Expected semantic highlight token for \(lang.rawValue)"
        )
      }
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

  @Test("Multiline LineLexState handles nested comments, strings, HTML, and Markdown fences")
  func multilineLexStatesAndConvergence() {
    let swiftLines = ["/* outer", "  /* inner", "  nested */", "outer */", "let x = 1"]
    let swiftRes = CodeTokenizer.tokenizeLines(swiftLines, language: .swift)
    #expect(swiftRes[0].endState.mode == .blockComment && swiftRes[0].endState.nestingDepth == 1)
    #expect(swiftRes[1].endState.mode == .blockComment && swiftRes[1].endState.nestingDepth == 2)
    #expect(swiftRes[2].endState.mode == .blockComment && swiftRes[2].endState.nestingDepth == 1)
    #expect(swiftRes[3].endState.mode == .normal)
    #expect(swiftRes[4].tokens.contains { $0.kind == .keyword && $0.text == "let" })

    let hsRes = CodeTokenizer.tokenizeLines(
      ["{- a {- b", "-} c", "-} let x = 1"], language: .haskell
    )
    #expect(hsRes[0].endState.nestingDepth == 2)
    #expect(hsRes[1].endState.nestingDepth == 1)
    #expect(hsRes[2].endState.mode == .normal)

    let mlRes = CodeTokenizer.tokenizeLines(["(* a", "b *) let x = 1"], language: .ocaml)
    #expect(mlRes[0].endState.mode == .blockComment && mlRes[1].endState.mode == .normal)

    let luaRes = CodeTokenizer.tokenizeLines(
      ["--[=[ start", "still ]]", "end ]=] local x = 1"], language: .lua
    )
    #expect(luaRes[0].endState.mode == .blockComment && luaRes[1].endState.mode == .blockComment)
    #expect(luaRes[2].endState.mode == .normal)

    let mdLines = ["```swift", "let count = 42", "```", "plain text"]
    let mdRes = CodeTokenizer.tokenizeLines(mdLines, language: .markdown)
    #expect(mdRes[0].endState.mode == .markdownFence)
    #expect(mdRes[1].tokens.contains { $0.kind == .keyword && $0.text == "let" })
    #expect(mdRes[2].endState.mode == .normal)

    var docLines = ["/* header", "line 1", "*/"]
    for i in 0..<200 { docLines.append("let v\(i) = \(i)") }
    var doc = IncrementalSyntaxDocument(lines: docLines, language: .swift)
    #expect(doc.lastRelexedLineCount == 203)

    let relexedRange = doc.replaceLine(at: 1, with: "updated comment body")
    #expect(relexedRange == 1..<2 && doc.lastRelexedLineCount == 1)

    var doc2 = IncrementalSyntaxDocument(
      lines: ["let a = 1", "let b = 2", "end */", "let c = 3", "let d = 4"], language: .swift
    )
    let r2 = doc2.replaceLine(at: 0, with: "/* open")
    #expect(r2 == 0..<3 && doc2.lastRelexedLineCount == 3)
    #expect(doc2.tokens(forLine: 1).allSatisfy { $0.kind == .comment })
    #expect(doc2.state(afterLine: 2) == .initial)

    var docC = IncrementalSyntaxDocument(
      lines: ["int a = 1;", "int b = 2;", "/* end */", "int c = 3;"], language: .c
    )
    let rc = docC.replaceLine(at: 0, with: "/* open")
    #expect(rc == 0..<3 && docC.lastRelexedLineCount == 3 && docC.state(afterLine: 2) == .initial)
  }

  @Test("StepBudget protects @AppActor on 100 KB minified lines while remaining 100% lossless")
  func stepBudgetMinifiedProtection() {
    let huge = String(repeating: "const a=1+2;", count: 9_000)
    #expect(huge.utf8.count > 100_000)
    let result = CodeTokenizer.tokenizeLine(
      huge, language: .javascript, initialState: .initial, stepBudget: StepBudget(maxSteps: 512)
    )
    #expect(result.hitBudget == true)
    #expect(result.tokens.map(\.text).joined() == huge)
    #expect(result.tokens.last?.byteRange.upperBound == huge.utf8.count)
  }
}

@Suite("Wave 40B — Rich Developer & Form Widgets")
struct Phase40RichWidgetsTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("CalendarDate leap-year, weekday, and month arithmetic match proleptic Gregorian rules")
  func calendarDateMath() throws {
    #expect(MemoryLayout<GPUInstance>.size == 128)
    #expect(CalendarDate.isLeapYear(2000) == true)
    #expect(CalendarDate.isLeapYear(1900) == false)
    #expect(CalendarDate.isLeapYear(2024) == true)
    #expect(CalendarDate.isLeapYear(2100) == false)
    #expect(CalendarDate.daysInMonth(year: 2024, month: 2) == 29)
    #expect(CalendarDate.daysInMonth(year: 2023, month: 2) == 28)
    #expect(CalendarDate(year: 2023, month: 2, day: 29) == nil)

    let epoch = try #require(CalendarDate(year: 1970, month: 1, day: 1))
    #expect(epoch.daysSinceEpoch == 0 && epoch.weekday == .thursday)
    #expect(CalendarDate(daysSinceEpoch: 0) == epoch)

    let y2k = try #require(CalendarDate(year: 2000, month: 1, day: 1))
    #expect(y2k.weekday == .saturday)
    #expect(CalendarDate(daysSinceEpoch: y2k.daysSinceEpoch) == y2k)

    let jan31 = try #require(CalendarDate(year: 2024, month: 1, day: 31))
    #expect(jan31.addingMonths(1).isoString == "2024-02-29")
    #expect(jan31.addingMonths(13).isoString == "2025-02-28")
    #expect(jan31.addingDays(29).isoString == "2024-02-29")
  }

  @Test("OKLCHColor round-trips perceptual values, clamps out-of-gamut chromas, and parses hex")
  func oklchColorAndHexMath() throws {
    let parsed = try #require(OKLCHColor.parseHex("#3B82F6"))
    let lch = OKLCHColor(parsed)
    #expect(OKLCHColor.formatHex(lch.toColor()) == "#3B82F6")

    let withAlpha = try #require(OKLCHColor.parseHex("#10203080"))
    #expect(OKLCHColor.formatHex(withAlpha, includeAlpha: true) == "#10203080")
    #expect(OKLCHColor.parseHex("not-a-color") == nil)

    let extreme = OKLCHColor(lightness: 0.75, chroma: 0.4, hue: 140, alpha: 1.0).toColor()
    #expect(extreme.red.isFinite && extreme.red >= 0 && extreme.red <= 1)
    #expect(extreme.green.isFinite && extreme.green >= 0 && extreme.green <= 1)
    #expect(extreme.blue.isFinite && extreme.blue >= 0 && extreme.blue <= 1)
  }

  @Test("RangeSlider, NumberField, Combobox, ShortcutSpec, ZoomPanState, and DockNode pure math")
  func widgetPureMathInvariants() {
    let r1 = RangeSliderMath.updateLower(90, current: 20...80, in: 0...100, minSeparation: 10)
    #expect(r1 == 70...80)
    let r2 = RangeSliderMath.updateUpper(10, current: 20...80, in: 0...100, minSeparation: 10)
    #expect(r2 == 20...30)
    let r3 = RangeSliderMath.sanitize(-50.0...200.0, in: 0...100, minSeparation: 15)
    #expect(r3 == 0.0...100.0)
    let r4 = RangeSliderMath.sanitize(50.0...52.0, in: 0...100, minSeparation: 15)
    #expect(r4.lowerBound >= 0 && r4.upperBound <= 100 && r4.upperBound - r4.lowerBound >= 15)
    let r5 = RangeSliderMath.updateLower(.nan, current: 20...80, in: 0...100, minSeparation: 10)
    #expect(r5 == 0...80)
    let r6 = RangeSliderMath.updateUpper(
      .infinity, current: 20...80, in: 0...100, minSeparation: 10
    )
    #expect(r6 == 20...30)

    #expect(NumberFieldMath.clamp(Double.nan, bounds: 10...50) == 10)
    #expect(NumberFieldMath.step(48, delta: 5, bounds: 0...50) == 50)
    let scrubbed = NumberFieldMath.scrub(
      startValue: 10, deltaX: 30, step: 2, pixelsPerStep: 6, bounds: 0...100
    )
    #expect(scrubbed == 20)
    #expect(NumberFieldMath.format(-0.0001, precision: 2) == "0.00")

    let opts = [
      ComboboxOption(id: 1, label: "Swift", detail: "Apple"),
      ComboboxOption(id: 2, label: "Rust", detail: "Systems"),
    ]
    #expect(ComboboxFilter.filter(opts, query: "sys").map(\.id) == [2])
    #expect(ComboboxFilter.filter(opts, query: "xyz").isEmpty)

    let spec = ShortcutSpec(key: .k, modifiers: [.meta, .shift])
    #expect(spec.formattedGlyphs == "\u{2318}\u{21E7}K")
    #expect(spec.badgeTokens == ["\u{2318}", "\u{21E7}", "K"])

    var zp = ZoomPanState(scale: 1.0, offset: SIMD2(10, 20), minScale: 0.5, maxScale: 4.0)
    let focal = SIMD2<Float>(150, 90)
    let beforeContent = zp.contentPoint(for: focal)
    zp.zoomIn(factor: 2.0, around: focal)
    #expect(abs(zp.scale - 2.0) < 1e-4)
    let afterContent = zp.contentPoint(for: focal)
    #expect(abs(beforeContent.x - afterContent.x) < 1e-3)
    #expect(abs(beforeContent.y - afterContent.y) < 1e-3)
    zp.setScale(.nan, around: SIMD2(.infinity, .nan))
    #expect(zp.scale.isFinite && zp.offset.x.isFinite && zp.offset.y.isFinite)
    zp.reset()
    #expect(zp.scale == 1.0 && zp.offset == .zero)

    let leftTabs = [DockTab(id: "t1", title: "Editor"), DockTab(id: "t2", title: "Diff")]
    let leftPane = DockPane(id: "left", tabs: leftTabs)
    let rightPane = DockPane(id: "right", tabs: [DockTab(id: "t3", title: "Console")])
    let tree = DockNode.pane(leftPane)
      .splittingPane("left", axis: .horizontal, with: rightPane, splitID: "s1", ratio: 0.6)
      .selectingTab("t2", inPane: "left")
      .settingRatio(0.99, forSplit: "s1")
    #expect(tree.pane(withID: "left")?.activeTabID == "t2")
    if case .split(_, _, let ratio, _, _) = tree {
      #expect(ratio <= 0.85)
    } else {
      Issue.record("Expected split node")
    }
    let collapsed = tree.closingTab("t3", inPane: "right")
    #expect(collapsed?.allPanes.map(\.id) == ["left"])
  }

  @Test("Charts handle valid, empty, single-point, constant, and NaN/Inf datasets safely")
  @AppActor
  func chartsRenderAndEdgeCaseSafety() async throws {
    let validSeries = [
      ChartSeries(id: "cpu", name: "CPU", values: [12, 34, 28, 65, 48]),
      ChartSeries(id: "mem", name: "RAM", values: [40, 42, 45, 50, 52]),
    ]
    let adversarialSeries = [
      ChartSeries(
        id: "bad",
        name: "Bad",
        points: [
          ChartPoint(x: .nan, y: 1),
          ChartPoint(x: 1, y: .infinity),
          ChartPoint(x: 2, y: 5),
        ]
      )
    ]
    let constantSeries = [ChartSeries(id: "flat", name: "Flat", values: [7, 7, 7])]

    #expect(ChartGeometry.computeBounds(series: []).isEmpty)
    let boundsConst = ChartGeometry.computeBounds(series: constantSeries)
    #expect(!boundsConst.isEmpty && boundsConst.maxY > boundsConst.minY)
    let boundsAdv = ChartGeometry.computeBounds(series: adversarialSeries)
    #expect(!boundsAdv.isEmpty && boundsAdv.maxX > boundsAdv.minX)

    let host = await SerenaAppHost.start(
      root: VStack(alignment: .leading, spacing: 6) {
        LineChart(series: validSeries, title: "Telemetry", width: 220, height: 90)
        AreaChart(series: constantSeries, title: "Constant", width: 220, height: 70)
        BarChart(series: adversarialSeries, title: "Adversarial", width: 220, height: 70)
        LineChart(series: [], title: "Empty", width: 220, height: 50)
        Sparkline(values: [1, 4, .nan, 2, 8], width: 80, height: 24)
        Sparkline(values: [], width: 80, height: 24)
      }.padding(8),
      width: 280,
      height: 460
    )
    _ = try await host.commitAndRender(at: 0.0)
    let png = try await host.capturePNG()
    _ = try PNGCodec.validate(png)
  }

  @Test("Rich widgets mount, render, and respond to pointer, keyboard, and semantic interactions")
  @AppActor
  func richWidgetsInteractiveEndToEnd() async throws {
    let model = Phase40WidgetsModel()
    let dockModel = DockWorkspaceModel(
      root: .split(
        id: "main",
        axis: .horizontal,
        ratio: 0.5,
        first: .pane(
          DockPane(
            id: "editor",
            tabs: [
              DockTab(id: "a", title: "App.swift"),
              DockTab(id: "b", title: "Model.swift"),
            ]
          )
        ),
        second: .pane(DockPane(id: "logs", tabs: [DockTab(id: "c", title: "Logs")]))
      )
    )
    let host = await SerenaAppHost.start(
      root: Phase40WidgetsHarnessView(model: model, dockModel: dockModel),
      width: 900,
      height: 620
    )
    _ = try await host.commitAndRender(at: 0.0)

    #expect(await host.invokeSemanticAction(.press, on: "dp.day.2024-02-29") == true)
    #expect(model.date.isoString == "2024-02-29")

    #expect(await host.invokeSemanticAction(.press, on: "tf.ampm") == true)
    #expect(model.time.hour == 2)
    #expect(await host.invokeSemanticAction(.press, on: "tf.hour.inc") == true)
    #expect(model.time.hour == 3)

    let previousColor = model.color
    #expect(await host.invokeSemanticAction(.press, on: "cp.swatch.0") == true)
    #expect(model.color != previousColor)

    #expect(await host.invokeSemanticAction(.press, on: "nf.inc") == true)
    #expect(model.numericValue == 30.0)
    #expect(await host.invokeSemanticAction(.press, on: "nf.dec") == true)
    #expect(model.numericValue == 25.0)

    #expect(await host.invokeSemanticAction(.press, on: "cb.toggle") == true)
    _ = try await host.commitAndRender(at: 0.02)
    #expect(await host.invokeSemanticAction(.press, on: "cb.opt.1") == true)
    #expect(model.selectedLang == "rust")

    #expect(host.semanticTree.node(forKey: "sr.conflict") != nil)
    #expect(await host.invokeSemanticAction(.press, on: "sr.clear") == true)
    #expect(model.shortcut == nil)

    #expect(await host.invokeSemanticAction(.press, on: "zp.zoomIn") == true)
    #expect(model.zoomState.scale > 1.1)
    #expect(await host.invokeSemanticAction(.press, on: "zp.reset") == true)
    #expect(model.zoomState.scale == 1.0)

    #expect(await host.invokeSemanticAction(.press, on: "dk.pane.editor.tab.b") == true)
    #expect(dockModel.root?.pane(withID: "editor")?.activeTabID == "b")
    #expect(await host.invokeSemanticAction(.press, on: "dk.pane.logs.close.c") == true)
    #expect(dockModel.root?.allPanes.map(\.id) == ["editor"])

    _ = try await host.commitAndRender(at: 0.05)
    let png = try await host.capturePNG()
    _ = try PNGCodec.validate(png)
  }
}
