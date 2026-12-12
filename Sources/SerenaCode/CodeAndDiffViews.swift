package import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
internal import SerenaText
public import SerenaUI

/// Line-numbered `JetBrains Mono` syntax-highlighted code viewer with optional virtualized `List`
/// backing. Omit `scrollOffset` to let the list retain its own wheel position, or provide it
/// with `onScroll` for external control. Line numbers are clamped to a contiguous `Int` range.
public struct CodeView: View {
  private var input: CodeInput
  @State private(set) var highlighting = CodeHighlighting()
  package let language: CodeLanguage
  package let startingLineNumber: Int
  package let highlightedLines: Set<Int>
  package let showLineNumbers: Bool
  package let fontSize: Float
  package let lineHeight: Float
  package let scrollOffset: Double?
  package let viewportHeight: Float?
  package let keyPrefix: String?
  package let onScroll: (@AppActor (Float) -> Void)?
  package let onSelectLine: (@AppActor (Int) -> Void)?
  package let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    _ source: String,
    language: CodeLanguage = .swift,
    startingLineNumber: Int = 1,
    highlightedLines: Set<Int> = [],
    showLineNumbers: Bool = true,
    fontSize: Float = 13,
    lineHeight: Float = 20,
    scrollOffset: Double? = nil,
    viewportHeight: Float? = nil,
    keyPrefix: String? = nil,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    onSelectLine: (@AppActor (Int) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      lines: [],
      language: language,
      startingLineNumber: startingLineNumber,
      highlightedLines: highlightedLines,
      showLineNumbers: showLineNumbers,
      fontSize: fontSize,
      lineHeight: lineHeight,
      scrollOffset: scrollOffset,
      viewportHeight: viewportHeight,
      keyPrefix: keyPrefix,
      onScroll: onScroll,
      onSelectLine: onSelectLine,
      fileID: fileID,
      line: line,
      column: column
    )
    self.input = .source(source)
  }

  public init(
    lines: [String],
    language: CodeLanguage = .swift,
    startingLineNumber: Int = 1,
    highlightedLines: Set<Int> = [],
    showLineNumbers: Bool = true,
    fontSize: Float = 13,
    lineHeight: Float = 20,
    scrollOffset: Double? = nil,
    viewportHeight: Float? = nil,
    keyPrefix: String? = nil,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    onSelectLine: (@AppActor (Int) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.input = .lines(lines)
    self.language = language
    self.startingLineNumber = max(startingLineNumber, 1)
    self.highlightedLines = highlightedLines
    self.showLineNumbers = showLineNumbers
    self.fontSize = fontSize.isFinite ? max(fontSize, 8) : 13
    self.lineHeight = lineHeight.isFinite ? max(lineHeight, 14) : 20
    self.scrollOffset = scrollOffset.map { $0.isFinite ? max($0, 0.0) : 0.0 }
    self.viewportHeight = viewportHeight
    self.keyPrefix = keyPrefix
    self.onScroll = onScroll
    self.onSelectLine = onSelectLine
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Splits `source` on UTF-8 line endings (`\r\n`, `\n`, and standalone `\r`).
  package static func splitSourceLines(_ source: String) -> [String] {
    guard !source.isEmpty else { return [] }
    var lines: [String] = []
    let bytes = Array(source.utf8)
    var lineStart = 0
    var idx = 0
    while idx < bytes.count {
      if bytes[idx] == 0x0A {
        let lineEnd = (idx > lineStart && bytes[idx - 1] == 0x0D) ? (idx - 1) : idx
        lines.append(String(decoding: bytes[lineStart..<lineEnd], as: UTF8.self))
        lineStart = idx + 1
      } else if bytes[idx] == 0x0D {
        lines.append(String(decoding: bytes[lineStart..<idx], as: UTF8.self))
        if idx + 1 < bytes.count && bytes[idx + 1] == 0x0A {
          idx += 1
        }
        lineStart = idx + 1
      }
      idx += 1
    }
    if lineStart <= bytes.count {
      lines.append(String(decoding: bytes[lineStart..<bytes.count], as: UTF8.self))
    }
    return lines
  }

  public var body: some View {
    codeContainer(theme: theme)
  }

  @AppActor
  private func codeContainer(theme: Theme) -> StyledView {
    let document = highlighting.resolve(input, language: language)
    let syntax = SyntaxPalette.forTheme(theme)
    let prefix = keyPrefix ?? "code"
    let lastIndex = max(document.lineCount - 1, 0)
    let firstLine = min(startingLineNumber, Int.max - lastIndex)
    let maxLineNumber = firstLine + lastIndex
    let gutterWidth = Float(max(String(maxLineNumber).count, 2)) * (fontSize * 0.65) + 16.0

    let listView: StyledView
    if let viewportHeight {
      listView = List(
        count: document.lineCount,
        estimatedRowHeight: Double(lineHeight),
        overscan: 4,
        scrollOffset: scrollOffset,
        onScroll: onScroll
      ) { idx in
        codeLineRow(
          lineNumber: firstLine + idx,
          tokens: document.tokens(forLine: idx),
          gutterWidth: gutterWidth,
          theme: theme,
          syntax: syntax,
          prefix: prefix
        )
      }
      .frame(width: .percent(1.0), height: .points(viewportHeight))
    } else {
      listView = VStack(alignment: .leading, spacing: 0) {
        ForEach(0..<document.lineCount, id: \.self) { idx in
          codeLineRow(
            lineNumber: firstLine + idx,
            tokens: document.tokens(forLine: idx),
            gutterWidth: gutterWidth,
            theme: theme,
            syntax: syntax,
            prefix: prefix
          )
        }
      }
      .updatingStyle { _ in }
    }

    return
      listView
      .padding(vertical: theme.spacing.xs)
      .background(theme.palette.surfaceSubtle)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.md)
      .clipToBounds(true)
      .accessibilityLabel("Code (\(language.rawValue))")
  }

  @AppActor
  private func codeLineRow(
    lineNumber: Int,
    tokens: [SyntaxToken],
    gutterWidth: Float,
    theme: Theme,
    syntax: SyntaxPalette,
    prefix: String
  ) -> StyledView {
    let isHighlighted = highlightedLines.contains(lineNumber)
    let monoStyle = TextStyle(
      fontFamily: "JetBrains Mono",
      fontSize: fontSize,
      weight: .regular,
      color: syntax.plain,
      lineHeightMultiple: 1.25
    )

    let base = HStack(alignment: .center, spacing: 0) {
      if showLineNumbers {
        Text("\(lineNumber)")
          .font(monoStyle)
          .multilineTextAlignment(.trailing)
          .lineLimit(1)
          .foregroundStyle(
            isHighlighted ? theme.palette.accent : theme.palette.foregroundSubtle
          )
          .padding(.trailing, theme.spacing.sm)
          .frame(width: gutterWidth, alignment: .trailing)
          .flexShrink(0)
      }
      Self.tokenStrip(
        tokens: tokens,
        monoStyle: monoStyle,
        syntax: syntax,
        horizontalPadding: theme.spacing.sm
      )
      .flexGrow(1)
    }
    .frame(width: .percent(1.0), minHeight: .points(lineHeight))
    .background(isHighlighted ? theme.palette.accentSubtle : .clear)
    .accessibilityLabel("Line \(lineNumber)")
    .id("\(prefix).line.\(lineNumber)")

    guard let onSelectLine else {
      return base
    }
    return
      base
      .focusable(true)
      .onPress {
        onSelectLine(lineNumber)
      }
  }

  @AppActor
  internal static func tokenStrip(
    tokens: [SyntaxToken],
    monoStyle: TextStyle,
    syntax: SyntaxPalette,
    horizontalPadding: Float = 0
  ) -> StyledView {
    if tokens.isEmpty {
      let base = Text(" ", style: monoStyle)
        .lineLimit(1)
        .foregroundStyle(syntax.plain)
      if horizontalPadding > 0 {
        return base.padding(horizontal: horizontalPadding).clipToBounds(true)
      }
      return base.clipToBounds(true)
    }
    var runs: [StyledTextRun] = []
    runs.reserveCapacity(tokens.count)
    var lastKind: SyntaxTokenKind?

    for token in tokens where !token.text.isEmpty {
      if lastKind == token.kind, !runs.isEmpty {
        runs[runs.count - 1].text.append(token.text)
        continue
      }
      lastKind = token.kind
      if token.kind == .plain {
        runs.append(StyledTextRun(text: token.text))
      } else {
        runs.append(
          StyledTextRun(
            text: token.text,
            color: syntax.color(for: token.kind),
            weight: token.kind == .keyword ? .semiBold : .regular
          )
        )
      }
    }
    let text = Text(styledRuns: runs, style: monoStyle).lineLimit(1)
    if horizontalPadding > 0 {
      return text.padding(horizontal: horizontalPadding).clipToBounds(true)
    }
    return text.clipToBounds(true)
  }
}
