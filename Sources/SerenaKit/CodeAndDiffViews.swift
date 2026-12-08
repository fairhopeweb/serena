private import SerenaA11y
public import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
internal import SerenaText
public import SerenaUI

/// Line-numbered `JetBrains Mono` syntax-highlighted code viewer with optional `VirtualList`
/// virtualization.
public struct CodeView: View {
  public let lines: [String]
  public let language: CodeLanguage
  public let startingLineNumber: Int
  public let highlightedLines: Set<Int>
  public let showLineNumbers: Bool
  public let fontSize: Float
  public let lineHeight: Float
  public let scrollOffset: Double
  public let viewportHeight: Float?
  public let keyPrefix: String?
  public let onScroll: (@AppActor (Float) -> Void)?
  public let onSelectLine: (@AppActor (Int) -> Void)?
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    _ source: String,
    language: CodeLanguage = .swift,
    startingLineNumber: Int = 1,
    highlightedLines: Set<Int> = [],
    showLineNumbers: Bool = true,
    fontSize: Float = 13,
    lineHeight: Float = 20,
    scrollOffset: Double = 0,
    viewportHeight: Float? = nil,
    keyPrefix: String? = nil,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    onSelectLine: (@AppActor (Int) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      lines: Self.splitSourceLines(source),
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
  }

  public init(
    lines: [String],
    language: CodeLanguage = .swift,
    startingLineNumber: Int = 1,
    highlightedLines: Set<Int> = [],
    showLineNumbers: Bool = true,
    fontSize: Float = 13,
    lineHeight: Float = 20,
    scrollOffset: Double = 0,
    viewportHeight: Float? = nil,
    keyPrefix: String? = nil,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    onSelectLine: (@AppActor (Int) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.lines = lines
    self.language = language
    self.startingLineNumber = max(startingLineNumber, 1)
    self.highlightedLines = highlightedLines
    self.showLineNumbers = showLineNumbers
    self.fontSize = fontSize.isFinite ? max(fontSize, 8) : 13
    self.lineHeight = lineHeight.isFinite ? max(lineHeight, 14) : 20
    self.scrollOffset = scrollOffset.isFinite ? max(scrollOffset, 0.0) : 0.0
    self.viewportHeight = viewportHeight
    self.keyPrefix = keyPrefix
    self.onScroll = onScroll
    self.onSelectLine = onSelectLine
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Splits `source` on UTF-8 line endings (`\r\n`, `\n`, and standalone `\r`).
  public static func splitSourceLines(_ source: String) -> [String] {
    guard !source.isEmpty else { return [] }
    return MarkdownParser.splitLines(source)
  }

  public var body: some View {
    codeContainer(theme: theme)
  }

  @AppActor
  private func codeContainer(theme: Theme) -> StyledView {
    let syntax = SyntaxPalette.forTheme(theme)
    let prefix = keyPrefix ?? "code"
    let maxLineNumber = startingLineNumber + max(lines.count - 1, 0)
    let gutterWidth = Float(max(String(maxLineNumber).count, 2)) * (fontSize * 0.65) + 16.0

    let listView: StyledView
    if let viewportHeight {
      listView = VirtualList(
        totalCount: lines.count,
        rowHeight: lineHeight,
        overscan: 4,
        scrollOffset: scrollOffset,
        viewportHeight: viewportHeight,
        onScroll: onScroll
      ) { idx in
        codeLineRow(
          index: idx,
          gutterWidth: gutterWidth,
          theme: theme,
          syntax: syntax,
          prefix: prefix
        )
      }
      .updatingStyle { _ in }
    } else {
      listView = VStack(alignment: .stretch, spacing: 0) {
        ForEach(0..<lines.count, id: \.self) { idx in
          codeLineRow(
            index: idx,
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
      .fill(theme.palette.surfaceSubtle)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.md)
      .clipToBounds(true)
      .role(.group)
      .label("Code (\(language.rawValue))")
  }

  @AppActor
  private func codeLineRow(
    index: Int,
    gutterWidth: Float,
    theme: Theme,
    syntax: SyntaxPalette,
    prefix: String
  ) -> StyledView {
    let lineNumber = startingLineNumber + index
    let isHighlighted = highlightedLines.contains(lineNumber)
    let lineText = lines[index]
    let tokens = CodeTokenizer.tokenize(lineText, language: language)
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
          .textAlignment(.trailing)
          .maxLines(1)
          .foregroundColor(
            isHighlighted ? theme.palette.accent : theme.palette.foregroundSubtle
          )
          .frame(width: gutterWidth)
          .padding(right: theme.spacing.sm)
          .flexShrink(0)
      }
      Self.tokenStrip(tokens: tokens, monoStyle: monoStyle, syntax: syntax)
        .padding(horizontal: theme.spacing.sm)
        .flexGrow(1)
    }
    .frame(width: .percent(1.0), minHeight: .points(lineHeight))
    .fill(isHighlighted ? theme.palette.accentSubtle : .clear)
    .role(.listItem)
    .label("Line \(lineNumber)")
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
    syntax: SyntaxPalette
  ) -> StyledView {
    if tokens.isEmpty {
      return Text(" ", style: monoStyle)
        .maxLines(1)
        .foregroundColor(syntax.plain)
        .clipToBounds(true)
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
    return Text(styledRuns: runs, style: monoStyle)
      .maxLines(1)
      .clipToBounds(true)
  }
}
