private import SerenaA11y
public import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Classification of one line inside a unified or split diff.
@frozen
public enum DiffLineKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case context = 0
  case added = 1
  case removed = 2
  case hunkHeader = 3
}

/// Single line entry in a code diff hunk.
public struct DiffLine: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  public let kind: DiffLineKind
  public let oldLineNumber: Int?
  public let newLineNumber: Int?
  public let text: String

  public init(
    id: String,
    kind: DiffLineKind,
    oldLineNumber: Int? = nil,
    newLineNumber: Int? = nil,
    text: String
  ) {
    self.id = id
    self.kind = kind
    self.oldLineNumber = oldLineNumber
    self.newLineNumber = newLineNumber
    self.text = text
  }
}

/// Layout presentation mode for `SplitDiffView`.
@frozen
public enum DiffMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case unified = 0
  case split = 1
}

/// Side-by-side paired diff row derived from a linear `[DiffLine]` sequence.
public struct SplitDiffRow: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  public let hunkHeader: String?
  public let left: DiffLine?
  public let right: DiffLine?

  public init(
    id: String,
    hunkHeader: String? = nil,
    left: DiffLine? = nil,
    right: DiffLine? = nil
  ) {
    self.id = id
    self.hunkHeader = hunkHeader
    self.left = left
    self.right = right
  }
}

/// Syntax-highlighted unified or side-by-side split diff viewer with semantic added/removed
/// tinting.
public struct SplitDiffView: View {
  public let lines: [DiffLine]
  public let language: CodeLanguage
  public let mode: DiffMode
  public let title: String?
  public let fontSize: Float
  public let lineHeight: Float
  public let scrollOffset: Double
  public let viewportHeight: Float?
  public let keyPrefix: String?
  public let onScroll: (@AppActor (Float) -> Void)?
  public let provenance: SourceProvenance

  public init(
    lines: [DiffLine],
    language: CodeLanguage = .plain,
    mode: DiffMode = .split,
    title: String? = nil,
    fontSize: Float = 12.5,
    lineHeight: Float = 20,
    scrollOffset: Double = 0,
    viewportHeight: Float? = nil,
    keyPrefix: String? = nil,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.lines = lines
    self.language = language
    self.mode = mode
    self.title = title
    self.fontSize = fontSize.isFinite ? max(fontSize, 8) : 12.5
    self.lineHeight = lineHeight.isFinite ? max(lineHeight, 14) : 20
    self.scrollOffset = scrollOffset.isFinite ? max(scrollOffset, 0.0) : 0.0
    self.viewportHeight = viewportHeight
    self.keyPrefix = keyPrefix
    self.onScroll = onScroll
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Pairs consecutive `.removed` and `.added` runs side-by-side for `.split` presentation.
  public static func buildSplitRows(from lines: [DiffLine]) -> [SplitDiffRow] {
    var rows: [SplitDiffRow] = []
    var idx = 0
    while idx < lines.count {
      let line = lines[idx]
      switch line.kind {
      case .hunkHeader:
        rows.append(SplitDiffRow(id: "hunk-\(idx)-\(line.id)", hunkHeader: line.text))
        idx += 1
      case .context:
        rows.append(SplitDiffRow(id: "ctx-\(idx)-\(line.id)", left: line, right: line))
        idx += 1
      case .removed, .added:
        var removed: [DiffLine] = []
        var added: [DiffLine] = []
        let blockStart = idx
        while idx < lines.count && (lines[idx].kind == .removed || lines[idx].kind == .added) {
          if lines[idx].kind == .removed {
            removed.append(lines[idx])
          } else {
            added.append(lines[idx])
          }
          idx += 1
        }
        let pairCount = max(removed.count, added.count)
        for pairIdx in 0..<pairCount {
          let leftLine = pairIdx < removed.count ? removed[pairIdx] : nil
          let rightLine = pairIdx < added.count ? added[pairIdx] : nil
          rows.append(
            SplitDiffRow(
              id: "chg-\(blockStart)-\(pairIdx)",
              left: leftLine,
              right: rightLine
            )
          )
        }
      }
    }
    return rows
  }

  public var body: some View {
    let theme = UIEnvironment.current.theme
    let syntax = SyntaxPalette.forTheme(theme)
    let prefix = keyPrefix ?? "diff"
    let monoStyle = TextStyle(
      fontFamily: "JetBrains Mono",
      fontSize: fontSize,
      weight: .regular,
      color: syntax.plain,
      lineHeightMultiple: 1.25
    )

    VStack(alignment: .stretch, spacing: 0) {
      if let title, !title.isEmpty {
        HStack(alignment: .center, spacing: theme.spacing.sm) {
          Text(title)
            .font(theme.typography.callout)
            .fontWeight(.semiBold)
            .foregroundColor(theme.palette.foreground)
          Spacer()
          Badge(mode == .split ? "Split" : "Unified", variant: .neutral)
        }
        .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
        .fill(theme.palette.surfaceSubtle)
        Divider()
      }

      if mode == .unified {
        unifiedBody(theme: theme, syntax: syntax, monoStyle: monoStyle, prefix: prefix)
      } else {
        splitBody(theme: theme, syntax: syntax, monoStyle: monoStyle, prefix: prefix)
      }
    }
    .fill(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .clipToBounds(true)
    .role(.group)
    .label(title ?? "Diff Viewer")
  }

  @AppActor
  private func unifiedBody(
    theme: Theme,
    syntax: SyntaxPalette,
    monoStyle: TextStyle,
    prefix: String
  ) -> some View {
    DiffListContainer(
      count: lines.count,
      rowHeight: lineHeight,
      viewportHeight: viewportHeight,
      scrollOffset: scrollOffset,
      onScroll: onScroll
    ) { idx in
      unifiedRow(
        line: lines[idx],
        theme: theme,
        syntax: syntax,
        monoStyle: monoStyle,
        key: "\(prefix).u.\(idx)"
      )
    }
  }

  @AppActor
  private func splitBody(
    theme: Theme,
    syntax: SyntaxPalette,
    monoStyle: TextStyle,
    prefix: String
  ) -> some View {
    let rows = Self.buildSplitRows(from: lines)
    return DiffListContainer(
      count: rows.count,
      rowHeight: lineHeight,
      viewportHeight: viewportHeight,
      scrollOffset: scrollOffset,
      onScroll: onScroll
    ) { idx in
      splitRow(
        row: rows[idx],
        theme: theme,
        syntax: syntax,
        monoStyle: monoStyle,
        key: "\(prefix).s.\(idx)"
      )
    }
  }

  @AppActor
  private func unifiedRow(
    line: DiffLine,
    theme: Theme,
    syntax: SyntaxPalette,
    monoStyle: TextStyle,
    key: String
  ) -> StyledView {
    if line.kind == .hunkHeader {
      return HStack(alignment: .center, spacing: theme.spacing.sm) {
        Text(line.text)
          .font(monoStyle)
          .fontWeight(.semiBold)
          .foregroundColor(theme.palette.accent)
      }
      .padding(horizontal: theme.spacing.md, vertical: 2)
      .frame(width: .percent(1.0), minHeight: .points(lineHeight))
      .fill(theme.palette.accentSubtle)
      .id(key)
    }

    let bg = lineBackground(for: line.kind, theme: theme)
    let marker = lineMarker(for: line.kind)
    let markerColor = lineMarkerColor(for: line.kind, theme: theme)
    let tokens = CodeTokenizer.tokenize(line.text, language: language)
    let oldLabel = line.oldLineNumber.map(String.init) ?? ""
    let newLabel = line.newLineNumber.map(String.init) ?? ""

    return HStack(alignment: .center, spacing: 0) {
      HStack(alignment: .center, justify: .end, spacing: 0) {
        Text(oldLabel).font(monoStyle).foregroundColor(theme.palette.foregroundSubtle)
      }
      .frame(width: 38)
      .padding(right: 6)
      .flexShrink(0)
      HStack(alignment: .center, justify: .end, spacing: 0) {
        Text(newLabel).font(monoStyle).foregroundColor(theme.palette.foregroundSubtle)
      }
      .frame(width: 38)
      .padding(right: 6)
      .flexShrink(0)
      Text(marker)
        .font(monoStyle)
        .fontWeight(.bold)
        .foregroundColor(markerColor)
        .frame(width: 16)
        .flexShrink(0)
      CodeView.tokenStrip(tokens: tokens, monoStyle: monoStyle, syntax: syntax)
        .flexGrow(1)
    }
    .padding(horizontal: theme.spacing.xs)
    .frame(width: .percent(1.0), minHeight: .points(lineHeight))
    .fill(bg)
    .id(key)
  }

  @AppActor
  private func splitRow(
    row: SplitDiffRow,
    theme: Theme,
    syntax: SyntaxPalette,
    monoStyle: TextStyle,
    key: String
  ) -> StyledView {
    if let hunk = row.hunkHeader {
      return HStack(alignment: .center, spacing: 0) {
        Text(hunk)
          .font(monoStyle)
          .fontWeight(.semiBold)
          .foregroundColor(theme.palette.accent)
      }
      .padding(horizontal: theme.spacing.md, vertical: 2)
      .frame(width: .percent(1.0), minHeight: .points(lineHeight))
      .fill(theme.palette.accentSubtle)
      .id(key)
    }

    return HStack(alignment: .stretch, spacing: 0) {
      splitSideCell(
        line: row.left,
        lineNumber: row.left?.oldLineNumber,
        theme: theme,
        syntax: syntax,
        monoStyle: monoStyle
      )
      Divider(orientation: .vertical)
      splitSideCell(
        line: row.right,
        lineNumber: row.right?.newLineNumber,
        theme: theme,
        syntax: syntax,
        monoStyle: monoStyle
      )
    }
    .frame(width: .percent(1.0), minHeight: .points(lineHeight))
    .id(key)
  }

  @AppActor
  private func splitSideCell(
    line: DiffLine?,
    lineNumber: Int?,
    theme: Theme,
    syntax: SyntaxPalette,
    monoStyle: TextStyle
  ) -> StyledView {
    guard let line else {
      return Box()
        .frame(width: .points(0), minHeight: .points(lineHeight))
        .flexGrow(1)
        .flexShrink(1)
        .fill(theme.palette.surfaceSubtle)
    }
    let bg = lineBackground(for: line.kind, theme: theme)
    let marker = lineMarker(for: line.kind)
    let markerColor = lineMarkerColor(for: line.kind, theme: theme)
    let tokens = CodeTokenizer.tokenize(line.text, language: language)
    let numberText = lineNumber.map(String.init) ?? ""

    return HStack(alignment: .center, spacing: 0) {
      HStack(alignment: .center, justify: .end, spacing: 0) {
        Text(numberText).font(monoStyle).foregroundColor(theme.palette.foregroundSubtle)
      }
      .frame(width: 36)
      .padding(right: 6)
      .flexShrink(0)
      Text(marker)
        .font(monoStyle)
        .fontWeight(.bold)
        .foregroundColor(markerColor)
        .frame(width: 14)
        .flexShrink(0)
      CodeView.tokenStrip(tokens: tokens, monoStyle: monoStyle, syntax: syntax)
        .flexGrow(1)
    }
    .padding(horizontal: theme.spacing.xs)
    .frame(width: .points(0), minHeight: .points(lineHeight))
    .flexGrow(1)
    .flexShrink(1)
    .fill(bg)
    .clipToBounds(true)
  }

  private func lineBackground(for kind: DiffLineKind, theme: Theme) -> Color {
    switch kind {
    case .context: return theme.palette.surface
    case .added: return theme.palette.success.scaledOpacity(by: 0.16)
    case .removed: return theme.palette.danger.scaledOpacity(by: 0.16)
    case .hunkHeader: return theme.palette.accentSubtle
    }
  }

  private func lineMarker(for kind: DiffLineKind) -> String {
    switch kind {
    case .context: return " "
    case .added: return "+"
    case .removed: return "-"
    case .hunkHeader: return "@"
    }
  }

  private func lineMarkerColor(for kind: DiffLineKind, theme: Theme) -> Color {
    switch kind {
    case .context: return theme.palette.foregroundSubtle
    case .added: return theme.palette.success
    case .removed: return theme.palette.danger
    case .hunkHeader: return theme.palette.accent
    }
  }
}

private struct DiffListContainer<Row: View>: View {
  let count: Int
  let rowHeight: Float
  let viewportHeight: Float?
  let scrollOffset: Double
  let onScroll: (@AppActor (Float) -> Void)?
  let rowBuilder: @AppActor (Int) -> Row

  var body: some View {
    if let viewportHeight {
      VirtualList(
        totalCount: count,
        rowHeight: rowHeight,
        overscan: 4,
        scrollOffset: scrollOffset,
        viewportHeight: viewportHeight,
        onScroll: onScroll,
        rowBuilder: rowBuilder
      )
    } else {
      VStack(alignment: .stretch, spacing: 0) {
        ForEach(0..<count, id: \.self) { idx in
          rowBuilder(idx)
        }
      }
    }
  }
}
