package import SerenaCore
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
/// tinting. Omit `scrollOffset` for list-managed scrolling. Unified context lines show the new
/// side’s syntax; split context lines reflect each side’s own lexical state.
public struct SplitDiffView: View {
  package let lines: [DiffLine]
  package let language: CodeLanguage
  package let mode: DiffMode
  package let title: String?
  package let fontSize: Float
  package let lineHeight: Float
  package let scrollOffset: Double?
  package let viewportHeight: Float?
  package let keyPrefix: String?
  package let onScroll: (@AppActor (Float) -> Void)?
  package let provenance: SourceProvenance
  @Environment(\.theme) private var theme
  @State private(set) var highlighting = DiffHighlightingCache()

  public init(
    lines: [DiffLine],
    language: CodeLanguage = .plain,
    mode: DiffMode = .split,
    title: String? = nil,
    fontSize: Float = 12.5,
    lineHeight: Float = 20,
    scrollOffset: Double? = nil,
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
    self.scrollOffset = scrollOffset.map { $0.isFinite ? max($0, 0.0) : 0.0 }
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
    let syntax = SyntaxPalette.forTheme(theme)
    let prefix = keyPrefix ?? "diff"
    let monoStyle = TextStyle(
      fontFamily: "JetBrains Mono",
      fontSize: fontSize,
      weight: .regular,
      color: syntax.plain,
      lineHeightMultiple: 1.25
    )

    VStack(alignment: .leading, spacing: 0) {
      if let title, !title.isEmpty {
        HStack(alignment: .center, spacing: theme.spacing.sm) {
          Text(title)
            .font(theme.typography.callout)
            .fontWeight(.semiBold)
            .foregroundStyle(theme.palette.foreground)
          Spacer()
          Text(mode == .split ? "Split" : "Unified")
            .lineLimit(1)
            .font(theme.typography.caption)
            .fontWeight(.semiBold)
            .foregroundStyle(theme.palette.foregroundMuted)
            .padding(horizontal: 8, vertical: 2)
            .background(theme.palette.surfaceInteractive)
            .cornerRadius(theme.radii.pill)
        }
        .fillCrossAxis()
        .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
        .background(theme.palette.surfaceSubtle)
        Divider()
      }

      diffRowsView(theme: theme, syntax: syntax, monoStyle: monoStyle, prefix: prefix)
        .fillCrossAxis()
    }
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .clipToBounds(true)
    .accessibilityLabel(title ?? "Diff Viewer")
  }
}

extension SplitDiffView {
  @AppActor
  private func diffRowsView(
    theme: Theme,
    syntax: SyntaxPalette,
    monoStyle: TextStyle,
    prefix: String
  ) -> StyledView {
    let document = highlighting.resolve(lines: lines, mode: mode, language: language)
    if mode == .unified {
      return diffListView(count: lines.count) { idx in
        unifiedRow(
          line: lines[idx],
          tokens: lines[idx].kind == .removed
            ? document.oldTokens(at: idx) : document.newTokens(at: idx),
          theme: theme,
          syntax: syntax,
          monoStyle: monoStyle,
          key: "\(prefix).u.\(idx)"
        )
      }
    }
    return diffListView(count: document.splitRows.count) { idx in
      splitRow(
        row: document.splitRows[idx],
        oldTokens: document.oldTokens(at: idx),
        newTokens: document.newTokens(at: idx),
        theme: theme,
        syntax: syntax,
        monoStyle: monoStyle,
        key: "\(prefix).s.\(idx)"
      )
    }
  }

  @AppActor
  private func diffListView(
    count: Int,
    rowBuilder: @escaping @AppActor (Int) -> StyledView
  ) -> StyledView {
    if let viewportHeight {
      return List(
        count: count, estimatedRowHeight: Double(lineHeight), overscan: 4,
        scrollOffset: scrollOffset, onScroll: onScroll, rowContent: rowBuilder
      )
      .frame(width: .percent(1.0), height: .points(viewportHeight))
    }
    return VStack(alignment: .leading, spacing: 0) {
      ForEach(0..<count, id: \.self) { rowBuilder($0) }
    }
    .updatingStyle { _ in }
  }

  @AppActor
  private func unifiedRow(
    line: DiffLine,
    tokens: [SyntaxToken],
    theme: Theme,
    syntax: SyntaxPalette,
    monoStyle: TextStyle,
    key: String
  ) -> StyledView {
    if line.kind == .hunkHeader {
      return Text(line.text)
        .font(monoStyle)
        .lineLimit(1)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.accent)
        .padding(horizontal: theme.spacing.md, vertical: 2)
        .frame(width: .percent(1.0), minHeight: .points(lineHeight))
        .background(theme.palette.accentSubtle)
        .id(key)
    }

    let bg = lineBackground(for: line.kind, theme: theme)
    let marker = lineMarker(for: line.kind)
    let markerColor = lineMarkerColor(for: line.kind, theme: theme)
    let oldLabel = line.oldLineNumber.map(String.init) ?? ""
    let newLabel = line.newLineNumber.map(String.init) ?? ""

    return HStack(alignment: .center, spacing: 0) {
      Text(oldLabel)
        .font(monoStyle)
        .multilineTextAlignment(.trailing)
        .lineLimit(1)
        .foregroundStyle(theme.palette.foregroundSubtle)
        .padding(.trailing, 6)
        .frame(width: 38, alignment: .trailing)
        .flexShrink(0)
      Text(newLabel)
        .font(monoStyle)
        .multilineTextAlignment(.trailing)
        .lineLimit(1)
        .foregroundStyle(theme.palette.foregroundSubtle)
        .padding(.trailing, 6)
        .frame(width: 38, alignment: .trailing)
        .flexShrink(0)
      Text(marker)
        .font(monoStyle)
        .fontWeight(.bold)
        .foregroundStyle(markerColor)
        .frame(width: 16)
        .flexShrink(0)
      CodeView.tokenStrip(tokens: tokens, monoStyle: monoStyle, syntax: syntax)
        .flexGrow(1)
    }
    .padding(horizontal: theme.spacing.xs)
    .frame(width: .percent(1.0), minHeight: .points(lineHeight))
    .background(bg)
    .id(key)
  }

  @AppActor
  private func splitRow(
    row: SplitDiffRow,
    oldTokens: [SyntaxToken],
    newTokens: [SyntaxToken],
    theme: Theme,
    syntax: SyntaxPalette,
    monoStyle: TextStyle,
    key: String
  ) -> StyledView {
    if let hunk = row.hunkHeader {
      return Text(hunk)
        .font(monoStyle)
        .lineLimit(1)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.accent)
        .padding(horizontal: theme.spacing.md, vertical: 2)
        .frame(width: .percent(1.0), minHeight: .points(lineHeight))
        .background(theme.palette.accentSubtle)
        .id(key)
    }

    return HStack(alignment: .center, spacing: 0) {
      splitSideCell(
        line: row.left,
        tokens: oldTokens,
        lineNumber: row.left?.oldLineNumber,
        theme: theme,
        syntax: syntax,
        monoStyle: monoStyle
      )
      Divider()
      splitSideCell(
        line: row.right,
        tokens: newTokens,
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
    tokens: [SyntaxToken],
    lineNumber: Int?,
    theme: Theme,
    syntax: SyntaxPalette,
    monoStyle: TextStyle
  ) -> StyledView {
    guard let line else {
      return Box()
        .frame(width: .points(0), minHeight: .points(lineHeight))
        .fillCrossAxis()
        .flexGrow(1)
        .flexShrink(1)
        .background(theme.palette.surfaceSubtle)
    }
    let bg = lineBackground(for: line.kind, theme: theme)
    let marker = lineMarker(for: line.kind)
    let markerColor = lineMarkerColor(for: line.kind, theme: theme)
    let numberText = lineNumber.map(String.init) ?? ""

    return HStack(alignment: .center, spacing: 0) {
      Text(numberText)
        .font(monoStyle)
        .multilineTextAlignment(.trailing)
        .lineLimit(1)
        .foregroundStyle(theme.palette.foregroundSubtle)
        .padding(.trailing, 6)
        .frame(width: 36, alignment: .trailing)
        .flexShrink(0)
      Text(marker)
        .font(monoStyle)
        .fontWeight(.bold)
        .foregroundStyle(markerColor)
        .frame(width: 14)
        .flexShrink(0)
      CodeView.tokenStrip(tokens: tokens, monoStyle: monoStyle, syntax: syntax)
        .flexGrow(1)
    }
    .padding(horizontal: theme.spacing.xs)
    .frame(width: .points(0), minHeight: .points(lineHeight))
    .fillCrossAxis()
    .flexGrow(1)
    .flexShrink(1)
    .background(bg)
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
