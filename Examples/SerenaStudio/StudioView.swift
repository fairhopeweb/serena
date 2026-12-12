import Serena

/// Top-level `SerenaStudio` multi-pane workbench combining `NavigationSplitView`, opt-in
/// `SerenaCode` / `SerenaMarkdown` / `SerenaMermaid` panes, surgical SE-0506 `ObservedSubtree`
/// boundaries, `.sheet` command palette, and local toast overlays.
struct StudioView: View {
  let model: StudioModel
  @Environment(\.theme) private var envTheme

  var body: some View {
    let resolvedTheme = model.resolvedTheme(from: envTheme)
    let isPalettePresented = Binding<Bool>(
      get: { model.isCommandPaletteOpen },
      set: { isOpen in
        if isOpen {
          model.openCommandPalette()
        } else {
          model.closeCommandPalette()
        }
      }
    )

    ZStack(alignment: .topLeading) {
      VStack(alignment: .leading, spacing: 0) {
        ObservedSubtree(id: "studio-header") {
          Self.headerBar(model: model)
        }
        .fillCrossAxis()
        Divider()
        NavigationSplitView(
          sidebarWidth: model.sidebarRatio * 1_000,
          showsHeaderBar: false
        ) {
          ObservedSubtree(id: "studio-sidebar") {
            StudioPanes.sidebar(model: model)
          }
          .navigationSplitViewColumnWidth(min: 220, ideal: model.sidebarRatio * 1_000, max: 440)
        } detail: {
          ObservedSubtree(id: "studio-workspace") {
            StudioPanes.workspace(model: model)
          }
        }
        .fillCrossAxis()
        .flexGrow(1)
        .id("studio-main-split")
        Divider()
        ObservedSubtree(id: "studio-status-bar") {
          Self.statusBar(model: model)
        }
        .fillCrossAxis()
      }
      .frame(width: .percent(1.0), height: .percent(1.0))
      .background(resolvedTheme.palette.canvas)
      .id("studio-workbench")

      ObservedSubtree(id: "studio-toasts") {
        StudioToastStack(
          items: model.toasts,
          loopbackStatus: model.loopbackStatus,
          onDismiss: { id in model.dismissToast(id: id) }
        )
        .id("studio-toast-stack")
      }
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(resolvedTheme.palette.canvas)
    .id("studio-root")
    .accessibilityLabel("SerenaStudio")
    .sheet(isPresented: isPalettePresented) {
      Self.commandPaletteSheet(model: model)
    }
    .preferredTheme(resolvedTheme)
    .task { await model.telemetry.loadIfNeeded() }
  }
}

extension StudioView {
  @AppActor
  private static func headerBar(model: StudioModel) -> StyledView {
    let theme = Environment(\.theme).wrappedValue
    let isDark = theme.colorScheme == .dark

    return HStack(alignment: .center, spacing: theme.spacing.sm) {
      HStack(alignment: .center, spacing: 6) {
        Image(systemName: "sparkles", size: 18)
          .foregroundStyle(theme.palette.accent)
          .flexShrink(0)
        Text("Studio")
          .lineLimit(1)
          .font(theme.typography.callout)
          .fontWeight(.bold)
          .foregroundStyle(theme.palette.foreground)
          .flexShrink(0)
          .id("studio-brand-title")
        StudioBadge(model.gitSnapshot.branch, variant: .accent)
          .flexShrink(0)
          .id("studio-branch-badge")
      }
      .flexShrink(0)

      StudioTabBar(activeTab: model.activeTab) { tab in
        model.selectTab(tab)
      }
      .flexShrink(0)
      .id("studio-header-tabs")

      Spacer()

      Button("Cmd K") {
        model.openCommandPalette()
      }
      .padding(horizontal: theme.spacing.sm, vertical: 5)
      .fontSize(12)
      .background(theme.palette.surfaceInteractive)
      .foregroundStyle(theme.palette.foreground)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.sm)
      .flexShrink(0)
      .id("studio-command-trigger")
      .accessibilityLabel("Open Command Palette")

      Button(isDark ? "Light" : "Dark") {
        model.toggleTheme(currentScheme: theme.colorScheme)
      }
      .padding(horizontal: theme.spacing.sm, vertical: 5)
      .fontSize(12)
      .background(theme.palette.surfaceSubtle)
      .foregroundStyle(theme.palette.foreground)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.sm)
      .flexShrink(0)
      .id("studio-theme-toggle")
      .accessibilityLabel("Toggle Light or Dark Theme")
    }
    .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
    .frame(height: 48)
    .background(theme.palette.surface)
    .id("studio-header-bar")
    .accessibilityLabel("SerenaStudio Header")
  }

  @AppActor
  private static func statusBar(model: StudioModel) -> StyledView {
    let theme = Environment(\.theme).wrappedValue
    let budget = min(max(model.frameBudget.value, 0.05), 1.0)
    let budgetPercent = Int((budget * 100.0).rounded())
    let loopback = model.loopbackStatus
    let modeTag = model.gitSnapshot.isLive ? "LIVE" : "DET"
    let scrollProgress = min(max(model.activeScrollProgress, 0.0), 1.0)

    return HStack(alignment: .center, spacing: theme.spacing.md) {
      HStack(alignment: .center, spacing: 6) {
        Box()
          .frame(width: 8, height: 8)
          .background(theme.palette.success)
          .liveColor(model.statusPulse)
          .cornerRadius(4)
          .id("studio-status-pulse")
        Text("NIO \(loopback.statusCode) OK · \(loopback.formattedLatency)")
          .lineLimit(1)
          .font(theme.typography.caption)
          .fontWeight(.semiBold)
          .foregroundStyle(theme.palette.foreground)
          .id("studio-status-loopback")
      }
      .flexShrink(0)

      Text("Git [\(modeTag)] \(model.gitSnapshot.changes.count) changed")
        .lineLimit(1)
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundMuted)
        .id("studio-status-git")

      Spacer()

      HStack(alignment: .center, spacing: 6) {
        Text("Frame \(budgetPercent)%")
          .lineLimit(1)
          .font(theme.typography.mono)
          .fontSize(11)
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("studio-budget-label")
        HStack(alignment: .center, spacing: 0) {
          Box()
            .frame(width: .percent(budget), height: .points(7))
            .background(theme.palette.accent)
            .liveOpacity(model.frameBudget)
            .cornerRadius(4)
            .id("studio-budget-fill")
        }
        .frame(width: 68, height: 7)
        .background(theme.palette.surfaceInteractive)
        .cornerRadius(4)
        .clipToBounds(true)
        .id("studio-budget-track")
      }
      .flexShrink(0)

      HStack(alignment: .center, spacing: 0) {
        Box()
          .frame(width: .percent(max(scrollProgress, 0.15)), height: .points(6))
          .background(theme.palette.foregroundSubtle)
          .cornerRadius(3)
      }
      .frame(width: 64, height: 6)
      .background(theme.palette.surfaceInteractive)
      .cornerRadius(3)
      .clipToBounds(true)
      .flexShrink(0)
      .id("studio-status-scrollbar")
    }
    .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
    .frame(height: 32)
    .background(theme.palette.surfaceSubtle)
    .id("studio-status-bar")
    .accessibilityLabel("Studio Status Bar")
  }

  @AppActor
  private static func commandPaletteSheet(model: StudioModel) -> StyledView {
    let theme = Environment(\.theme).wrappedValue
    let items = Self.commandMenuItems(model: model, theme: theme)
    return VStack(alignment: .leading, spacing: theme.spacing.md) {
      Self.commandPaletteHeader(model: model, theme: theme)
      Divider()
      VStack(alignment: .leading, spacing: theme.spacing.sm) {
        TextField(
          "Filter commands",
          controller: model.commandSearchController,
          placeholder: "Type a command (diff, code, markdown, events)..."
        )
        .fillCrossAxis()
        .background(theme.palette.surface)
        .border(theme.palette.border, width: 1)
        .id("studio-cmd-input")

        Self.commandPaletteList(model: model, items: items, theme: theme)
      }
      .fillCrossAxis()
      Divider()
      Self.commandPaletteFooter(model: model, theme: theme)
    }
    .frame(width: 440)
    .id("studio-command-sheet")
  }

  @AppActor
  private static func commandPaletteHeader(model: StudioModel, theme: Theme) -> StyledView {
    HStack(alignment: .center, spacing: theme.spacing.sm) {
      VStack(alignment: .leading, spacing: theme.spacing.xxs) {
        Text("Command Palette")
          .font(theme.typography.title)
          .accessibilityAddTraits(.isHeader)
        Text("Quick actions, panes, and probes")
          .font(theme.typography.callout)
          .foregroundStyle(theme.palette.foregroundMuted)
      }
      .flexGrow(1)
      Button("Close") { model.closeCommandPalette() }
        .buttonStyle(.bordered)
        .accessibilityLabel("Close dialog")
        .id("studio-cmd.close")
    }
    .fillCrossAxis()
  }

  @AppActor
  private static func commandPaletteList(
    model: StudioModel,
    items: [StudioCommandItem],
    theme: Theme
  ) -> StyledView {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(items) { item in
        let isHighlighted = model.highlightedCommandID == item.id
        HStack(alignment: .center, spacing: theme.spacing.sm) {
          Text(item.title)
            .font(theme.typography.callout)
            .foregroundStyle(theme.palette.foreground)
            .flexGrow(1)
          Text(item.shortcut)
            .font(theme.typography.mono)
            .fontSize(11)
            .foregroundStyle(theme.palette.foregroundMuted)
        }
        .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
        .background(isHighlighted ? theme.palette.accentSubtle : theme.palette.surfaceSubtle)
        .cornerRadius(theme.radii.sm)
        .onPress {
          model.highlightedCommandID = item.id
          item.action()
          model.closeCommandPalette()
        }
        .id("studio-cmd-menu.\(item.id)")
      }
    }
    .fillCrossAxis()
    .id("studio-cmd-dropdown")
  }

  @AppActor
  private static func commandPaletteFooter(model: StudioModel, theme: Theme) -> StyledView {
    HStack(spacing: theme.spacing.sm, contentAlignment: .trailing) {
      Text("Esc to dismiss")
        .lineLimit(1)
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundSubtle)
      Spacer()
      Button("Close") { model.closeCommandPalette() }
        .buttonStyle(.bordered)
        .id("studio-cmd-cancel")
      Button("Run Toggle") {
        model.toggleDiffMode()
        model.closeCommandPalette()
      }
      .buttonStyle(.borderedProminent)
      .id("studio-cmd-run")
    }
    .fillCrossAxis()
  }

  @AppActor
  private static func commandMenuItems(
    model: StudioModel,
    theme: Theme
  ) -> [StudioCommandItem] {
    [
      StudioCommandItem(
        id: "cmd-toggle-diff",
        title: "Toggle Split / Unified Diff",
        shortcut: "Cmd+D"
      ) {
        model.selectTab(.diff)
        model.toggleDiffMode()
      },
      StudioCommandItem(
        id: "cmd-open-docs",
        title: "Open Architecture Markdown Runbook",
        shortcut: "Cmd+3"
      ) {
        model.selectTab(.docs)
      },
      StudioCommandItem(
        id: "cmd-open-events",
        title: "Inspect 50,000-Row Event Table",
        shortcut: "Cmd+4"
      ) {
        model.selectTab(.events)
      },
      StudioCommandItem(
        id: "cmd-toggle-theme",
        title: "Switch Light / Dark Appearance",
        shortcut: "Cmd+T"
      ) {
        model.toggleTheme(currentScheme: theme.colorScheme)
      },
    ]
  }
}
