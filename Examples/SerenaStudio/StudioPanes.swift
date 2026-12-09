import Serena

/// Builder helpers for `SerenaStudio`'s explorer sidebar and multi-tab main workspace panes.
///
/// Returning flat `StyledView` trees keeps lowering stack depth shallow under Debug builds while
/// preserving every `SerenaKit` component and surgical `ObservedSubtree` boundary.
enum StudioPanes {
  @AppActor
  static func sidebar(model: StudioModel) -> StyledView {
    let theme = model.resolvedTheme(from: Environment(\.theme).wrappedValue)
    let git = model.gitSnapshot

    return VStack(alignment: .leading, spacing: theme.spacing.sm) {
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        IconGlyphView(.folder, size: 18, label: "Repository Explorer")
        Text("EXPLORER")
          .lineLimit(1)
          .font(theme.typography.caption)
          .fontWeight(.bold)
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("studio-sidebar-heading")
        Spacer()
        Badge("\(git.changes.count)", variant: .neutral)
          .id("studio-sidebar-change-count")
      }
      .alignSelf(.stretch)
      .padding(horizontal: theme.spacing.xs)

      TreeView(
        roots: model.explorerRoots,
        expandedIDs: model.expandedTreeIDs,
        selectedID: model.selectedFileID,
        indentWidth: 10,
        rowHeight: 28,
        keyPrefix: "studio-tree",
        onToggle: { id in model.toggleTreeFolder(id: id) },
        onSelect: { id in model.selectTreeNode(id: id) }
      )
      .alignSelf(.stretch)
      .id("studio-explorer-tree")

      Spacer()

      Self.healthCard(model: model, theme: theme)
    }
    .padding(10)
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.surfaceSubtle)
    .id("studio-sidebar-pane")
    .accessibilityLabel("Studio Explorer Sidebar")
  }

  @AppActor
  private static func healthCard(model: StudioModel, theme: Theme) -> StyledView {
    let git = model.gitSnapshot
    let loopback = model.loopbackStatus
    let healthVariant: BadgeVariant = loopback.statusCode == 200 ? .success : .warning

    return Card(padding: 10, elevated: false) {
      VStack(alignment: .leading, spacing: theme.spacing.xs) {
        HStack(alignment: .center, spacing: theme.spacing.xs) {
          IconGlyphView(.gitBranch, size: 18, label: "Git Branch")
          Text("Workspace Health")
            .lineLimit(1)
            .font(theme.typography.callout)
            .fontWeight(.semiBold)
            .foregroundStyle(theme.palette.foreground)
            .id("studio-health-title")
          Spacer()
          Badge(loopback.statusCode == 200 ? "OK" : "WARN", variant: healthVariant)
            .id("studio-health-badge")
        }
        .alignSelf(.stretch)
        ProgressView(value: model.verificationProgress)
          .alignSelf(.stretch)
          .accessibilityLabel("Verification Readiness")
          .id("studio-health-progress")
        Text("\(git.repoName)  +\(git.totalAddedLines) -\(git.totalRemovedLines)")
          .lineLimit(1)
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("studio-git-stats")
        Text(
          "NIO \(loopback.statusCode)  \(loopback.formattedLatency)"
            + "  \(git.recentCommits.count) logs"
        )
        .lineLimit(1)
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundSubtle)
        .id("studio-loopback-stats")
      }
    }
    .alignSelf(.stretch)
    .id("studio-health-card")
  }

  @AppActor
  static func workspace(model: StudioModel) -> StyledView {
    let theme = model.resolvedTheme(from: Environment(\.theme).wrappedValue)
    return VStack(alignment: .leading, spacing: theme.spacing.sm) {
      Self.workspaceToolbar(model: model, theme: theme)
        .alignSelf(.stretch)
      Self.activePaneContent(model: model, theme: theme)
        .alignSelf(.stretch)
        .flexGrow(1)
    }
    .padding(theme.spacing.md)
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.canvas)
    .id("studio-workspace-pane")
    .accessibilityLabel("Studio Main Workspace")
  }
}

extension StudioPanes {
  @AppActor
  private static func workspaceToolbar(model: StudioModel, theme: Theme) -> StyledView {
    let file = model.selectedFile
    return HStack(alignment: .center, spacing: theme.spacing.sm) {
      IconGlyphView(Self.toolbarIcon(for: model.activeTab), size: 18, label: model.activeTab.title)
        .flexShrink(0)
      Text(Self.toolbarTitle(tab: model.activeTab, file: file))
        .lineLimit(1)
        .font(theme.typography.callout)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.foreground)
        .flexShrink(1)
        .role(.heading)
        .id("studio-workspace-title")
      Spacer()
      Self.toolbarActions(model: model, file: file, theme: theme)
        .flexShrink(0)
    }
    .frame(height: 30)
    .id("studio-workspace-toolbar")
  }

  private static func toolbarIcon(for tab: StudioTab) -> BuiltInIcon {
    switch tab {
    case .diff: return .gitBranch
    case .code: return .file
    case .docs: return .spark
    case .events: return .play
    }
  }

  private static func toolbarTitle(tab: StudioTab, file: StudioFileDocument) -> String {
    switch tab {
    case .diff, .code: return "\(file.folder) / \(file.displayName)"
    case .docs: return "Phase 8 Architecture & Runbook"
    case .events: return "50,000-Row CI / GPU / NIO Events"
    }
  }

  @AppActor
  private static func toolbarActions(
    model: StudioModel,
    file: StudioFileDocument,
    theme: Theme
  ) -> StyledView {
    switch model.activeTab {
    case .diff:
      return HStack(alignment: .center, spacing: theme.spacing.xs) {
        Self.diffModeButton(
          title: "Split",
          target: .split,
          model: model,
          theme: theme,
          id: "studio-diff-split"
        )
        Self.diffModeButton(
          title: "Unified",
          target: .unified,
          model: model,
          theme: theme,
          id: "studio-diff-unified"
        )
        Badge("+\(file.addedLines) -\(file.removedLines)", variant: .success)
          .flexShrink(0)
          .id("studio-diff-badge")
      }
      .flexShrink(0)
    case .code:
      return HStack(alignment: .center, spacing: theme.spacing.xs) {
        Badge("Swift", variant: .accent)
        Badge("\(Self.formatTenths(model.editorFontSize))pt", variant: .neutral)
      }
      .updatingStyle { _ in }
    case .docs:
      return HStack(alignment: .center, spacing: theme.spacing.xs) {
        Badge("MarkdownParser", variant: .accent)
        Button(model.markdownChunkCount > 1 ? "Reset" : "Stream +") {
          model.appendMarkdownChunk()
        }
        .padding(horizontal: theme.spacing.sm, vertical: 4)
        .fontSize(12)
        .background(theme.palette.surfaceInteractive)
        .foregroundStyle(theme.palette.foreground)
        .cornerRadius(theme.radii.sm)
        .id("studio-md-stream-button")
      }
      .updatingStyle { _ in }
    case .events:
      return HStack(alignment: .center, spacing: theme.spacing.xs) {
        Text("Row #\(model.firstVisibleEventRow)")
          .lineLimit(1)
          .font(theme.typography.mono)
          .fontSize(11)
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("studio-events-cursor")
        Button("25k") { model.jumpEvents(toRow: 25_000) }
          .padding(horizontal: theme.spacing.sm, vertical: 4)
          .fontSize(12)
          .background(theme.palette.surfaceInteractive)
          .foregroundStyle(theme.palette.foreground)
          .cornerRadius(theme.radii.sm)
          .id("studio-events-mid-button")
        Button("Tail") { model.jumpEvents(toRow: StudioModel.totalEventRows - 10) }
          .padding(horizontal: theme.spacing.sm, vertical: 4)
          .fontSize(12)
          .background(theme.palette.accent)
          .foregroundStyle(theme.palette.foregroundOnAccent)
          .cornerRadius(theme.radii.sm)
          .id("studio-events-tail-button")
      }
      .updatingStyle { _ in }
    }
  }

  @AppActor
  private static func diffModeButton(
    title: String,
    target: DiffMode,
    model: StudioModel,
    theme: Theme,
    id: String
  ) -> StyledView {
    let isActive = model.diffMode == target
    return Button(title) { model.setDiffMode(target) }
      .padding(horizontal: 10, vertical: 4)
      .fontSize(12)
      .background(isActive ? theme.palette.accent : theme.palette.surfaceInteractive)
      .foregroundStyle(isActive ? theme.palette.foregroundOnAccent : theme.palette.foreground)
      .cornerRadius(theme.radii.sm)
      .flexShrink(0)
      .id(id)
  }

  @AppActor
  private static func activePaneContent(model: StudioModel, theme: Theme) -> StyledView {
    let file = model.selectedFile
    switch model.activeTab {
    case .diff:
      return SplitDiffView(
        lines: file.diffLines,
        language: file.language,
        mode: model.diffMode,
        title: "\(file.displayName)  (JetBrains Mono · CodeTokenizer)",
        fontSize: model.editorFontSize,
        lineHeight: StudioModel.codeLineHeight,
        scrollOffset: model.diffScrollOffset,
        viewportHeight: StudioModel.diffViewportHeight,
        keyPrefix: "studio-diff",
        onScroll: { deltaY in model.scrollDiff(by: deltaY) }
      )
      .id("studio-diff-view")

    case .code:
      return CodeView(
        lines: file.sourceLines,
        language: file.language,
        highlightedLines: file.highlightedLines,
        showLineNumbers: true,
        fontSize: model.editorFontSize,
        lineHeight: StudioModel.codeLineHeight,
        scrollOffset: model.codeScrollOffset,
        viewportHeight: StudioModel.codeViewportHeight,
        keyPrefix: "studio-code",
        onScroll: { deltaY in model.scrollCode(by: deltaY) }
      )
      .id("studio-code-view")

    case .docs:
      return ScrollView(.vertical) {
        MarkdownView(
          model.activeMarkdownDocument,
          keyPrefix: "studio-md",
          onOpenLink: { url in model.handleMarkdownLink(url) }
        )
        .padding(theme.spacing.md)
      }
      .scrollIndicators(.visible)
      .frame(width: .percent(1.0), height: .points(422))
      .background(theme.palette.surface)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.md)
      .id("studio-markdown-pane")

    case .events:
      return Self.eventsTable(model: model, theme: theme)
    }
  }

  @AppActor
  private static func eventsTable(model: StudioModel, theme: Theme) -> StyledView {
    let columns: [VirtualizedTableColumn] = [
      VirtualizedTableColumn(id: "seq", title: "#", width: 62, alignment: .end, isSortable: true),
      VirtualizedTableColumn(
        id: "sub", title: "SUB", width: 52, alignment: .center, isSortable: true
      ),
      VirtualizedTableColumn(
        id: "state", title: "STATE", width: 60, alignment: .center, isSortable: true
      ),
      VirtualizedTableColumn(id: "msg", title: "EVENT", width: .auto, alignment: .start),
      VirtualizedTableColumn(
        id: "dur", title: "TIME", width: 58, alignment: .end, isSortable: true
      ),
    ]
    let currentSort = model.eventSort

    return VirtualizedTable(
      columns: columns,
      rowCount: StudioModel.totalEventRows,
      rowHeight: StudioModel.eventRowHeight,
      headerHeight: StudioModel.eventHeaderHeight,
      viewportHeight: StudioModel.eventViewportHeight,
      scrollOffset: model.eventScrollOffset,
      overscan: 6,
      sort: currentSort,
      selectedRowIndex: model.selectedEventRow,
      keyPrefix: "studio-events",
      onSort: { columnID in model.toggleEventSort(columnID: columnID) },
      onSelectRow: { row in model.selectedEventRow = row },
      onScroll: { deltaY in model.scrollEvents(by: deltaY) }
    ) { rowIndex, column in
      Self.eventCell(rowIndex: rowIndex, column: column, sort: currentSort, theme: theme)
    }
    .id("studio-events-table")
  }

  @AppActor
  private static func eventCell(
    rowIndex: Int,
    column: VirtualizedTableColumn,
    sort: TableSort,
    theme: Theme
  ) -> StyledView {
    let entry = StudioModel.eventEntry(at: rowIndex, sort: sort)
    switch column.id {
    case "seq":
      return Text("#\(entry.sequence)")
        .lineLimit(1)
        .font(theme.typography.mono)
        .fontSize(11)
        .foregroundStyle(theme.palette.foregroundMuted)
    case "sub":
      return Text(entry.subsystem)
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontWeight(.bold)
        .foregroundStyle(theme.palette.accent)
        .updatingStyle { _ in }
    case "state":
      let stateColor =
        entry.state == "PASS" || entry.state == "200"
        ? theme.palette.success
        : theme.palette.warning
      return Text(entry.state)
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundStyle(stateColor)
        .updatingStyle { _ in }
    case "dur":
      return Text(entry.duration)
        .lineLimit(1)
        .font(theme.typography.mono)
        .fontSize(11)
        .foregroundStyle(theme.palette.foregroundSubtle)
    default:
      return Text(entry.message)
        .lineLimit(1)
        .font(theme.typography.callout)
        .fontSize(12)
        .foregroundStyle(theme.palette.foreground)
    }
  }

  private static func formatTenths(_ value: Float) -> String {
    let scaled = Int((value * 10.0).rounded())
    return "\(scaled / 10).\(abs(scaled % 10))"
  }
}
