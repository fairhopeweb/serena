import Serena
import SerenaCode
import SerenaMarkdown

/// Builder helpers for `SerenaStudio`'s explorer sidebar and multi-tab main workspace panes.
///
/// Returning flat `StyledView` trees keeps lowering stack depth shallow under Debug builds while
/// preserving surgical `ObservedSubtree` boundaries and opt-in `SerenaCode` / `SerenaMarkdown`
/// / `SerenaMermaid` panes.
enum StudioPanes {
  @AppActor
  static func sidebar(model: StudioModel) -> StyledView {
    let theme = model.resolvedTheme(from: Environment(\.theme).wrappedValue)
    let git = model.gitSnapshot

    return VStack(alignment: .leading, spacing: theme.spacing.sm) {
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        Image(systemName: "folder", size: 16)
          .foregroundStyle(theme.palette.accent)
        Text("EXPLORER")
          .lineLimit(1)
          .font(theme.typography.caption)
          .fontWeight(.bold)
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("studio-sidebar-heading")
        Spacer()
        StudioBadge("\(git.changes.count)", variant: .neutral)
          .id("studio-sidebar-change-count")
      }
      .fillCrossAxis()
      .padding(horizontal: theme.spacing.xs)

      OutlineGroup(model.explorerRoots, children: \.children) { item in
        Self.explorerRow(item: item, model: model, theme: theme)
      }
      .fillCrossAxis()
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
  private static func explorerRow(
    item: StudioExplorerItem,
    model: StudioModel,
    theme: Theme
  ) -> StyledView {
    let isSelected = model.selectedFileID == item.id
    let isFolder = item.children != nil
    let iconName = isFolder ? "folder" : "doc.text"
    return HStack(alignment: .center, spacing: theme.spacing.xs) {
      Image(systemName: iconName, size: 13)
        .foregroundStyle(isSelected ? theme.palette.accent : theme.palette.foregroundMuted)
      Text(item.label)
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontWeight(isSelected || isFolder ? .semiBold : .regular)
        .foregroundStyle(isSelected ? theme.palette.accent : theme.palette.foreground)
        .flexGrow(1)
      if let badge = item.badge {
        StudioBadge(badge, variant: isSelected ? .accent : .neutral)
      }
    }
    .padding(horizontal: 6, vertical: 4)
    .background(isSelected ? theme.palette.accentSubtle : .clear)
    .cornerRadius(theme.radii.sm)
    .onPress { model.selectTreeNode(id: item.id) }
    .id("studio-tree.row.\(item.id)")
  }

  @AppActor
  private static func healthCard(model: StudioModel, theme: Theme) -> StyledView {
    let git = model.gitSnapshot
    let loopback = model.loopbackStatus
    let healthVariant: StudioBadgeVariant = loopback.statusCode == 200 ? .success : .warning

    return StudioCard(padding: 10) {
      VStack(alignment: .leading, spacing: theme.spacing.xs) {
        HStack(alignment: .center, spacing: theme.spacing.xs) {
          Image(systemName: "arrow.triangle.branch", size: 15)
            .foregroundStyle(theme.palette.accent)
          Text("Workspace Health")
            .lineLimit(1)
            .font(theme.typography.callout)
            .fontWeight(.semiBold)
            .foregroundStyle(theme.palette.foreground)
            .id("studio-health-title")
          Spacer()
          StudioBadge(loopback.statusCode == 200 ? "OK" : "WARN", variant: healthVariant)
            .id("studio-health-badge")
        }
        .fillCrossAxis()
        ProgressView(value: model.verificationProgress)
          .fillCrossAxis()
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
    .fillCrossAxis()
    .id("studio-health-card")
  }

  @AppActor
  static func workspace(model: StudioModel) -> StyledView {
    let theme = model.resolvedTheme(from: Environment(\.theme).wrappedValue)
    return VStack(alignment: .leading, spacing: theme.spacing.sm) {
      Self.workspaceToolbar(model: model, theme: theme)
        .fillCrossAxis()
      Self.activePaneContent(model: model, theme: theme)
        .fillCrossAxis()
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
      Image(systemName: Self.toolbarSymbol(for: model.activeTab), size: 16)
        .foregroundStyle(theme.palette.accent)
        .flexShrink(0)
      Text(Self.toolbarTitle(tab: model.activeTab, file: file))
        .lineLimit(1)
        .font(theme.typography.callout)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.foreground)
        .flexShrink(1)
        .accessibilityAddTraits(.isHeader)
        .id("studio-workspace-title")
      Spacer()
      Self.toolbarActions(model: model, file: file, theme: theme)
        .flexShrink(0)
    }
    .frame(height: 30)
    .id("studio-workspace-toolbar")
  }

  private static func toolbarSymbol(for tab: StudioTab) -> String {
    switch tab {
    case .diff: return "arrow.triangle.branch"
    case .code: return "doc.text"
    case .docs: return "sparkles"
    case .events: return "play"
    }
  }

  private static func toolbarTitle(tab: StudioTab, file: StudioFileDocument) -> String {
    switch tab {
    case .diff, .code: return "\(file.folder) / \(file.displayName)"
    case .docs: return "Architecture & Runbook"
    case .events: return "50,000-Row CI / GPU / NIO Events"
    }
  }

  @AppActor
  @ViewBuilder
  private static func toolbarActions(
    model: StudioModel,
    file: StudioFileDocument,
    theme: Theme
  ) -> some View {
    switch model.activeTab {
    case .diff:
      HStack(alignment: .center, spacing: theme.spacing.xs) {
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
        StudioBadge("+\(file.addedLines) -\(file.removedLines)", variant: .success)
          .flexShrink(0)
          .id("studio-diff-badge")
      }
    case .code:
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        StudioBadge("Swift", variant: .accent)
        StudioBadge("\(Self.formatTenths(model.editorFontSize))pt", variant: .neutral)
      }
    case .docs:
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        StudioBadge("MarkdownParser", variant: .accent)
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
    case .events:
      HStack(alignment: .center, spacing: theme.spacing.xs) {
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
        Button("Tail") { model.jumpEvents(toRow: StudioModel.totalEventRows - 1) }
          .padding(horizontal: theme.spacing.sm, vertical: 4)
          .fontSize(12)
          .background(theme.palette.accent)
          .foregroundStyle(theme.palette.foregroundOnAccent)
          .cornerRadius(theme.radii.sm)
          .id("studio-events-tail-button")
      }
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
          onOpenLink: { url in model.handleMarkdownLink(url) },
          codeBlockRenderer: StudioMarkdownBlocks.renderer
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
}

extension StudioPanes {
  private static let eventColumnWidths: (seq: Float, sub: Float, state: Float, dur: Float) = (
    seq: 62, sub: 52, state: 60, dur: 58
  )

  @AppActor
  private static func eventsTable(model: StudioModel, theme: Theme) -> StyledView {
    let currentSort = model.eventSort

    return VStack(alignment: .leading, spacing: 0) {
      Self.eventsHeaderRow(model: model, sort: currentSort, theme: theme)
      Divider()
        .flexShrink(0)
      List(
        count: StudioModel.totalEventRows,
        controller: model.eventsList,
        estimatedRowHeight: Double(StudioModel.eventRowHeight),
        overscan: 6,
        scrollOffset: model.eventScrollOffset,
        onScroll: { deltaY in model.scrollEvents(by: deltaY) }
      ) { rowIndex in
        Self.eventRow(rowIndex: rowIndex, model: model, sort: currentSort, theme: theme)
      }
      .fillCrossAxis()
      .flexGrow(1)
      .flexShrink(1)
    }
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .clipToBounds(true)
    .id("studio-events-table")
  }

  @AppActor
  private static func eventsHeaderRow(
    model: StudioModel,
    sort: StudioTableSort,
    theme: Theme
  ) -> StyledView {
    @AppActor
    func sortCol(
      _ columnID: String,
      _ title: String,
      _ a11yTitle: String,
      _ width: Float,
      _ alignment: HorizontalAlignment
    ) -> StyledView {
      let isActive = sort.columnID == columnID
      let indicator = isActive ? (sort.direction == .ascending ? " ^" : " v") : ""
      let sortState =
        if isActive {
          sort.direction == .ascending ? ", sorted ascending" : ", sorted descending"
        } else {
          ""
        }
      return Button {
        model.toggleEventSort(columnID: columnID)
      } label: {
        HStack(alignment: .center, spacing: 0, contentAlignment: alignment) {
          Text("\(title)\(indicator)")
            .lineLimit(1)
            .font(theme.typography.caption)
            .fontWeight(.bold)
            .foregroundStyle(isActive ? theme.palette.accent : theme.palette.foregroundMuted)
        }
        .frame(width: .percent(1.0), height: .percent(1.0))
      }
      .buttonStyle(.plain)
      .frame(width: width, height: StudioModel.eventHeaderHeight - 4)
      .flexShrink(0)
      .cornerRadius(theme.radii.xs)
      .contentShape(Rectangle())
      .accessibilityLabel("Sort by \(a11yTitle)\(sortState)")
      .id("studio-events.col.\(columnID)")
    }

    let widths = Self.eventColumnWidths
    return HStack(alignment: .center, spacing: theme.spacing.xs) {
      sortCol("seq", "#", "Sequence", widths.seq, .trailing)
      sortCol("sub", "SUB", "Subsystem", widths.sub, .center)
      sortCol("state", "STATE", "State", widths.state, .center)
      Text("EVENT")
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontWeight(.bold)
        .foregroundStyle(theme.palette.foregroundMuted)
        .frame(width: .points(0))
        .flexGrow(1)
        .flexShrink(1)
        .id("studio-events.col.event")
      sortCol("dur", "TIME", "Time", widths.dur, .trailing)
    }
    .padding(horizontal: theme.spacing.sm)
    .frame(width: .percent(1.0), height: .points(StudioModel.eventHeaderHeight))
    .flexShrink(0)
    .background(theme.palette.surfaceSubtle)
    .id("studio-events.header")
  }

  @AppActor
  private static func eventRow(
    rowIndex: Int,
    model: StudioModel,
    sort: StudioTableSort,
    theme: Theme
  ) -> StyledView {
    let entry = StudioModel.eventEntry(at: rowIndex, sort: sort)
    let isSelected = model.selectedEventSequence == entry.sequence
    let stateColor =
      entry.state == "PASS" || entry.state == "200"
      ? theme.palette.success
      : theme.palette.warning
    let rowBG: Color =
      if isSelected {
        theme.palette.accentSubtle
      } else if rowIndex % 2 == 1 {
        theme.palette.surfaceSubtle
      } else {
        .clear
      }

    return HStack(alignment: .center, spacing: theme.spacing.xs) {
      Text("#\(entry.sequence)")
        .lineLimit(1)
        .font(theme.typography.mono)
        .fontSize(11)
        .foregroundStyle(theme.palette.foregroundMuted)
        .frame(width: Self.eventColumnWidths.seq, alignment: .trailing)
        .flexShrink(0)
      Text(entry.subsystem)
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontWeight(.bold)
        .foregroundStyle(theme.palette.accent)
        .frame(width: Self.eventColumnWidths.sub, alignment: .center)
        .flexShrink(0)
      Text(entry.state)
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundStyle(stateColor)
        .frame(width: Self.eventColumnWidths.state, alignment: .center)
        .flexShrink(0)
      Text(entry.message)
        .lineLimit(1)
        .font(theme.typography.callout)
        .fontSize(12)
        .foregroundStyle(theme.palette.foreground)
        .frame(width: .points(0))
        .flexGrow(1)
        .flexShrink(1)
      Text(entry.duration)
        .lineLimit(1)
        .font(theme.typography.mono)
        .fontSize(11)
        .foregroundStyle(theme.palette.foregroundSubtle)
        .frame(width: Self.eventColumnWidths.dur, alignment: .trailing)
        .flexShrink(0)
    }
    .padding(horizontal: theme.spacing.sm)
    .frame(width: .percent(1.0), height: .points(StudioModel.eventRowHeight))
    .background(rowBG)
    .onPress { model.selectedEventSequence = entry.sequence }
    .id("studio-events.row.\(rowIndex)")
  }

  private static func formatTenths(_ value: Float) -> String {
    let scaled = Int((value * 10.0).rounded())
    return "\(scaled / 10).\(abs(scaled % 10))"
  }
}
