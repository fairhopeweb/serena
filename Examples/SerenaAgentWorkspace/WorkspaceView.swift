import Serena

/// Clean 3-pane agent-native coding workspace built purely with Serena's flat `StylePatch` DSL
/// and surgical SE-0506 `ObservedSubtree` boundaries.
struct WorkspaceView: View {
  let model: WorkspaceModel
  @Environment(\.theme) private var theme

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      ObservedSubtree(id: "workspace-sidebar") {
        WorkspaceSidebarPane(model: model, theme: theme)
      }
      Divider()
      VStack(alignment: .leading, spacing: 0) {
        ObservedSubtree(id: "workspace-header") {
          WorkspaceHeaderBar(model: model, theme: theme)
        }
        .fillCrossAxis()
        Divider()
        VStack(alignment: .leading, spacing: theme.spacing.sm) {
          ObservedSubtree(id: "workspace-editor") {
            WorkspaceEditorPane(model: model, theme: theme)
          }
          ObservedSubtree(id: "workspace-logs") {
            WorkspaceLogStreamPane(model: model, theme: theme)
          }
        }
        .fillCrossAxis()
        .flexGrow(1)
        .padding(theme.spacing.sm)
        .id("workspace-main-split")
        Divider()
        ObservedSubtree(id: "workspace-composer") {
          WorkspacePromptComposer(model: model, theme: theme)
        }
        .fillCrossAxis()
        Divider()
        ObservedSubtree(id: "workspace-status-bar") {
          WorkspaceStatusBar(model: model, theme: theme)
        }
        .fillCrossAxis()
      }
      .fillCrossAxis()
      .flexGrow(1)
      .id("workspace-main-column")
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.canvas)
    .id("workspace-root")
    .accessibilityLabel("Serena Agent Workspace")
  }
}

/// Lock-free 120 Hz status indicator dot bound directly to `Live<Color>`.
struct LiveStatusDot: View {
  let pulse: Live<Color>
  let fallback: Color
  let id: String
  let label: String

  var body: some View {
    Box()
      .frame(width: 8, height: 8)
      .background(fallback)
      .liveColor(pulse)
      .cornerRadius(4)
      .id(id)
      .accessibilityLabel(label)
  }
}

private struct WorkspaceHeaderBar: View {
  let model: WorkspaceModel
  let theme: Theme

  var body: some View {
    let file = model.selectedFile
    HStack(alignment: .center, spacing: theme.spacing.sm) {
      Text(file.path)
        .lineLimit(1)
        .truncationMode(.head)
        .font(theme.typography.title)
        .flexShrink(1)
        .foregroundStyle(theme.palette.foreground)
        .accessibilityRole(.heading)
        .id("active-file-title")
        .accessibilityLabel(file.path)
      Spacer()
      modeButton(title: "Code", target: .code, id: "mode-code-button")
      modeButton(title: "Diff", target: .diff, id: "mode-diff-button")
      statusPill
    }
    .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
    .frame(height: 46)
    .background(theme.palette.surface)
    .accessibilityRole(.toolbar)
    .id("workspace-header")
    .accessibilityLabel("Workspace Header")
  }

  @AppActor
  private func modeButton(title: String, target: WorkspacePaneMode, id: String) -> some View {
    let isActive = model.paneMode == target
    return Button(title) { model.setPaneMode(target) }
      .lineLimit(1)
      .flexShrink(0)
      .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
      .background(isActive ? theme.palette.accent : theme.palette.surfaceInteractive)
      .foregroundStyle(isActive ? theme.palette.foregroundOnAccent : theme.palette.foreground)
      .cornerRadius(theme.radii.sm)
      .id(id)
      .accessibilityLabel("\(title) Mode")
  }

  @AppActor
  private var statusPill: some View {
    HStack(alignment: .center, spacing: theme.spacing.xs) {
      LiveStatusDot(
        pulse: model.statusPulse,
        fallback: theme.palette.success,
        id: "header-status-dot",
        label: "Header Status Pulse"
      )
      Text(model.agentStateLabel)
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.foreground)
        .id("header-status-label")
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .background(theme.palette.surfaceSubtle)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.pill)
    .flexShrink(0)
    .id("header-status-pill")
    .accessibilityLabel("Live Agent Status")
  }
}

private struct WorkspacePromptComposer: View {
  let model: WorkspaceModel
  let theme: Theme

  var body: some View {
    HStack(alignment: .center, spacing: theme.spacing.sm) {
      TextField(
        "Agent Prompt",
        controller: model.promptController,
        placeholder: "Ask Serena agent to inspect, diff, or verify..."
      )
      .flexGrow(1)
      .id("prompt-field")
      .accessibilityLabel("Agent Prompt Input")
      Button("Run") { model.submitPrompt() }
        .id("prompt-submit-button")
        .accessibilityLabel("Run Agent Prompt")
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.sm)
    .background(theme.palette.surface)
    .id("prompt-composer")
    .accessibilityLabel("Prompt Composer")
  }
}

private struct WorkspaceStatusBar: View {
  let model: WorkspaceModel
  let theme: Theme

  var body: some View {
    let fraction = min(max(model.tokenProgress.value, 0.05), 1.0)
    HStack(alignment: .center, spacing: theme.spacing.md) {
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        LiveStatusDot(
          pulse: model.statusPulse,
          fallback: theme.palette.success,
          id: "status-bar-pulse",
          label: "Live Status Pulse"
        )
        Text(model.agentStateLabel)
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foreground)
          .id("status-bar-state")
      }
      Text("Runs: \(model.submittedPrompts)")
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundMuted)
        .id("status-bar-runs")
      Spacer()
      Text("Tokens \(model.tokenUsagePercent)%")
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundMuted)
        .id("status-bar-tokens")
      HStack(alignment: .center, spacing: 0) {
        Box()
          .frame(width: .percent(fraction), height: .points(8))
          .background(theme.palette.accent)
          .liveOpacity(model.tokenProgress)
          .cornerRadius(4)
          .id("token-progress-fill")
          .accessibilityLabel("Live Token Progress")
      }
      .frame(width: 88, height: 8)
      .background(theme.palette.surfaceInteractive)
      .cornerRadius(4)
      .clipToBounds(true)
      .id("token-progress-track")
      .accessibilityLabel("Token Progress Track")
    }
    .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
    .frame(height: 30)
    .background(theme.palette.surfaceSubtle)
    .id("status-bar")
    .accessibilityLabel("Workspace Status Bar")
  }
}
