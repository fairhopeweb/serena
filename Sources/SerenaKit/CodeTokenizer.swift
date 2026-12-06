public import SerenaCore
public import SerenaUI

/// Supported languages for pure-Swift syntax highlighting in `CodeView`, `SplitDiffView`, and
/// `MarkdownView`.
@frozen
public enum CodeLanguage: String, Sendable, Equatable, Hashable, CaseIterable {
  case swift
  case rust
  case typescript
  case json
  case markdown
  case shell
  case plain

  /// Maps a Markdown fenced-code info string (e.g. `"swift"`, `"rs"`, `"ts"`, `"bash"`) to a
  /// `CodeLanguage`.
  public static func fromInfoString(_ info: String?) -> Self {
    guard let raw = info else { return .plain }
    let trimmed = raw.trimmingASCIIWhitespace().lowercased()
    let token = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).first
    switch token {
    case "swift":
      return .swift
    case "rust", "rs":
      return .rust
    case "ts", "tsx", "typescript", "js", "jsx", "javascript":
      return .typescript
    case "json", "jsonc":
      return .json
    case "md", "markdown":
      return .markdown
    case "sh", "bash", "zsh", "shell":
      return .shell
    default:
      return .plain
    }
  }
}

/// Semantic token classification emitted by `CodeTokenizer.tokenize(_:language:)`.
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
public struct SyntaxPalette: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let plain: Color
  public let keyword: Color
  public let type: Color
  public let string: Color
  public let number: Color
  public let comment: Color
  public let attribute: Color
  public let punctuation: Color
  public let `operator`: Color

  public static func forTheme(_ theme: Theme) -> Self {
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
  public func color(for kind: SyntaxTokenKind) -> Color {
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

/// Fast, pure-Swift, zero-regex deterministic single-line syntax tokenizer.
///
/// Guarantees lossless O(n) UTF-8 byte coverage (`tokens.map(\.text).joined() == line`).
public enum CodeTokenizer {
  internal static let swiftKeywords: Set<String> = [
    "actor", "any", "as", "associatedtype", "async", "await", "borrowing", "break", "case",
    "catch", "class", "consuming", "continue", "default", "defer", "deinit", "do", "else",
    "enum", "extension", "fallthrough", "false", "fileprivate", "for", "func", "guard", "if",
    "import", "in", "indirect", "infix", "init", "inout", "internal", "is", "isolated", "let",
    "macro", "mutating", "nil", "nonisolated", "nonmutating", "open", "operator", "override",
    "package", "postfix", "precedencegroup", "prefix", "private", "protocol", "public", "repeat",
    "rethrows", "return", "self", "Self", "sending", "some", "static", "struct", "subscript",
    "super", "switch", "throw", "throws", "true", "try", "typealias", "unsafe", "var", "weak",
    "where", "while",
  ]

  internal static let rustKeywords: Set<String> = [
    "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum",
    "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move",
    "mut", "pub", "ref", "return", "self", "Self", "static", "struct", "super", "trait", "true",
    "type", "unsafe", "use", "where", "while",
  ]

  internal static let rustBuiltinTypes: Set<String> = [
    "bool", "char", "f32", "f64", "i8", "i16", "i32", "i64", "i128", "isize", "str",
    "u8", "u16", "u32", "u64", "u128", "usize",
  ]

  internal static let tsKeywords: Set<String> = [
    "abstract", "as", "async", "await", "boolean", "break", "case", "catch", "class", "const",
    "continue", "debugger", "declare", "default", "delete", "do", "else", "enum", "export",
    "extends", "false", "finally", "for", "from", "function", "get", "if", "implements", "import",
    "in", "infer", "instanceof", "interface", "is", "keyof", "let", "module", "namespace", "never",
    "new", "null", "number", "object", "of", "override", "private", "protected", "public",
    "readonly", "return", "satisfies", "set", "static", "string", "super", "switch", "symbol",
    "this", "throw", "true", "try", "type", "typeof", "undefined", "unique", "unknown", "var",
    "void", "while", "with", "yield",
  ]

  internal static let jsonKeywords: Set<String> = ["true", "false", "null"]

  internal static let shellKeywords: Set<String> = [
    "case", "cd", "do", "done", "echo", "elif", "else", "esac", "exit", "export", "false", "fi",
    "for", "function", "if", "in", "local", "readonly", "return", "set", "shift", "then", "true",
    "unset", "until", "while",
  ]

  /// Tokenizes one source line into lossless syntax tokens covering `0..<line.utf8.count`.
  public static func tokenize(_ line: String, language: CodeLanguage) -> [SyntaxToken] {
    let bytes = Array(line.utf8)
    guard !bytes.isEmpty else { return [] }
    if language == .plain {
      return [SyntaxToken(kind: .plain, text: line, byteRange: 0..<bytes.count)]
    }
    if language == .markdown {
      return Self.tokenizeMarkdownLine(bytes)
    }

    var tokens: [SyntaxToken] = []
    var pendingPlain: Range<Int>?
    var idx = 0
    while idx < bytes.count {
      let (kind, nextIdx) = Self.scanNextToken(bytes: bytes, from: idx, language: language)
      let boundedEnd = min(max(nextIdx, idx + 1), bytes.count)
      Self.recordToken(
        kind: kind,
        start: idx,
        end: boundedEnd,
        bytes: bytes,
        pendingPlain: &pendingPlain,
        into: &tokens
      )
      idx = boundedEnd
    }
    Self.flushPlain(&pendingPlain, bytes: bytes, into: &tokens)
    return tokens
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

extension String {
  internal func trimmingASCIIWhitespace() -> String {
    let bytes = Array(utf8)
    var start = 0
    while start < bytes.count && Self.isTrimByte(bytes[start]) { start += 1 }
    var end = bytes.count
    while end > start && Self.isTrimByte(bytes[end - 1]) { end -= 1 }
    return String(decoding: bytes[start..<end], as: UTF8.self)
  }

  private static func isTrimByte(_ b: UInt8) -> Bool {
    b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
  }
}
