package import SerenaCore
internal import SerenaRuntime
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

/// A streaming-safe Markdown view using the environment typography and inline resolver.
public struct MarkdownView: View {
  package let blocks: [MarkdownBlock]
  private let allowedSchemes: Set<String>
  package let keyPrefix: String?
  package let onOpenLink: (@AppActor (String) -> Void)?
  package let codeBlockRenderer: MarkdownCodeBlockRenderer?
  package let provenance: SourceProvenance
  @Environment(\.markdownInlineResolver) private var resolver
  @Environment(\.textScale) private var textScale
  @Environment(\.theme) private var theme
  @Environment(\.markdownCodeBlockRenderer) private var envCodeBlockRenderer

  public init(
    _ source: String,
    keyPrefix: String? = nil,
    allowedSchemes: Set<String> = [],
    onOpenLink: (@AppActor (String) -> Void)? = nil,
    codeBlockRenderer: MarkdownCodeBlockRenderer? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      blocks: MarkdownParser.parse(source, allowedSchemes: allowedSchemes),
      keyPrefix: keyPrefix,
      allowedSchemes: allowedSchemes,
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
    allowedSchemes: Set<String> = [],
    onOpenLink: (@AppActor (String) -> Void)? = nil,
    codeBlockRenderer: MarkdownCodeBlockRenderer? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.blocks = blocks
    self.allowedSchemes = allowedSchemes
    self.keyPrefix = keyPrefix
    self.onOpenLink = onOpenLink
    self.codeBlockRenderer = codeBlockRenderer
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let renderer = MarkdownRenderer(
      theme: theme, textScale: textScale, allowedSchemes: allowedSchemes,
      resolver: resolver, onOpenLink: onOpenLink,
      codeBlockRenderer: codeBlockRenderer ?? envCodeBlockRenderer
    )
    renderer.content(blocks, prefix: keyPrefix ?? "md", style: theme.typography.body)
      .accessibilityLabel("Markdown")
  }
}

@AppActor
struct MarkdownRenderer {
  let theme: Theme
  let textScale: Float
  let allowedSchemes: Set<String>
  let resolver: MarkdownInlineResolver?
  let onOpenLink: (@AppActor (String) -> Void)?
  let codeBlockRenderer: MarkdownCodeBlockRenderer?

  func content(_ blocks: [MarkdownBlock], prefix: String, style: TextStyle) -> some View {
    VStack(alignment: .leading, spacing: theme.spacing.sm) {
      ForEach(0..<blocks.count, id: \.self) { index in
        blockView(blocks[index], index: index, style: style, prefix: prefix)
          .fillCrossAxis()
      }
    }
  }

  private func blockView(
    _ block: MarkdownBlock, index: Int, style: TextStyle, prefix: String
  ) -> StyledView {
    switch block {
    case .heading(let level, let inlines):
      var heading = theme.typography.headline
      heading.fontSize = [24, 19, 16, 14.5, 13.5][min(max(level, 1), 5) - 1]
      heading.weight = level <= 2 ? .bold : .semiBold
      let text = inlineText(inlines, style: heading)
      return
        text
        .padding(top: level <= 2 ? theme.spacing.xs : 0)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(text.content)
        .id("\(prefix).h\(level).\(index)")

    case .paragraph(let inlines):
      return paragraph(inlines, style: style).id("\(prefix).p.\(index)")

    case .codeBlock(let language, let code):
      let info = language?.trimmingASCIIWhitespace() ?? ""
      if let custom = codeBlockRenderer?(info, code) {
        return custom.id("\(prefix).codeblock.\(index)")
      }
      return fallbackCodeBlock(language: info, code: code, index: index, prefix: prefix)

    case .blockquote(let blocks):
      let key = "\(prefix).quote.\(index)"
      var quote = style
      quote.style = .italic
      quote.color = theme.palette.foregroundMuted
      return HStack(alignment: .top, spacing: theme.spacing.sm) {
        Box()
          .frame(width: 3)
          .fillCrossAxis()
          .background(theme.palette.accent)
          .cornerRadius(theme.radii.pill)
        content(blocks, prefix: key, style: quote).flexGrow(1)
      }
      .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
      .background(theme.palette.surfaceSubtle)
      .cornerRadius(theme.radii.sm)
      .id(key)

    case .listItem(let number, let checked, let blocks):
      let key = "\(prefix).item.\(index)"
      return HStack(alignment: .top, spacing: theme.spacing.sm) {
        if let checked {
          Toggle(isOn: .constant(checked))
            .toggleStyle(.checkbox)
            .disabled(true)
            .accessibilityLabel("Task")
            .id("\(key).task")
        } else {
          Text(number.map { "\($0)." } ?? "•", style: theme.typography.mono)
            .foregroundStyle(theme.palette.accent)
            .frame(minWidth: 14, alignment: .leading)
            .flexShrink(0)
        }
        content(blocks, prefix: key, style: style).flexGrow(1)
      }
      .padding(.leading, theme.spacing.sm)
      .id(key)

    case .table(let header, let alignments, let rows):
      return table(
        header: header, alignments: alignments, rows: rows, key: "\(prefix).table.\(index)"
      )

    case .divider:
      return Divider()
        .padding(vertical: theme.spacing.xs)
        .id("\(prefix).divider.\(index)")
    }
  }

  private func fallbackCodeBlock(
    language: String,
    code: String,
    index: Int,
    prefix: String
  ) -> StyledView {
    let lines = code.isEmpty ? [""] : MarkdownParser.splitLines(code)
    let monoStyle = theme.typography.mono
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

}
