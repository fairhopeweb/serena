private import SerenaA11y
public import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Streaming-safe Markdown renderer combining `Inter` typography with `JetBrains Mono` `CodeView`
/// blocks.
public struct MarkdownView: View {
  public let blocks: [MarkdownBlock]
  public let keyPrefix: String?
  public let onOpenLink: (@AppActor (String) -> Void)?
  public let provenance: SourceProvenance

  public init(
    _ source: String,
    keyPrefix: String? = nil,
    onOpenLink: (@AppActor (String) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      blocks: MarkdownParser.parse(source),
      keyPrefix: keyPrefix,
      onOpenLink: onOpenLink,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  public init(
    blocks: [MarkdownBlock],
    keyPrefix: String? = nil,
    onOpenLink: (@AppActor (String) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.blocks = blocks
    self.keyPrefix = keyPrefix
    self.onOpenLink = onOpenLink
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let theme = UIEnvironment.current.theme
    let prefix = keyPrefix ?? "md"
    VStack(alignment: .stretch, spacing: theme.spacing.sm) {
      ForEach(0..<blocks.count, id: \.self) { index in
        blockView(blocks[index], index: index, theme: theme, prefix: prefix)
      }
    }
    .role(.group)
    .label("Markdown")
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
      return inlineRow(inlines: inlines, baseStyle: style, theme: theme)
        .padding(top: level <= 2 ? theme.spacing.xs : 0)
        .role(.heading)
        .label(Self.plainText(of: inlines))
        .id("\(prefix).h\(level).\(index)")

    case .paragraph(let inlines):
      let style = bodyStyle(theme: theme)
      return inlineRow(inlines: inlines, baseStyle: style, theme: theme)
        .id("\(prefix).p.\(index)")

    case .codeBlock(let language, let code):
      let lang = CodeLanguage.fromInfoString(language)
      return CodeView(
        code,
        language: lang,
        showLineNumbers: true,
        fontSize: 12.5,
        lineHeight: 19,
        keyPrefix: "\(prefix).code.\(index)"
      )
      .id("\(prefix).codeblock.\(index)")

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
    return HStack(alignment: .stretch, spacing: theme.spacing.sm) {
      Box()
        .frame(width: 3)
        .fill(theme.palette.accent)
        .cornerRadius(theme.radii.pill)
      inlineRow(inlines: inlines, baseStyle: style, theme: theme)
        .flexGrow(1)
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .fill(theme.palette.surfaceSubtle)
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
    return HStack(alignment: .start, spacing: theme.spacing.sm) {
      Text(marker)
        .font(theme.typography.mono)
        .fontWeight(.semiBold)
        .foregroundColor(markerColor)
        .frame(minWidth: markerWidth)
      inlineRow(inlines: inlines, baseStyle: style, theme: theme)
        .flexGrow(1)
    }
    .padding(left: theme.spacing.sm)
    .role(.listItem)
    .id(key)
  }

  @AppActor
  private func inlineRow(
    inlines: [MarkdownInline],
    baseStyle: TextStyle,
    theme: Theme
  ) -> StyledView {
    if inlines.count == 1, case .text(let plain) = inlines[0] {
      return Text(plain)
        .font(baseStyle)
        .updatingStyle { _ in }
    }
    return HStack(alignment: .center, spacing: 0) {
      ForEach(0..<inlines.count, id: \.self) { idx in
        inlineLeaf(inlines[idx], baseStyle: baseStyle, theme: theme)
      }
    }
    .updatingStyle { patch in
      patch.layout.wrap = .wrap
      patch.assigned.insert(.wrap)
    }
  }

  @AppActor
  private func inlineLeaf(
    _ inline: MarkdownInline,
    baseStyle: TextStyle,
    theme: Theme
  ) -> StyledView {
    switch inline {
    case .text(let text):
      return Text(text)
        .font(baseStyle)
        .updatingStyle { _ in }

    case .bold(let text):
      var style = baseStyle
      style.weight = .bold
      return Text(text)
        .font(style)
        .updatingStyle { _ in }

    case .italic(let text):
      var style = baseStyle
      style.style = .italic
      style.color = theme.palette.foregroundMuted
      return Text(text)
        .font(style)
        .updatingStyle { _ in }

    case .code(let code):
      let mono = TextStyle(
        fontFamily: "JetBrains Mono",
        fontSize: max(baseStyle.fontSize - 1, 10),
        weight: .medium,
        color: theme.palette.accent,
        lineHeightMultiple: 1.25
      )
      return HStack(alignment: .center, spacing: 0) {
        Text(code).font(mono)
      }
      .padding(horizontal: 4, vertical: 1)
      .fill(theme.palette.surfaceSubtle)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.xs)

    case .link(let label, let url):
      guard let safeURL = MarkdownParser.sanitizeURL(url) else {
        return Text(label)
          .font(baseStyle)
          .updatingStyle { _ in }
      }
      var linkStyle = baseStyle
      linkStyle.color = theme.palette.accent
      linkStyle.underline = true
      let base = Text(label)
        .font(linkStyle)
        .role(.link)
        .label(label)
        .value(safeURL)
      if let onOpenLink {
        return base.focusable(true).onPress {
          onOpenLink(safeURL)
        }
      }
      return base
    }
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
      case .link(let label, _):
        out += label
      }
    }
    return out
  }
}
