import Serena

/// Clean 3-pane agent-native coding workspace built purely with Serena's flat `StylePatch` DSL
/// and surgical SE-0506 `ObservedSubtree` boundaries.
struct WorkspaceView: View {
  let model: WorkspaceModel

  var body: some View {
    let theme = UIEnvironment.current.theme
    HStack(alignment: .stretch, spacing: 0) {
      ObservedSubtree(id: "workspace-sidebar") {
        WorkspaceSidebarPane(model: model, theme: theme)
      }
      Divider(orientation: .vertical)
      VStack(alignment: .stretch, spacing: 0) {
        ObservedSubtree(id: "workspace-header") {
          WorkspaceHeaderBar(model: model, theme: theme)
        }
        Divider()
        VStack(alignment: .stretch, spacing: theme.spacing.sm) {
          ObservedSubtree(id: "workspace-editor") {
            WorkspaceEditorPane(model: model, theme: theme)
          }
          ObservedSubtree(id: "workspace-logs") {
            WorkspaceLogStreamPane(model: model, theme: theme)
          }
        }
        .flexGrow(1)
        .padding(theme.spacing.sm)
        .id("workspace-main-split")
        Divider()
        ObservedSubtree(id: "workspace-composer") {
          WorkspacePromptComposer(model: model, theme: theme)
        }
        Divider()
        ObservedSubtree(id: "workspace-status-bar") {
          WorkspaceStatusBar(model: model, theme: theme)
        }
      }
      .flexGrow(1)
      .id("workspace-main-column")
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .fill(theme.palette.canvas)
    .id("workspace-root")
    .label("Serena Agent Workspace")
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
      .fill(fallback)
      .liveColor(pulse)
      .cornerRadius(4)
      .id(id)
      .label(label)
  }
}

private struct WorkspaceHeaderBar: View {
  let model: WorkspaceModel
  let theme: Theme

  var body: some View {
    let file = model.selectedFile
    HStack(alignment: .center, spacing: theme.spacing.sm) {
      Text(file.path)
        .font(theme.typography.title)
        .foregroundColor(theme.palette.foreground)
        .role(.heading)
        .id("active-file-title")
        .label(file.path)
      Spacer()
      modeButton(title: "Code", target: .code, id: "mode-code-button")
      modeButton(title: "Diff", target: .diff, id: "mode-diff-button")
      statusPill
    }
    .frame(height: 46)
    .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
    .fill(theme.palette.surface)
    .role(.toolbar)
    .id("workspace-header")
    .label("Workspace Header")
  }

  @AppActor
  private func modeButton(title: String, target: WorkspacePaneMode, id: String) -> some View {
    let isActive = model.paneMode == target
    return Button(title) { model.setPaneMode(target) }
      .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
      .fill(isActive ? theme.palette.accent : theme.palette.surfaceInteractive)
      .foregroundColor(isActive ? theme.palette.foregroundOnAccent : theme.palette.foreground)
      .cornerRadius(theme.radii.sm)
      .id(id)
      .label("\(title) Mode")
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
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundColor(theme.palette.foreground)
        .id("header-status-label")
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .fill(theme.palette.surfaceSubtle)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.pill)
    .id("header-status-pill")
    .label("Live Agent Status")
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
      .label("Agent Prompt Input")
      Button("Run") { model.submitPrompt() }
        .id("prompt-submit-button")
        .label("Run Agent Prompt")
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.sm)
    .fill(theme.palette.surface)
    .id("prompt-composer")
    .label("Prompt Composer")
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
          .foregroundColor(theme.palette.foreground)
          .id("status-bar-state")
      }
      Text("Runs: \(model.submittedPrompts)")
        .font(theme.typography.caption)
        .foregroundColor(theme.palette.foregroundMuted)
        .id("status-bar-runs")
      Spacer()
      Text("Tokens \(model.tokenUsagePercent)%")
        .font(theme.typography.caption)
        .foregroundColor(theme.palette.foregroundMuted)
        .id("status-bar-tokens")
      HStack(alignment: .center, spacing: 0) {
        Box()
          .frame(width: .percent(fraction), height: .points(8))
          .fill(theme.palette.accent)
          .liveOpacity(model.tokenProgress)
          .cornerRadius(4)
          .id("token-progress-fill")
          .label("Live Token Progress")
      }
      .frame(width: 88, height: 8)
      .fill(theme.palette.surfaceInteractive)
      .cornerRadius(4)
      .clipToBounds(true)
      .id("token-progress-track")
      .label("Token Progress Track")
    }
    .frame(height: 30)
    .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
    .fill(theme.palette.surfaceSubtle)
    .id("status-bar")
    .label("Workspace Status Bar")
  }
}
