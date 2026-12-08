private import SerenaA11y
public import SerenaCore
private import SerenaLayout
internal import SerenaRuntime

/// Column visibility policy for `NavigationSplitView`.
@frozen
public enum NavigationSplitViewVisibility:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case automatic = 0
  case all = 1
  case doubleColumn = 2
  case detailOnly = 3
}

/// Adaptive 2-column or 3-column master-detail split view with collapsible sidebar state.
public struct NavigationSplitView<Sidebar: View, Content: View, Detail: View>: View {
  public let columnVisibility: Binding<NavigationSplitViewVisibility>?
  public let sidebarWidth: Float
  public let contentWidth: Float
  public let sidebar: Sidebar
  public let content: Content
  public let detail: Detail
  public let provenance: SourceProvenance
  internal let isThreeColumn: Bool
  @State private var internalVisibility: NavigationSplitViewVisibility = .automatic
  @Environment(\.theme) private var theme
  @Environment(\.viewportSize) private var viewportSize

  /// Creates a 2-column split view pairing a collapsible `sidebar` with a primary `detail` pane.
  public init(
    columnVisibility: Binding<NavigationSplitViewVisibility>? = nil,
    sidebarWidth: Float = 240,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder sidebar: () -> Sidebar,
    @ViewBuilder detail: () -> Detail
  ) where Content == EmptyView {
    self.columnVisibility = columnVisibility
    self.sidebarWidth = sidebarWidth.isFinite ? max(sidebarWidth, 120) : 240
    self.contentWidth = 0
    self.sidebar = sidebar()
    self.content = EmptyView()
    self.detail = detail()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.isThreeColumn = false
  }

  /// Creates a 3-column split view pairing `sidebar`, middle `content`, and trailing `detail`.
  public init(
    columnVisibility: Binding<NavigationSplitViewVisibility>? = nil,
    sidebarWidth: Float = 220,
    contentWidth: Float = 260,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder sidebar: () -> Sidebar,
    @ViewBuilder content: () -> Content,
    @ViewBuilder detail: () -> Detail
  ) {
    self.columnVisibility = columnVisibility
    self.sidebarWidth = sidebarWidth.isFinite ? max(sidebarWidth, 120) : 220
    self.contentWidth = contentWidth.isFinite ? max(contentWidth, 140) : 260
    self.sidebar = sidebar()
    self.content = content()
    self.detail = detail()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.isThreeColumn = true
  }

  @AppActor
  public var body: some View {
    let activeBinding = columnVisibility ?? $internalVisibility
    let current = activeBinding.wrappedValue
    let layout = resolvedColumnVisibility(for: current, viewportWidth: viewportSize.x)
    let toggleAction: @AppActor () -> Void = {
      if layout.showSidebar {
        activeBinding.wrappedValue = isThreeColumn ? .doubleColumn : .detailOnly
      } else {
        activeBinding.wrappedValue = .all
      }
    }

    VStack(alignment: .leading, spacing: 0) {
      splitHeaderBar(showSidebar: layout.showSidebar, onToggle: toggleAction)
      Divider()
      HStack(alignment: .top, spacing: 0) {
        if layout.showSidebar {
          Box { sidebar }
            .frame(width: .points(sidebarWidth), height: .percent(1.0))
            .alignSelf(.stretch)
            .flexShrink(0)
            .background(theme.palette.surfaceSubtle)
            .clipToBounds(true)
            .id("split.sidebar")
          Divider()
        }
        if isThreeColumn && layout.showContent {
          Box { content }
            .frame(width: .points(contentWidth), height: .percent(1.0))
            .alignSelf(.stretch)
            .flexShrink(0)
            .background(theme.palette.surface)
            .clipToBounds(true)
            .id("split.content")
          Divider()
        }
        Box { detail }
          .frame(width: .points(0), height: .percent(1.0))
          .alignSelf(.stretch)
          .flexGrow(1)
          .flexShrink(1)
          .background(theme.palette.canvas)
          .clipToBounds(true)
          .id("split.detail")
      }
      .alignSelf(.stretch)
      .flexGrow(1)
      .flexShrink(1)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .role(.group)
    .accessibilityLabel("Navigation Split View")
  }

  @AppActor
  private func splitHeaderBar(
    showSidebar: Bool,
    onToggle: @escaping @AppActor () -> Void
  ) -> some View {
    HStack(alignment: .center, spacing: theme.spacing.sm) {
      HStack(alignment: .center, spacing: 4) {
        Image(icon: .sidebarLeft, size: 16)
          .foregroundStyle(theme.palette.foreground)
      }
      .padding(horizontal: 8, vertical: 5)
      .background(showSidebar ? theme.palette.surfaceInteractive : .clear)
      .cornerRadius(theme.radii.sm)
      .controlSemantics(
        role: .button,
        label: "Toggle Sidebar",
        value: showSidebar ? "Visible" : "Hidden",
        focusable: true,
        onPress: onToggle
      )
      .id("split.sidebar.toggle")
      Spacer()
    }
    .padding(horizontal: theme.spacing.sm, vertical: 6)
    .frame(minHeight: 36)
    .background(theme.palette.surface)
    .alignSelf(.stretch)
    .flexShrink(0)
    .role(.toolbar)
    .accessibilityLabel("Split View Controls")
  }

  private func resolvedColumnVisibility(
    for visibility: NavigationSplitViewVisibility,
    viewportWidth: Float
  ) -> (showSidebar: Bool, showContent: Bool) {
    switch visibility {
    case .all:
      return (true, isThreeColumn)
    case .doubleColumn:
      return isThreeColumn ? (false, true) : (true, false)
    case .detailOnly:
      return (false, false)
    case .automatic:
      let width = viewportWidth.isFinite ? viewportWidth : 800
      if isThreeColumn {
        if width >= 760 { return (true, true) }
        if width >= 480 { return (false, true) }
        return (false, false)
      }
      return (width >= 520, false)
    }
  }
}
