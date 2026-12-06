import Serena

/// Selectable file tree sidebar pane with live agent status pulse.
struct WorkspaceSidebarPane: View {
  let model: WorkspaceModel
  let theme: Theme

  var body: some View {
    VStack(alignment: .stretch, spacing: theme.spacing.sm) {
      VStack(alignment: .start, spacing: 2) {
        Text("SERENA AGENT")
          .font(theme.typography.caption)
          .fontWeight(.bold)
          .foregroundColor(theme.palette.accent)
          .id("sidebar-brand")
        Text("serena / main")
          .font(theme.typography.callout)
          .foregroundColor(theme.palette.foregroundMuted)
          .id("sidebar-branch")
      }
      .padding(horizontal: theme.spacing.xs, vertical: theme.spacing.xs)
      Divider()
      Text("CHANGED FILES")
        .font(theme.typography.caption)
        .foregroundColor(theme.palette.foregroundSubtle)
        .padding(horizontal: theme.spacing.xs)
        .id("sidebar-section-files")
      VStack(alignment: .stretch, spacing: theme.spacing.xs) {
        ForEach(model.files) { file in
          fileRow(file)
        }
      }
      .role(.list)
      .id("sidebar-file-tree")
      .label("Workspace File Tree")
      Spacer()
      sidebarAgentCard
    }
    .frame(width: 252)
    .flexShrink(0)
    .padding(theme.spacing.sm)
    .fill(theme.palette.surfaceSubtle)
    .id("sidebar-pane")
    .label("Explorer Sidebar")
  }

  @AppActor
  private func fileRow(_ file: WorkspaceFile) -> some View {
    let isSelected = file.id == model.selectedFileID
    let badgeColor = file.statusBadge == "A" ? theme.palette.success : theme.palette.warning
    return HStack(alignment: .center, spacing: theme.spacing.xs) {
      Text(file.statusBadge)
        .maxLines(1)
        .font(theme.typography.caption)
        .fontWeight(.bold)
        .foregroundColor(badgeColor)
        .flexShrink(0)
      Text(file.name)
        .maxLines(1)
        .font(theme.typography.callout)
        .fontSize(12.5)
        .fontWeight(isSelected ? .semiBold : .regular)
        .foregroundColor(isSelected ? theme.palette.accent : theme.palette.foreground)
      Spacer()
      HStack(alignment: .center, spacing: 3) {
        Text("+\(file.addedLines)")
          .maxLines(1)
          .font(theme.typography.caption)
          .foregroundColor(theme.palette.success)
        if file.removedLines > 0 {
          Text("-\(file.removedLines)")
            .maxLines(1)
            .font(theme.typography.caption)
            .foregroundColor(theme.palette.danger)
        }
      }
      .flexShrink(0)
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .fill(isSelected ? theme.palette.accentSubtle : .clear)
    .cornerRadius(theme.radii.sm)
    .role(.listItem)
    .focusable(true)
    .onPress { model.selectFile(id: file.id) }
    .id("file-\(file.id)")
    .label(file.path)
  }

  @AppActor
  private var sidebarAgentCard: some View {
    VStack(alignment: .start, spacing: theme.spacing.xs) {
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        LiveStatusDot(
          pulse: model.statusPulse,
          fallback: theme.palette.success,
          id: "sidebar-status-dot",
          label: "Agent Status Pulse"
        )
        Text(model.agentStateLabel)
          .font(theme.typography.caption)
          .fontWeight(.semiBold)
          .foregroundColor(theme.palette.foreground)
          .id("sidebar-status-text")
      }
      Text("Context \(model.tokenUsagePercent)% | 50k logs")
        .font(theme.typography.caption)
        .foregroundColor(theme.palette.foregroundMuted)
        .id("sidebar-token-summary")
    }
    .padding(theme.spacing.sm)
    .fill(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.sm)
    .id("sidebar-agent-card")
    .label("Agent Status Summary")
  }
}

/// Active split diff and source code viewer pane.
struct WorkspaceEditorPane: View {
  let model: WorkspaceModel
  let theme: Theme

  var body: some View {
    let file = model.selectedFile
    let heading = model.paneMode == .diff ? "Split Diff Review" : "Source Inspector"
    VStack(alignment: .stretch, spacing: theme.spacing.xs) {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        Text(heading)
          .font(theme.typography.callout)
          .fontWeight(.semiBold)
          .foregroundColor(theme.palette.foreground)
          .role(.heading)
          .id("editor-pane-heading")
        Spacer()
        Text("+\(file.addedLines)  -\(file.removedLines)")
          .font(theme.typography.mono)
          .foregroundColor(theme.palette.success)
          .id("editor-diff-stats")
      }
      Divider()
      VStack(alignment: .stretch, spacing: 2) {
        ForEach(model.activeLines) { line in
          codeLineRow(line)
        }
      }
      .id("editor-code-lines")
    }
    .padding(theme.spacing.sm)
    .fill(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("editor-pane")
    .label("Code and Diff Pane")
  }

  @AppActor
  private func codeLineRow(_ line: WorkspaceCodeLine) -> some View {
    var mono = theme.typography.mono
    mono.fontSize = 12
    return HStack(alignment: .center, spacing: 6) {
      Text(line.lineNumber, style: mono)
        .maxLines(1)
        .foregroundColor(theme.palette.foregroundSubtle)
        .frame(width: 30)
        .flexShrink(0)
      Text(line.kind.gutterSymbol, style: mono)
        .maxLines(1)
        .fontWeight(.bold)
        .foregroundColor(symbolColor(for: line.kind))
        .frame(width: 12)
        .flexShrink(0)
      Text(line.text, style: mono)
        .maxLines(1)
        .foregroundColor(theme.palette.foreground)
    }
    .padding(horizontal: theme.spacing.xs, vertical: 3)
    .fill(backgroundColor(for: line.kind))
    .cornerRadius(theme.radii.xs)
    .id("code-line-\(line.id)")
    .label("Line \(line.lineNumber)")
  }

  private func backgroundColor(for kind: DiffLineKind) -> Color {
    switch kind {
    case .added: return theme.palette.success.scaledOpacity(by: 0.16)
    case .removed: return theme.palette.danger.scaledOpacity(by: 0.16)
    case .header: return theme.palette.accentSubtle
    case .context: return .clear
    }
  }

  private func symbolColor(for kind: DiffLineKind) -> Color {
    switch kind {
    case .added: return theme.palette.success
    case .removed: return theme.palette.danger
    case .header: return theme.palette.accent
    case .context: return theme.palette.foregroundSubtle
    }
  }
}

/// 50,000-row virtualized agent tool log stream pane.
struct WorkspaceLogStreamPane: View {
  let model: WorkspaceModel
  let theme: Theme

  var body: some View {
    VStack(alignment: .stretch, spacing: theme.spacing.xs) {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        Text("Agent Tool Log Stream (50,000 rows)")
          .font(theme.typography.callout)
          .fontWeight(.semiBold)
          .foregroundColor(theme.palette.foreground)
          .role(.heading)
          .id("log-stream-heading")
        Spacer()
        Text("Line #\(model.firstVisibleLogRow)")
          .font(theme.typography.mono)
          .foregroundColor(theme.palette.foregroundMuted)
          .id("log-stream-cursor")
        Button("Tail") { model.jumpToLogTail() }
          .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
          .fill(theme.palette.surfaceInteractive)
          .foregroundColor(theme.palette.foreground)
          .cornerRadius(theme.radii.xs)
          .id("log-tail-button")
          .label("Jump To Log Tail")
      }
      Divider()
      VirtualList(
        totalCount: WorkspaceModel.totalLogRows,
        rowHeight: WorkspaceModel.logRowHeight,
        overscan: 2,
        scrollOffset: model.logScrollOffset,
        viewportHeight: WorkspaceModel.logViewportHeight,
        onScroll: { model.scrollLogs(by: $0) }
      ) { index in
        logRow(index: index)
      }
      .cornerRadius(theme.radii.xs)
      .id("agent-log-list")
      .label("50,000 Row Agent Log Stream")
    }
    .padding(theme.spacing.sm)
    .fill(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("log-stream-pane")
    .label("Agent Log Stream Pane")
  }

  @AppActor
  private func logRow(index: Int) -> some View {
    let entry = WorkspaceModel.logEntry(at: index)
    var mono = theme.typography.mono
    mono.fontSize = 12
    return HStack(alignment: .center, spacing: 6) {
      Text(entry.timestamp, style: mono)
        .maxLines(1)
        .fontSize(11)
        .foregroundColor(theme.palette.foregroundSubtle)
        .frame(width: 56)
        .flexShrink(0)
      Text(entry.level)
        .maxLines(1)
        .font(theme.typography.caption)
        .fontWeight(.bold)
        .foregroundColor(color(forLevel: entry.level))
        .frame(width: 34)
        .flexShrink(0)
      Text(entry.message, style: mono)
        .maxLines(1)
        .foregroundColor(theme.palette.foreground)
    }
    .padding(horizontal: theme.spacing.sm, vertical: 3)
    .fill(index % 2 == 0 ? theme.palette.surface : theme.palette.surfaceSubtle)
    .id("log-row-\(index)")
    .label("Log \(index) \(entry.level)")
  }

  private func color(forLevel level: String) -> Color {
    switch level {
    case "PASS": return theme.palette.success
    case "DIFF": return theme.palette.warning
    case "TOOL": return theme.palette.accent
    default: return theme.palette.foregroundMuted
    }
  }
}
