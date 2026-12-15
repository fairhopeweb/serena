internal import SerenaCore
internal import SerenaRuntime
public import SerenaUI

/// Customizes a text leaf, code span or sanitized link. Return nil for built-in rendering.
/// A text leaf may expand into several runs, for example a mention chip surrounded by prose.
public typealias MarkdownInlineResolver = @AppActor @Sendable (MarkdownInline) -> [StyledTextRun]?

private struct MarkdownInlineResolverKey: EnvironmentKey {
  static let defaultValue: MarkdownInlineResolver? = nil
}

extension EnvironmentValues {
  public var markdownInlineResolver: MarkdownInlineResolver? {
    get { self[MarkdownInlineResolverKey.self] }
    set { self[MarkdownInlineResolverKey.self] = newValue }
  }
}

extension View {
  /// Supplies an app-specific inline resolver to descendant Markdown views.
  public func markdownInlineResolver(_ resolver: MarkdownInlineResolver?) -> some View {
    environment(\.markdownInlineResolver, resolver)
  }
}

extension MarkdownRenderer {
  func paragraph(_ nodes: [MarkdownInline], style: TextStyle) -> StyledView {
    let runs = inlineRuns(nodes, style: style, table: false)
    let text = Text(
      styledRuns: runs, style: style, allowedSchemes: allowedSchemes, onOpenLink: onOpenLink
    )
    if let link = text.standaloneLink {
      let linked = text.accessibilityAddTraits(.isLink)
        .accessibilityLabel(text.content)
        .accessibilityValue(link.url)
      if link.hasHandler { return linked.focusable(true) }
      return linked
    }
    return text.updatingStyle { _ in }
  }

  func inlineText(_ nodes: [MarkdownInline], style: TextStyle, table: Bool = false) -> Text {
    Text(
      styledRuns: inlineRuns(nodes, style: style, table: table), style: style,
      allowedSchemes: allowedSchemes, onOpenLink: onOpenLink
    )
  }

  private struct Format {
    var bold = false
    var italic = false
    var strike = false
    var link: (url: String, group: Int)?

    func apply(_ run: inout StyledTextRun, theme: Theme) {
      if bold { run.weight = .bold }
      if italic { run.italic = true }
      if strike { run.strikethrough = true }
      if let link, run.link == nil {
        run.inheritLink(link.url, group: link.group)
        run.color = run.color ?? theme.palette.accent
        run.underline = true
      }
    }
  }

  private func inlineRuns(
    _ nodes: [MarkdownInline], style: TextStyle, table: Bool
  ) -> [StyledTextRun] {
    var runs: [StyledTextRun] = []
    func emit(_ replacement: [StyledTextRun], format: Format) {
      for var run in replacement {
        format.apply(&run, theme: theme)
        runs.append(run)
      }
    }
    func visit(_ nodes: [MarkdownInline], format: Format) {
      for node in nodes {
        var nested = format
        switch node {
        case .text(let text):
          emit(resolver?(node) ?? [StyledTextRun(text)], format: format)
        case .hardBreak:
          emit([StyledTextRun("\n")], format: format)
        case .bold(let children):
          nested.bold = true
          visit(children, format: nested)
        case .italic(let children):
          nested.italic = true
          visit(children, format: nested)
        case .strikethrough(let children):
          nested.strike = true
          visit(children, format: nested)
        case .code(let code):
          let run = StyledTextRun(
            code, color: theme.palette.accent, fontSize: max(style.fontSize - 1, 10),
            weight: .medium, fontFamily: theme.typography.mono.fontFamily,
            fontFeatures: theme.typography.mono.fontFeatures,
            layoutInsets: .init(leading: 3, trailing: 3), keepTogether: table,
            background: .init(fill: theme.palette.surfaceSubtle, cornerRadius: 4)
          )
          emit(resolver?(node) ?? [run], format: format)
        case .link(let label, let url):
          guard let safe = MarkdownParser.sanitizeURL(url, allowedSchemes: allowedSchemes) else {
            visit(label, format: format)
            continue
          }
          nested.link = (safe, runs.count)
          let children = label.isEmpty ? [.text(safe)] : label
          if let custom = resolver?(.link(label: children, url: safe)) {
            emit(custom, format: nested)
          } else {
            visit(children, format: nested)
          }
        }
      }
    }
    visit(nodes, format: Format())
    return runs
  }
}
