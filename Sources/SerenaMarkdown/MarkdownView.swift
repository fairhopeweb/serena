public import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Closure invoked by `MarkdownView` to render fenced code blocks with custom views (such as
/// `CodeView` or `MermaidDiagramView`). Returning `nil` falls back to the built-in monospace block.
public typealias MarkdownCodeBlockRenderer = @AppActor @Sendable (String, String) -> AnyView?

private struct MarkdownCodeBlockRendererKey: EnvironmentKey {
  static let defaultValue: MarkdownCodeBlockRenderer? = nil
}

extension EnvironmentValues {
  /// Optional custom renderer for fenced code blocks inside descendant `MarkdownView` instances.
  public var markdownCodeBlockRenderer: MarkdownCodeBlockRenderer? {
    get { self[MarkdownCodeBlockRendererKey.self] }
    set { self[MarkdownCodeBlockRendererKey.self] = newValue }
  }
}

extension View {
  /// Supplies a custom fenced code block renderer to descendant `MarkdownView` instances.
  public func markdownCodeBlockRenderer(
    _ renderer: MarkdownCodeBlockRenderer?
  ) -> some View {
    environment(\.markdownCodeBlockRenderer, renderer)
  }
}

/// Streaming-safe Markdown renderer combining `Inter` typography with pluggable fenced code blocks.
public struct MarkdownView: View {
  public let blocks: [MarkdownBlock]
  public let keyPrefix: String?
  public let onOpenLink: (@AppActor (String) -> Void)?
  public let codeBlockRenderer: MarkdownCodeBlockRenderer?
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme
  @Environment(\.markdownCodeBlockRenderer) private var envCodeBlockRenderer

  public init(
    _ source: String,
    keyPrefix: String? = nil,
    onOpenLink: (@AppActor (String) -> Void)? = nil,
    codeBlockRenderer: MarkdownCodeBlockRenderer? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      blocks: MarkdownParser.parse(source),
      keyPrefix: keyPrefix,
      onOpenLink: onOpenLink,
      codeBlockRenderer: codeBlockRenderer,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  public init(
    blocks: [MarkdownBlock],
    keyPrefix: String? = nil,
    onOpenLink: (@AppActor (String) -> Void)? = nil,
    codeBlockRenderer: MarkdownCodeBlockRenderer? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.blocks = blocks
    self.keyPrefix = keyPrefix
    self.onOpenLink = onOpenLink
    self.codeBlockRenderer = codeBlockRenderer
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let prefix = keyPrefix ?? "md"
    VStack(alignment: .leading, spacing: theme.spacing.sm) {
      ForEach(0..<blocks.count, id: \.self) { index in
        blockView(blocks[index], index: index, theme: theme, prefix: prefix)
          .alignSelf(.stretch)
      }
    }
    .accessibilityLabel("Markdown")
  }

  @AppActor
  private func blockView(
    _ block: MarkdownBlock,
    index: Int,
    theme: Theme,
    prefix: String
  ) -> StyledView {
    switch block {
    case .heading(let level, let inlines):
      let style = headingStyle(level: level, theme: theme)
      return inlineFlow(
        inlines: inlines,
        baseStyle: style,
        theme: theme,
        allowInlineLinkRole: false
      )
      .padding(top: level <= 2 ? theme.spacing.xs : 0)
      .accessibilityAddTraits(.isHeader)
      .accessibilityLabel(Self.plainText(of: inlines))
      .id("\(prefix).h\(level).\(index)")

    case .paragraph(let inlines):
      let style = bodyStyle(theme: theme)
      return inlineFlow(inlines: inlines, baseStyle: style, theme: theme)
        .id("\(prefix).p.\(index)")

    case .codeBlock(let language, let code):
      let info = language?.trimmingASCIIWhitespace() ?? ""
      if let custom = (codeBlockRenderer ?? envCodeBlockRenderer)?(info, code) {
        return custom.id("\(prefix).codeblock.\(index)")
      }
      return fallbackCodeBlock(
        language: info,
        code: code,
        index: index,
        theme: theme,
        prefix: prefix
      )

    case .blockquote(let inlines):
      return blockquoteBlock(inlines: inlines, index: index, theme: theme, prefix: prefix)

    case .bulletItem(let inlines):
      return listItemBlock(
        marker: "-",
        markerColor: theme.palette.accent,
        markerWidth: 14,
        inlines: inlines,
        theme: theme,
        key: "\(prefix).bullet.\(index)"
      )

    case .orderedItem(let number, let inlines):
      return listItemBlock(
        marker: "\(number).",
        markerColor: theme.palette.foregroundMuted,
        markerWidth: 22,
        inlines: inlines,
        theme: theme,
        key: "\(prefix).ordered.\(index)"
      )

    case .divider:
      return Divider()
        .padding(vertical: theme.spacing.xs)
        .id("\(prefix).divider.\(index)")
    }
  }

  @AppActor
  private func fallbackCodeBlock(
    language: String,
    code: String,
    index: Int,
    theme: Theme,
    prefix: String
  ) -> StyledView {
    let lines = code.isEmpty ? [""] : MarkdownParser.splitLines(code)
    let monoStyle = TextStyle(
      fontFamily: "JetBrains Mono",
      fontSize: 12.5,
      weight: .regular,
      color: theme.palette.foreground,
      lineHeightMultiple: 1.35
    )
    let langLabel = language.isEmpty ? "plain" : language
    return VStack(alignment: .leading, spacing: 2) {
      ForEach(0..<lines.count, id: \.self) { lineIdx in
        let lineText = lines[lineIdx]
        Text(lineText.isEmpty ? " " : lineText, style: monoStyle)
          .lineLimit(1)
          .id("\(prefix).code.\(index).line.\(lineIdx + 1)")
      }
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .background(theme.palette.surfaceSubtle)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .clipToBounds(true)
    .accessibilityLabel("Code (\(langLabel))")
    .id("\(prefix).codeblock.\(index)")
  }

  @AppActor
  private func blockquoteBlock(
    inlines: [MarkdownInline],
    index: Int,
    theme: Theme,
    prefix: String
  ) -> StyledView {
    let style = TextStyle(
      fontFamily: "Inter",
      fontSize: 13.5,
      weight: .regular,
      style: .italic,
      color: theme.palette.foregroundMuted,
      lineHeightMultiple: 1.4
    )
    return HStack(alignment: .top, spacing: theme.spacing.sm) {
      Box()
        .frame(width: 3)
        .alignSelf(.stretch)
        .background(theme.palette.accent)
        .cornerRadius(theme.radii.pill)
      inlineFlow(inlines: inlines, baseStyle: style, theme: theme)
        .flexGrow(1)
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .background(theme.palette.surfaceSubtle)
    .cornerRadius(theme.radii.sm)
    .id("\(prefix).quote.\(index)")
  }

  @AppActor
  private func listItemBlock(
    marker: String,
    markerColor: Color,
    markerWidth: Float,
    inlines: [MarkdownInline],
    theme: Theme,
    key: String
  ) -> StyledView {
    let style = bodyStyle(theme: theme)
    return HStack(alignment: .top, spacing: theme.spacing.sm) {
      Text(marker)
        .font(theme.typography.mono)
        .fontWeight(.semiBold)
        .foregroundStyle(markerColor)
        .frame(minWidth: markerWidth, alignment: .leading)
        .flexShrink(0)
      inlineFlow(inlines: inlines, baseStyle: style, theme: theme)
        .flexGrow(1)
    }
    .padding(.leading, theme.spacing.sm)
    .id(key)
  }

  @AppActor
  private func inlineFlow(
    inlines: [MarkdownInline],
    baseStyle: TextStyle,
    theme: Theme,
    allowInlineLinkRole: Bool = true
  ) -> StyledView {
    let (runs, sanitizedLinks) = buildInlineRuns(
      from: inlines,
      baseStyle: baseStyle,
      theme: theme
    )

    let richText = Text(styledRuns: runs, style: baseStyle, onOpenLink: onOpenLink)
    if allowInlineLinkRole && sanitizedLinks.count == 1 && runs.count == 1 {
      let link = sanitizedLinks[0]
      let linked =
        richText
        .accessibilityAddTraits(.isLink)
        .accessibilityLabel(link.label)
        .accessibilityValue(link.url)
      if onOpenLink != nil {
        return linked.focusable(true)
      }
      return linked
    }
    return richText.updatingStyle { _ in }
  }
}

extension MarkdownView {
  private func buildInlineRuns(
    from inlines: [MarkdownInline],
    baseStyle: TextStyle,
    theme: Theme
  ) -> (runs: [StyledTextRun], links: [(label: String, url: String)]) {
    var runs: [StyledTextRun] = []
    runs.reserveCapacity(inlines.count)
    var sanitizedLinks: [(label: String, url: String)] = []

    for inline in inlines {
      switch inline {
      case .text(let text):
        runs.append(StyledTextRun(text: text))
      case .bold(let text):
        runs.append(StyledTextRun(text: text, weight: .bold))
      case .italic(let text):
        runs.append(
          StyledTextRun(
            text: text,
            color: theme.palette.foregroundMuted,
            italic: true
          )
        )
      case .code(let code):
        runs.append(
          StyledTextRun(
            text: code,
            color: theme.palette.accent,
            fontSize: max(baseStyle.fontSize - 1, 10),
            weight: .medium
          )
        )
      case .link(let label, let url):
        if let safeURL = MarkdownParser.sanitizeURL(url) {
          let displayLabel = label.isEmpty ? safeURL : label
          runs.append(
            StyledTextRun(
              text: displayLabel,
              color: theme.palette.accent,
              underline: true,
              link: safeURL
            )
          )
          sanitizedLinks.append((label: displayLabel, url: safeURL))
        } else {
          runs.append(StyledTextRun(text: label))
        }
      }
    }
    return (runs, sanitizedLinks)
  }

  private func headingStyle(level: Int, theme: Theme) -> TextStyle {
    let size: Float
    let weight: FontWeight
    switch level {
    case 1:
      size = 24
      weight = .bold
    case 2:
      size = 19
      weight = .bold
    case 3:
      size = 16
      weight = .semiBold
    case 4:
      size = 14.5
      weight = .semiBold
    default:
      size = 13.5
      weight = .semiBold
    }
    return TextStyle(
      fontFamily: "Inter",
      fontSize: size,
      weight: weight,
      color: theme.palette.foreground,
      lineHeightMultiple: 1.25
    )
  }

  private func bodyStyle(theme: Theme) -> TextStyle {
    TextStyle(
      fontFamily: "Inter",
      fontSize: 14,
      weight: .regular,
      color: theme.palette.foreground,
      lineHeightMultiple: 1.4
    )
  }

  private static func plainText(of inlines: [MarkdownInline]) -> String {
    var out = ""
    for inline in inlines {
      switch inline {
      case .text(let s), .bold(let s), .italic(let s), .code(let s):
        out += s
      case .link(let label, let url):
        if label.isEmpty, let safeURL = MarkdownParser.sanitizeURL(url) {
          out += safeURL
        } else {
          out += label
        }
      }
    }
    return out
  }
}
