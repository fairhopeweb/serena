package import SerenaCore
package import SerenaUI

/// Supported languages (55 real languages + `.plain`) for pure-Swift incremental syntax
/// highlighting in `CodeView`, `SplitDiffView`, and `MarkdownView`.
@frozen
public enum CodeLanguage: String, Sendable, Equatable, Hashable, CaseIterable {
  case swift
  case rust
  case typescript
  case javascript
  case tsx
  case jsx
  case python
  case go
  case c
  case cpp
  case objc
  case csharp
  case java
  case kotlin
  case scala
  case zig
  case ruby
  case php
  case lua
  case elixir
  case erlang
  case haskell
  case ocaml
  case fsharp
  case clojure
  case dart
  case julia
  case r
  case sql
  case graphql
  case html
  case xml
  case css
  case scss
  case json
  case jsonc
  case yaml
  case toml
  case ini
  case markdown
  case shell
  case fish
  case powershell
  case dockerfile
  case makefile
  case cmake
  case nix
  case hcl
  case protobuf
  case wgsl
  case msl
  case glsl
  case regex
  case diff
  case csv
  case plain

  /// Maps a Markdown fenced-code info string (e.g. `"swift"`, `"rs"`, `"tsx"`, `"bash"`) to a
  /// `CodeLanguage`.
  public static func fromInfoString(_ info: String?) -> Self {
    guard let raw = info else { return .plain }
    let trimmed = raw.trimmingASCIIWhitespace().lowercasedASCII()
    let token = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).first
    guard let first = token else { return .plain }
    return Self.lookupAlias(String(first))
  }

  /// Maps a file extension (with or without leading `.`) or filename (such as `"Dockerfile"`,
  /// `"Makefile"`, `"CMakeLists.txt"`, or `"Sources/App.swift"`) to a `CodeLanguage`.
  public static func fromFileExtension(_ extensionOrPath: String) -> Self {
    let trimmed = extensionOrPath.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return .plain }
    let lastComponent =
      trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? trimmed
    let lowerName = lastComponent.lowercasedASCII()

    if lowerName == "dockerfile" || lowerName.hasPrefix("dockerfile.")
      || lowerName == "containerfile"
    {
      return .dockerfile
    }
    if lowerName == "makefile" || lowerName == "gnumakefile" || lowerName == "bsdmakefile" {
      return .makefile
    }
    if lowerName == "cmakelists.txt" {
      return .cmake
    }

    if let dot = lowerName.lastIndex(of: ".") {
      let ext = String(lowerName[lowerName.index(after: dot)...])
      if !ext.isEmpty {
        return Self.lookupAlias(ext)
      }
    }
    return Self.lookupAlias(lowerName)
  }

  internal var compactTag: UInt8 {
    let idx = Self.allCases.firstIndex(of: self) ?? (Self.allCases.count - 1)
    return UInt8(clamping: idx)
  }

  internal static func fromCompactTag(_ tag: UInt8) -> Self {
    let idx = Int(tag)
    let cases = Self.allCases
    guard idx >= 0 && idx < cases.count else { return .plain }
    return cases[idx]
  }

  private static func lookupAlias(_ token: String) -> Self {
    if let direct = Self(rawValue: token) { return direct }
    switch token {
    case "rs": return .rust
    case "ts", "mts", "cts": return .typescript
    case "js", "mjs", "cjs": return .javascript
    case "py", "pyi", "python3": return .python
    case "golang": return .go
    case "h": return .c
    case "c++", "cc", "cxx", "hpp", "hh", "hxx": return .cpp
    case "objective-c", "objectivec", "m", "mm": return .objc
    case "cs", "c#": return .csharp
    case "kt", "kts": return .kotlin
    case "sc", "sbt": return .scala
    case "rb", "rake", "gemspec": return .ruby
    case "phtml": return .php
    case "ex", "exs": return .elixir
    case "erl", "hrl": return .erlang
    case "hs", "lhs": return .haskell
    case "ml", "mli": return .ocaml
    case "fs", "fsi", "fsx", "f#": return .fsharp
    case "clj", "cljs", "cljc", "edn": return .clojure
    case "jl": return .julia
    case "rmd": return .r
    case "psql", "mysql", "sqlite": return .sql
    case "gql": return .graphql
    case "htm", "xhtml", "svelte", "vue": return .html
    case "svg", "plist", "csproj", "xsl", "xsd": return .xml
    case "sass", "less": return .scss
    case "geojson", "webmanifest": return .json
    case "json5": return .jsonc
    case "yml": return .yaml
    case "cfg", "conf", "properties", "editorconfig": return .ini
    case "md", "mdx": return .markdown
    case "sh", "bash", "zsh", "ksh", "env": return .shell
    case "ps1", "psm1", "psd1", "pwsh": return .powershell
    case "docker", "containerfile": return .dockerfile
    case "make", "mk", "gnumakefile": return .makefile
    case "cmakelists": return .cmake
    case "tf", "tfvars", "terraform": return .hcl
    case "proto": return .protobuf
    case "metal": return .msl
    case "vert", "frag", "comp", "geom", "tesc", "tese": return .glsl
    case "regexp", "re": return .regex
    case "patch": return .diff
    case "tsv": return .csv
    case "text", "txt": return .plain
    default: return .plain
    }
  }
}

/// Semantic token classification emitted by `CodeTokenizer`.
@frozen
public enum SyntaxTokenKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case plain = 0
  case keyword = 1
  case type = 2
  case string = 3
  case number = 4
  case comment = 5
  case attribute = 6
  case punctuation = 7
  case `operator` = 8
}

/// Single lossless syntax token with its exact UTF-8 byte range inside the source line.
public struct SyntaxToken: Sendable, Equatable, Hashable {
  public let kind: SyntaxTokenKind
  public let text: String
  public let byteRange: Range<Int>

  public init(kind: SyntaxTokenKind, text: String, byteRange: Range<Int>) {
    self.kind = kind
    self.text = text
    self.byteRange = byteRange
  }
}

/// Theme-derived perceptual OKLab syntax highlighting palette (brand-free).
@frozen
package struct SyntaxPalette: BitwiseCopyable, Sendable, Equatable, Hashable {
  package let plain: Color
  package let keyword: Color
  package let type: Color
  package let string: Color
  package let number: Color
  package let comment: Color
  package let attribute: Color
  package let punctuation: Color
  package let `operator`: Color

  package static func forTheme(_ theme: Theme) -> Self {
    let p = theme.palette
    if theme.colorScheme == .dark {
      return Self(
        plain: p.foreground,
        keyword: Palette.oklab(l: 0.76, a: 0.14, b: -0.09),
        type: Palette.oklab(l: 0.80, a: -0.09, b: -0.08),
        string: Palette.oklab(l: 0.78, a: -0.10, b: 0.11),
        number: Palette.oklab(l: 0.81, a: 0.05, b: 0.13),
        comment: p.foregroundSubtle,
        attribute: Palette.oklab(l: 0.77, a: 0.11, b: 0.09),
        punctuation: p.foregroundMuted,
        operator: Palette.oklab(l: 0.75, a: -0.05, b: -0.12)
      )
    }
    return Self(
      plain: p.foreground,
      keyword: Palette.oklab(l: 0.48, a: 0.16, b: -0.10),
      type: Palette.oklab(l: 0.47, a: -0.10, b: -0.10),
      string: Palette.oklab(l: 0.46, a: -0.12, b: 0.09),
      number: Palette.oklab(l: 0.50, a: 0.08, b: 0.13),
      comment: p.foregroundSubtle,
      attribute: Palette.oklab(l: 0.50, a: 0.13, b: 0.08),
      punctuation: p.foregroundMuted,
      operator: Palette.oklab(l: 0.48, a: -0.04, b: -0.14)
    )
  }

  /// Resolves the syntax color matching `kind`.
  package func color(for kind: SyntaxTokenKind) -> Color {
    switch kind {
    case .plain: return plain
    case .keyword: return keyword
    case .type: return type
    case .string: return string
    case .number: return number
    case .comment: return comment
    case .attribute: return attribute
    case .punctuation: return punctuation
    case .operator: return `operator`
    }
  }
}

/// Compact bitwise-copyable incremental line-boundary lexer state propagated across source lines.
@frozen
package struct LineLexState: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Multiline construct currently open at a line boundary.
  @frozen
  package enum Mode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
    case normal = 0
    case blockComment = 1
    case multilineString = 2
    case xmlTag = 3
    case markdownFence = 4
  }

  /// Default initial state at the start of a document.
  package static let initial = LineLexState()

  package var mode: Mode
  /// Nesting depth for nested block comments (`/* */`, `{- -}`, `(* *)`, `#= =#`), raw-string
  /// `#` delimiter count (Rust), or `=` count (Lua long brackets).
  package var nestingDepth: UInt16
  /// Opening delimiter byte (`"`, `'`, backtick, `[`, `~`, etc.) for multiline strings/fences.
  package var delimiter: UInt8
  /// Compact `CodeLanguage` tag for embedded Markdown fenced code blocks.
  package var subLanguageTag: UInt8

  @inlinable
  package init(
    mode: Mode = .normal,
    nestingDepth: UInt16 = 0,
    delimiter: UInt8 = 0,
    subLanguageTag: UInt8 = 0
  ) {
    self.mode = mode
    self.nestingDepth = nestingDepth
    self.delimiter = delimiter
    self.subLanguageTag = subLanguageTag
  }
}

/// Deterministic scan-step budget preventing pathological or minified lines from stalling
/// `@AppActor`.
@frozen
public struct StepBudget: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Default per-line budget (sufficient for standard source lines while capping minified blobs).
  public static let `default` = StepBudget(maxSteps: 4_096)
  /// Effectively unbounded budget for batch/offline analysis.
  public static let unlimited = StepBudget(maxSteps: Int.max)

  public let maxSteps: Int

  @inlinable
  public init(maxSteps: Int) {
    self.maxSteps = max(maxSteps, 1)
  }
}

/// Result of incrementally tokenizing a single source line.
public struct LineTokenizeResult: Sendable, Equatable {
  public let tokens: [SyntaxToken]
  package let endState: LineLexState
  public let hitBudget: Bool

  package init(tokens: [SyntaxToken], endState: LineLexState, hitBudget: Bool) {
    self.tokens = tokens
    self.endState = endState
    self.hitBudget = hitBudget
  }
}

/// Fast, pure-Swift, zero-regex deterministic incremental syntax tokenizer supporting 55 languages.
///
/// Guarantees lossless O(n) UTF-8 byte coverage (`tokens.map(\.text).joined() == line`).
public enum CodeTokenizer {
  /// Tokenizes one standalone source line into lossless syntax tokens covering
  /// `0..<line.utf8.count`.
  public static func tokenize(_ line: String, language: CodeLanguage) -> [SyntaxToken] {
    tokenizeLine(line, language: language, initialState: .initial, stepBudget: .default).tokens
  }

  /// Incrementally tokenizes one source line starting from `initialState`, bounded by `stepBudget`.
  package static func tokenizeLine(
    _ line: String,
    language: CodeLanguage,
    initialState: LineLexState = .initial,
    stepBudget: StepBudget = .default
  ) -> LineTokenizeResult {
    let bytes = Array(line.utf8)
    guard !bytes.isEmpty else {
      return LineTokenizeResult(tokens: [], endState: initialState, hitBudget: false)
    }
    if language == .plain {
      let token = SyntaxToken(kind: .plain, text: line, byteRange: 0..<bytes.count)
      return LineTokenizeResult(tokens: [token], endState: .initial, hitBudget: false)
    }
    let grammar = CodeLanguageGrammar.grammar(for: language)
    var state = initialState
    var hitBudget = false
    let tokens = Self.scanLine(
      bytes: bytes,
      language: language,
      grammar: grammar,
      state: &state,
      stepBudget: stepBudget,
      hitBudget: &hitBudget
    )
    return LineTokenizeResult(tokens: tokens, endState: state, hitBudget: hitBudget)
  }

  /// Tokenizes a sequence of lines, propagating `LineLexState` across line boundaries.
  public static func tokenizeLines(
    _ lines: [String],
    language: CodeLanguage,
    stepBudget: StepBudget = .default
  ) -> [LineTokenizeResult] {
    var results: [LineTokenizeResult] = []
    results.reserveCapacity(lines.count)
    var state = LineLexState.initial
    for line in lines {
      let result = tokenizeLine(
        line,
        language: language,
        initialState: state,
        stepBudget: stepBudget
      )
      results.append(result)
      state = result.endState
    }
    return results
  }

  internal static func recordToken(
    kind: SyntaxTokenKind,
    start: Int,
    end: Int,
    bytes: [UInt8],
    pendingPlain: inout Range<Int>?,
    into tokens: inout [SyntaxToken]
  ) {
    guard end > start else { return }
    if kind == .plain {
      if let existing = pendingPlain {
        pendingPlain = existing.lowerBound..<end
      } else {
        pendingPlain = start..<end
      }
      return
    }
    Self.flushPlain(&pendingPlain, bytes: bytes, into: &tokens)
    let sliceText = String(decoding: bytes[start..<end], as: UTF8.self)
    tokens.append(SyntaxToken(kind: kind, text: sliceText, byteRange: start..<end))
  }

  internal static func flushPlain(
    _ pendingPlain: inout Range<Int>?,
    bytes: [UInt8],
    into tokens: inout [SyntaxToken]
  ) {
    guard let range = pendingPlain else { return }
    pendingPlain = nil
    let text = String(decoding: bytes[range], as: UTF8.self)
    tokens.append(SyntaxToken(kind: .plain, text: text, byteRange: range))
  }
}
