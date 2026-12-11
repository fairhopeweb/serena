import Serena

/// Selectable file tree sidebar pane with live agent status pulse.
struct WorkspaceSidebarPane: View {
  let model: WorkspaceModel
  let theme: Theme

  var body: some View {
    VStack(alignment: .leading, spacing: theme.spacing.sm) {
      VStack(alignment: .leading, spacing: 2) {
        Text("SERENA AGENT")
          .font(theme.typography.caption)
          .fontWeight(.bold)
          .foregroundStyle(theme.palette.accent)
          .id("sidebar-brand")
        Text("serena / main")
          .font(theme.typography.callout)
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("sidebar-branch")
      }
      .fillCrossAxis()
      .padding(horizontal: theme.spacing.xs, vertical: theme.spacing.xs)
      Divider()
      Text("CHANGED FILES")
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundSubtle)
        .padding(horizontal: theme.spacing.xs)
        .id("sidebar-section-files")
      VStack(alignment: .leading, spacing: theme.spacing.xs) {
        ForEach(model.files) { file in
          fileRow(file)
            .fillCrossAxis()
        }
      }
      .fillCrossAxis()
      .accessibilityRole(.list)
      .id("sidebar-file-tree")
      .accessibilityLabel("Workspace File Tree")
      Spacer()
      sidebarAgentCard
        .fillCrossAxis()
    }
    .padding(theme.spacing.sm)
    .frame(width: 252)
    .fillCrossAxis()
    .flexShrink(0)
    .background(theme.palette.surfaceSubtle)
    .id("sidebar-pane")
    .accessibilityLabel("Explorer Sidebar")
  }

  @AppActor
  private func fileRow(_ file: WorkspaceFile) -> some View {
    let isSelected = file.id == model.selectedFileID
    let badgeColor = file.statusBadge == "A" ? theme.palette.success : theme.palette.warning
    return HStack(alignment: .center, spacing: theme.spacing.xs) {
      Text(file.statusBadge)
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontWeight(.bold)
        .foregroundStyle(badgeColor)
        .flexShrink(0)
      Text(file.name)
        .lineLimit(1)
        .font(theme.typography.callout)
        .fontSize(12.5)
        .fontWeight(isSelected ? .semiBold : .regular)
        .foregroundStyle(isSelected ? theme.palette.accent : theme.palette.foreground)
      Spacer()
      HStack(alignment: .center, spacing: 3) {
        Text("+\(file.addedLines)")
          .lineLimit(1)
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.success)
        if file.removedLines > 0 {
          Text("-\(file.removedLines)")
            .lineLimit(1)
            .font(theme.typography.caption)
            .foregroundStyle(theme.palette.danger)
        }
      }
      .flexShrink(0)
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .background(isSelected ? theme.palette.accentSubtle : .clear)
    .cornerRadius(theme.radii.sm)
    .accessibilityRole(.listItem)
    .focusable(true)
    .onPress { model.selectFile(id: file.id) }
    .id("file-\(file.id)")
    .accessibilityLabel(file.path)
  }

  @AppActor
  private var sidebarAgentCard: some View {
    VStack(alignment: .leading, spacing: theme.spacing.xs) {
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
          .foregroundStyle(theme.palette.foreground)
          .id("sidebar-status-text")
      }
      Text("Context \(model.tokenUsagePercent)% | 50k logs")
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundMuted)
        .id("sidebar-token-summary")
    }
    .padding(theme.spacing.sm)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.sm)
    .id("sidebar-agent-card")
    .accessibilityLabel("Agent Status Summary")
  }
}

/// Active split diff and source code viewer pane.
struct WorkspaceEditorPane: View {
  let model: WorkspaceModel
  let theme: Theme

  var body: some View {
    let file = model.selectedFile
    let heading = model.paneMode == .diff ? "Split Diff Review" : "Source Inspector"
    VStack(alignment: .leading, spacing: theme.spacing.xs) {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        Text(heading)
          .font(theme.typography.callout)
          .fontWeight(.semiBold)
          .foregroundStyle(theme.palette.foreground)
          .accessibilityRole(.heading)
          .id("editor-pane-heading")
        Spacer()
        Text("+\(file.addedLines)  -\(file.removedLines)")
          .font(theme.typography.mono)
          .foregroundStyle(theme.palette.success)
          .id("editor-diff-stats")
      }
      .fillCrossAxis()
      Divider()
      VStack(alignment: .leading, spacing: 2) {
        ForEach(model.activeLines) { line in
          codeLineRow(line)
            .fillCrossAxis()
        }
      }
      .fillCrossAxis()
      .id("editor-code-lines")
    }
    .fillCrossAxis()
    .padding(theme.spacing.sm)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("editor-pane")
    .accessibilityLabel("Code and Diff Pane")
  }

  @AppActor
  private func codeLineRow(_ line: WorkspaceCodeLine) -> some View {
    var mono = theme.typography.mono
    mono.fontSize = 12
    return HStack(alignment: .center, spacing: 6) {
      Text(line.lineNumber, style: mono)
        .lineLimit(1)
        .foregroundStyle(theme.palette.foregroundSubtle)
        .frame(width: 30, alignment: .leading)
        .flexShrink(0)
      Text(line.kind.gutterSymbol, style: mono)
        .lineLimit(1)
        .fontWeight(.bold)
        .foregroundStyle(symbolColor(for: line.kind))
        .frame(width: 12)
        .flexShrink(0)
      Text(line.text, style: mono)
        .lineLimit(1)
        .foregroundStyle(theme.palette.foreground)
    }
    .padding(horizontal: theme.spacing.xs, vertical: 3)
    .background(backgroundColor(for: line.kind))
    .cornerRadius(theme.radii.xs)
    .id("code-line-\(line.id)")
    .accessibilityLabel("Line \(line.lineNumber)")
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
    VStack(alignment: .leading, spacing: theme.spacing.xs) {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        Text("Agent Tool Log Stream (50,000 rows)")
          .font(theme.typography.callout)
          .fontWeight(.semiBold)
          .foregroundStyle(theme.palette.foreground)
          .accessibilityRole(.heading)
          .id("log-stream-heading")
        Spacer()
        Text("Line #\(model.firstVisibleLogRow)")
          .font(theme.typography.mono)
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("log-stream-cursor")
        Button("Tail") { model.jumpToLogTail() }
          .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
          .background(theme.palette.surfaceInteractive)
          .foregroundStyle(theme.palette.foreground)
          .cornerRadius(theme.radii.xs)
          .id("log-tail-button")
          .accessibilityLabel("Jump To Log Tail")
      }
      .fillCrossAxis()
      Divider()
      List(
        count: WorkspaceModel.totalLogRows,
        estimatedRowHeight: Double(WorkspaceModel.logRowHeight),
        overscan: 2,
        scrollOffset: model.logScrollOffset,
        onScroll: { model.scrollLogs(by: $0) }
      ) { index in
        logRow(index: index)
      }
      .frame(width: .percent(1.0), height: .points(WorkspaceModel.logViewportHeight))
      .fillCrossAxis()
      .cornerRadius(theme.radii.xs)
      .id("agent-log-list")
      .accessibilityLabel("50,000 Row Agent Log Stream")
    }
    .fillCrossAxis()
    .padding(theme.spacing.sm)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("log-stream-pane")
    .accessibilityLabel("Agent Log Stream Pane")
  }

  @AppActor
  private func logRow(index: Int) -> some View {
    let entry = WorkspaceModel.logEntry(at: index)
    var mono = theme.typography.mono
    mono.fontSize = 12
    return HStack(alignment: .center, spacing: 6) {
      Text(entry.timestamp, style: mono)
        .lineLimit(1)
        .fontSize(11)
        .foregroundStyle(theme.palette.foregroundSubtle)
        .frame(width: 56, alignment: .leading)
        .flexShrink(0)
      Text(entry.level)
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontWeight(.bold)
        .foregroundStyle(color(forLevel: entry.level))
        .frame(width: 34, alignment: .leading)
        .flexShrink(0)
      Text(entry.message, style: mono)
        .lineLimit(1)
        .foregroundStyle(theme.palette.foreground)
    }
    .padding(horizontal: theme.spacing.sm, vertical: 3)
    .background(index % 2 == 0 ? theme.palette.surface : theme.palette.surfaceSubtle)
    .id("log-row-\(index)")
    .accessibilityLabel("Log \(index) \(entry.level)")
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
