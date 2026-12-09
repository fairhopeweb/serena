import Serena

/// Top-level `SerenaStudio` multi-pane workbench combining `SerenaKit` components,
/// surgical SE-0506 `ObservedSubtree` boundaries, `.sheet` command palette, and `ToastStack`.
struct StudioView: View {
  let model: StudioModel
  @Environment(\.theme) private var envTheme

  var body: some View {
    let resolvedTheme = model.resolvedTheme(from: envTheme)
    let splitRatioBinding = Binding<Float>(
      get: { model.sidebarRatio },
      set: { next in model.updateSidebarRatio(next) }
    )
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
        .alignSelf(.stretch)
        Divider()
        SplitPane(
          orientation: .horizontal,
          ratio: splitRatioBinding,
          minRatio: 0.30,
          maxRatio: 0.44,
          dividerThickness: 6,
          keyPrefix: "studio-split"
        ) {
          ObservedSubtree(id: "studio-sidebar") {
            StudioPanes.sidebar(model: model)
          }
        } second: {
          ObservedSubtree(id: "studio-workspace") {
            StudioPanes.workspace(model: model)
          }
        }
        .alignSelf(.stretch)
        .flexGrow(1)
        .id("studio-main-split")
        Divider()
        ObservedSubtree(id: "studio-status-bar") {
          Self.statusBar(model: model)
        }
        .alignSelf(.stretch)
      }
      .frame(width: .percent(1.0), height: .percent(1.0))
      .background(resolvedTheme.palette.canvas)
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
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(resolvedTheme.palette.canvas)
    .id("studio-root")
    .accessibilityLabel("SerenaStudio")
    .sheet(isPresented: isPalettePresented) {
      Self.commandPaletteSheet(model: model)
    }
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
    let tabSelection = Binding<String>(
      get: { model.activeTab.rawValue },
      set: { tabID in
        if let tab = StudioTab(rawValue: tabID) {
          model.selectTab(tab)
        }
      }
    )

    return HStack(alignment: .center, spacing: theme.spacing.sm) {
      HStack(alignment: .center, spacing: 6) {
        IconGlyphView(.spark, size: 22, label: "SerenaStudio")
          .flexShrink(0)
        Text("Studio")
          .lineLimit(1)
          .font(theme.typography.callout)
          .fontWeight(.bold)
          .foregroundStyle(theme.palette.foreground)
          .flexShrink(0)
          .id("studio-brand-title")
        Badge(model.gitSnapshot.branch, variant: .accent)
          .flexShrink(0)
          .id("studio-branch-badge")
      }
      .flexShrink(0)

      Tabs(
        items: tabItems,
        selection: tabSelection,
        keyPrefix: "studio-tabs",
        label: "Studio Workspace Tabs"
      )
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
    .role(.toolbar)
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
    .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
    .frame(height: 32)
    .background(theme.palette.surfaceSubtle)
    .id("studio-status-bar")
    .accessibilityLabel("Studio Status Bar")
  }

  @AppActor
  private static func commandPaletteSheet(model: StudioModel) -> StyledView {
    let theme = Environment(\.theme).wrappedValue
    return VStack(alignment: .leading, spacing: theme.spacing.md) {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
          Text("Command Palette")
            .font(theme.typography.title)
            .role(.heading)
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
      .alignSelf(.stretch)
      Divider()
      VStack(alignment: .leading, spacing: theme.spacing.sm) {
        TextField(
          "Filter commands",
          controller: model.commandSearchController,
          placeholder: "Type a command (diff, code, markdown, events)..."
        )
        .alignSelf(.stretch)
        .background(theme.palette.surface)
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
      .alignSelf(.stretch)
      Divider()
      HStack(alignment: .center, spacing: theme.spacing.sm, justify: .end) {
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
      .alignSelf(.stretch)
    }
    .frame(width: 440)
    .id("studio-command-sheet")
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
