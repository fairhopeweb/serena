import Serena

/// Top-level `SerenaStudio` multi-pane workbench combining `SerenaKit` components,
/// surgical SE-0506 `ObservedSubtree` boundaries, `ModalDialog` palette, and `ToastStack`.
struct StudioView: View {
  let model: StudioModel
  @Environment(\.theme) private var envTheme

  var body: some View {
    let resolvedTheme = model.resolvedTheme(from: envTheme)
    ZStack(alignment: .stretch, justify: .start) {
      VStack(alignment: .stretch, spacing: 0) {
        ObservedSubtree(id: "studio-header") {
          Self.headerBar(model: model)
        }
        Divider()
        SplitPane(
          orientation: .horizontal,
          ratio: model.sidebarRatio,
          minRatio: 0.30,
          maxRatio: 0.44,
          dividerThickness: 6,
          keyPrefix: "studio-split",
          onRatioChange: { next in model.updateSidebarRatio(next) }
        ) {
          ObservedSubtree(id: "studio-sidebar") {
            StudioPanes.sidebar(model: model)
          }
        } second: {
          ObservedSubtree(id: "studio-workspace") {
            StudioPanes.workspace(model: model)
          }
        }
        .flexGrow(1)
        .id("studio-main-split")
        Divider()
        ObservedSubtree(id: "studio-status-bar") {
          Self.statusBar(model: model)
        }
      }
      .frame(width: .percent(1.0), height: .percent(1.0))
      .fill(resolvedTheme.palette.canvas)
      .id("studio-workbench")

      ObservedSubtree(id: "studio-toasts") {
        ToastStack(
          items: model.toasts,
          position: .bottomTrailing,
          maxVisible: 3,
          width: 284,
          margin: 40,
          onDismiss: { id in model.dismissToast(id: id) }
        )
        .id("studio-toast-stack")
      }

      ObservedSubtree(id: "studio-modal") {
        Self.commandPaletteModal(model: model)
      }
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .fill(resolvedTheme.palette.canvas)
    .id("studio-root")
    .label("SerenaStudio")
    .preferredTheme(resolvedTheme)
  }
}

extension StudioView {
  @AppActor
  private static func headerBar(model: StudioModel) -> StyledView {
    let theme = Environment(\.theme).wrappedValue
    let isDark = theme.colorScheme == .dark
    let tabItems: [TabItem] = StudioTab.allCases.map { tab in
      TabItem(id: tab.rawValue, title: tab.title)
    }

    return HStack(alignment: .center, spacing: theme.spacing.sm) {
      HStack(alignment: .center, spacing: 6) {
        IconGlyphView(.spark, size: 22, label: "SerenaStudio")
          .flexShrink(0)
        Text("Studio")
          .maxLines(1)
          .font(theme.typography.callout)
          .fontWeight(.bold)
          .foregroundColor(theme.palette.foreground)
          .flexShrink(0)
          .id("studio-brand-title")
        Badge(model.gitSnapshot.branch, variant: .accent)
          .flexShrink(0)
          .id("studio-branch-badge")
      }
      .flexShrink(0)

      Tabs(
        items: tabItems,
        selectedID: model.activeTab.rawValue,
        keyPrefix: "studio-tabs",
        label: "Studio Workspace Tabs"
      ) { tabID in
        if let tab = StudioTab(rawValue: tabID) {
          model.selectTab(tab)
        }
      }
      .flexShrink(0)
      .id("studio-header-tabs")

      Spacer()

      Button("Cmd K") {
        model.openCommandPalette()
      }
      .padding(horizontal: theme.spacing.sm, vertical: 5)
      .fontSize(12)
      .fill(theme.palette.surfaceInteractive)
      .foregroundColor(theme.palette.foreground)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.sm)
      .flexShrink(0)
      .id("studio-command-trigger")
      .label("Open Command Palette")

      Button(isDark ? "Light" : "Dark") {
        model.toggleTheme(currentScheme: theme.colorScheme)
      }
      .padding(horizontal: theme.spacing.sm, vertical: 5)
      .fontSize(12)
      .fill(theme.palette.surfaceSubtle)
      .foregroundColor(theme.palette.foreground)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.sm)
      .flexShrink(0)
      .id("studio-theme-toggle")
      .label("Toggle Light or Dark Theme")
    }
    .frame(height: 48)
    .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
    .fill(theme.palette.surface)
    .role(.toolbar)
    .id("studio-header-bar")
    .label("SerenaStudio Header")
  }

  @AppActor
  private static func statusBar(model: StudioModel) -> StyledView {
    let theme = Environment(\.theme).wrappedValue
    let budget = min(max(model.frameBudget.value, 0.05), 1.0)
    let budgetPercent = Int((budget * 100.0).rounded())
    let loopback = model.loopbackStatus
    let modeTag = model.gitSnapshot.isLive ? "LIVE" : "DET"

    return HStack(alignment: .center, spacing: theme.spacing.md) {
      HStack(alignment: .center, spacing: 6) {
        Box()
          .frame(width: 8, height: 8)
          .fill(theme.palette.success)
          .liveColor(model.statusPulse)
          .cornerRadius(4)
          .id("studio-status-pulse")
        Text("NIO \(loopback.statusCode) OK · \(loopback.formattedLatency)")
          .maxLines(1)
          .font(theme.typography.caption)
          .fontWeight(.semiBold)
          .foregroundColor(theme.palette.foreground)
          .id("studio-status-loopback")
      }
      .flexShrink(0)

      Text("Git [\(modeTag)] \(model.gitSnapshot.changes.count) changed")
        .maxLines(1)
        .font(theme.typography.caption)
        .foregroundColor(theme.palette.foregroundMuted)
        .id("studio-status-git")

      Spacer()

      HStack(alignment: .center, spacing: 6) {
        Text("Frame \(budgetPercent)%")
          .maxLines(1)
          .font(theme.typography.mono)
          .fontSize(11)
          .foregroundColor(theme.palette.foregroundMuted)
          .id("studio-budget-label")
        HStack(alignment: .center, spacing: 0) {
          Box()
            .frame(width: .percent(budget), height: .points(7))
            .fill(theme.palette.accent)
            .liveOpacity(model.frameBudget)
            .cornerRadius(4)
            .id("studio-budget-fill")
        }
        .frame(width: 68, height: 7)
        .fill(theme.palette.surfaceInteractive)
        .cornerRadius(4)
        .clipToBounds(true)
        .id("studio-budget-track")
      }
      .flexShrink(0)

      Scrollbar(
        progress: model.activeScrollProgress,
        thumbRatio: 0.30,
        orientation: .horizontal,
        trackLength: 64,
        thickness: 6
      )
      .flexShrink(0)
      .id("studio-status-scrollbar")
    }
    .frame(height: 32)
    .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
    .fill(theme.palette.surfaceSubtle)
    .id("studio-status-bar")
    .label("Studio Status Bar")
  }

  @AppActor
  private static func commandPaletteModal(model: StudioModel) -> StyledView {
    let theme = Environment(\.theme).wrappedValue
    return ModalDialog(
      isPresented: model.isCommandPaletteOpen,
      title: "Command Palette",
      subtitle: "Quick actions, panes, and probes",
      width: 460,
      keyPrefix: "studio-cmd",
      onDismiss: { model.closeCommandPalette() }
    ) {
      VStack(alignment: .stretch, spacing: theme.spacing.sm) {
        TextField(
          "Filter commands",
          controller: model.commandSearchController,
          placeholder: "Type a command (diff, code, markdown, events)..."
        )
        .fill(theme.palette.surface)
        .border(theme.palette.border, width: 1)
        .id("studio-cmd-input")

        DropdownMenu(
          items: Self.commandMenuItems(model: model, theme: theme),
          isOpen: true,
          width: 420,
          highlightedItemID: model.highlightedCommandID,
          keyPrefix: "studio-cmd-menu",
          label: "Studio Commands",
          onHoverItem: { id in model.highlightedCommandID = id },
          onDismiss: { model.closeCommandPalette() }
        )
        .id("studio-cmd-dropdown")
      }
    } footer: {
      Text("Esc to dismiss")
        .maxLines(1)
        .font(theme.typography.caption)
        .foregroundColor(theme.palette.foregroundSubtle)
      Spacer()
      Button("Close") { model.closeCommandPalette() }
        .padding(horizontal: theme.spacing.md, vertical: 6)
        .fill(theme.palette.surfaceInteractive)
        .foregroundColor(theme.palette.foreground)
        .cornerRadius(theme.radii.sm)
        .id("studio-cmd-cancel")
      Button("Run Toggle") {
        model.toggleDiffMode()
        model.closeCommandPalette()
      }
      .padding(horizontal: theme.spacing.md, vertical: 6)
      .cornerRadius(theme.radii.sm)
      .id("studio-cmd-run")
    }
    .id("studio-command-modal")
  }

  @AppActor
  private static func commandMenuItems(model: StudioModel, theme: Theme) -> [MenuItem] {
    [
      MenuItem(
        id: "cmd-toggle-diff",
        title: "Toggle Split / Unified Diff",
        shortcut: "Cmd+D"
      ) {
        model.selectTab(.diff)
        model.toggleDiffMode()
      },
      MenuItem(
        id: "cmd-open-docs",
        title: "Open Phase 8 Markdown Runbook",
        shortcut: "Cmd+3"
      ) {
        model.selectTab(.docs)
      },
      MenuItem(
        id: "cmd-open-events",
        title: "Inspect 50,000-Row Event Table",
        shortcut: "Cmd+4"
      ) {
        model.selectTab(.events)
      },
      MenuItem(
        id: "cmd-toggle-theme",
        title: "Switch Light / Dark Appearance",
        shortcut: "Cmd+T"
      ) {
        model.toggleTheme(currentScheme: theme.colorScheme)
      },
    ]
  }
}
