private import SerenaA11y
public import SerenaCore
private import SerenaLayout
private import SerenaMotion
internal import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Single collapsible disclosure section inside an `Accordion`.
public struct AccordionItem: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  public let title: String
  public let subtitle: String?
  public let bodyText: String

  public init(
    id: String,
    title: String,
    subtitle: String? = nil,
    bodyText: String = ""
  ) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.bodyText = bodyText
  }
}

/// Collapsible disclosure sections with spring enter/exit transitions and `Binding` expansion
/// state.
public struct Accordion<Content: View>: View {
  public let items: [AccordionItem]
  public let expandedIDs: Binding<Set<String>>
  public let keyPrefix: String?
  public let provenance: SourceProvenance
  internal let contentBuilder: @AppActor (AccordionItem) -> Content
  @Environment(\.theme) private var theme

  public init(
    items: [AccordionItem],
    expandedIDs: Binding<Set<String>>,
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor (AccordionItem) -> Content
  ) {
    self.items = items
    self.expandedIDs = expandedIDs
    self.keyPrefix = keyPrefix
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.contentBuilder = content
  }

  public init(
    items: [AccordionItem],
    expandedIDs: Binding<Set<String>>,
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) where Content == StyledView {
    self.init(
      items: items,
      expandedIDs: expandedIDs,
      keyPrefix: keyPrefix,
      fileID: fileID,
      line: line,
      column: column
    ) { item in
      let theme = EnvironmentValues.current.theme
      Text(item.bodyText)
        .font(theme.typography.body)
        .foregroundStyle(theme.palette.foregroundMuted)
        .updatingStyle { _ in }
    }
  }

  public var body: some View {
    let prefix = keyPrefix ?? "accordion"
    VStack(alignment: .leading, spacing: theme.spacing.xs) {
      ForEach(items) { item in
        sectionView(item: item, theme: theme, prefix: prefix)
          .alignSelf(.stretch)
      }
    }
    .role(.group)
    .accessibilityLabel("Accordion")
  }

  @AppActor
  private func sectionView(item: AccordionItem, theme: Theme, prefix: String) -> some View {
    let isExpanded = expandedIDs.wrappedValue.contains(item.id)
    let expandedBinding = expandedIDs
    let itemID = item.id
    let revealTransition = Transition(
      opacity: 0.0,
      scale: 1.0,
      offset: SIMD2(0.0, -4.0),
      enterCurve: theme.motion.standard,
      exitCurve: theme.motion.micro
    )

    return VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        Text(isExpanded ? "v" : ">")
          .font(theme.typography.mono)
          .fontWeight(.bold)
          .foregroundStyle(theme.palette.foregroundMuted)
          .frame(width: 14)
        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
          Text(item.title)
            .font(theme.typography.callout)
            .fontWeight(.semiBold)
            .foregroundStyle(theme.palette.foreground)
          if let subtitle = item.subtitle, !subtitle.isEmpty {
            Text(subtitle)
              .font(theme.typography.caption)
              .foregroundStyle(theme.palette.foregroundSubtle)
          }
        }
        .flexGrow(1)
      }
      .alignSelf(.stretch)
      .padding(horizontal: theme.spacing.md, vertical: theme.spacing.sm)
      .background(isExpanded ? theme.palette.surfaceInteractive : theme.palette.surface)
      .role(.button)
      .accessibilityLabel(item.title)
      .checked(isExpanded)
      .focusable(true)
      .onPress {
        var next = expandedBinding.wrappedValue
        if next.contains(itemID) {
          next.remove(itemID)
        } else {
          next.insert(itemID)
        }
        expandedBinding.wrappedValue = next
      }
      .id("\(prefix).header.\(item.id)")

      if isExpanded {
        Divider()
        Box {
          contentBuilder(item)
        }
        .alignSelf(.stretch)
        .padding(theme.spacing.md)
        .background(theme.palette.surface)
        .motion(theme.motion.standard)
        .transition(revealTransition)
        .id("\(prefix).body.\(item.id)")
      }
    }
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .clipToBounds(true)
    .motion(theme.motion.standard)
    .id("\(prefix).section.\(item.id)")
  }
}
