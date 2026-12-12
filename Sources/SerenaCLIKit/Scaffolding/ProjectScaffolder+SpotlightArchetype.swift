// MARK: - Shared Entrypoint Helpers

extension ProjectScaffolder {
  internal static func renderAppImports(slim: Bool) -> String {
    if slim {
      return """
        import Observation
        import Serena
        """ + "\n"
    }
    return """
      import Observation
      import Serena
      import SerenaAppTooling
      """ + "\n"
  }

  internal static func renderWindowEntrypoint(
    options: InitOptions,
    abstract: String,
    width: Int,
    height: Int,
    rootView: String
  ) -> String {
    if options.slim {
      return """
        @main
        struct \(options.name)App: App {
          var body: some Scene {
            Window("\(options.name)", width: \(width), height: \(height)) {
              \(rootView)
            }
          }
        }
        """ + "\n"
    }
    return """
      @main
      struct \(options.name)App: ToolingApp {
        static let executableName = "\(options.name)"
        static let abstract = "\(abstract)"

        var body: some Scene {
          Window("\(options.name)", width: \(width), height: \(height)) {
            \(rootView)
          }
        }
      }
      """ + "\n"
  }
}

// MARK: - Spotlight HUD Archetype

extension ProjectScaffolder {
  internal static func renderSpotlightHUDTemplate(_ options: InitOptions) -> String {
    let imports = Self.renderAppImports(slim: options.slim)
    let entry = Self.renderSpotlightEntrypoint(options)
    return imports + "\n" + Self.renderSpotlightModelSection() + "\n"
      + Self.renderSpotlightViewSection(name: options.name) + "\n" + entry
  }

  private static func renderSpotlightModelSection() -> String {
    """
    struct PaletteCommand: Identifiable, Sendable, Equatable {
      let id: String
      let title: String
      let subtitle: String
      let symbolName: String
      let shortcut: String
    }

    @AppActor
    @Observable
    final class SpotlightModel {
      var query: String = ""
      var selectedCommandID: String = "open-workspace"
      var statusMessage: String = "Press a command or Cmd+Space to toggle"
      var shortcutRegistered: Bool = false

      let commands: [PaletteCommand] = [
        PaletteCommand(
          id: "open-workspace",
          title: "Open Workspace",
          subtitle: "Jump directly into your active Serena project",
          symbolName: "folder",
          shortcut: "Cmd+O"
        ),
        PaletteCommand(
          id: "run-tests",
          title: "Run Swift Tests",
          subtitle: "Execute HeadlessSession visual & a11y checks",
          symbolName: "apple.terminal",
          shortcut: "Cmd+U"
        ),
        PaletteCommand(
          id: "toggle-inspector",
          title: "Inspect Layout",
          subtitle: "Capture semantic tree and layout bounds",
          symbolName: "sparkles",
          shortcut: "Cmd+I"
        ),
      ]

      var filteredCommands: [PaletteCommand] {
        let trimmed = query.lowercased()
        guard !trimmed.isEmpty else { return commands }
        return commands.filter {
          $0.title.lowercased().contains(trimmed) || $0.subtitle.lowercased().contains(trimmed)
        }
      }

      func runCommand(_ command: PaletteCommand) {
        selectedCommandID = command.id
        statusMessage = "Ran: \\(command.title)"
      }

      func registerHotkey(in center: GlobalShortcutCenter, togglePanel: TogglePanelAction) {
        guard !shortcutRegistered else { return }
        shortcutRegistered = true
        _ = center.register(
          id: "spotlight.toggle",
          shortcut: GlobalShortcut(key: .space, modifiers: [.meta])
        ) { event in
          if case .pressed = event {
            togglePanel(id: "spotlight-hud")
          }
        }
      }
    }
    """ + "\n"
  }

  private static func renderSpotlightViewSection(name: String) -> String {
    """
    struct SpotlightHUDView: View {
      @Environment(\\.theme) private var theme
      @Environment(\\.globalShortcuts) private var globalShortcuts
      @Environment(\\.togglePanel) private var togglePanel
      @State private var model = SpotlightModel()

      var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.sm) {
          HStack(alignment: .center, spacing: theme.spacing.sm) {
            Image(systemName: "magnifyingglass", size: 18)
              .foregroundStyle(theme.palette.accent)
            TextField("Search \(name) commands...", text: $model.query)
              .flexGrow(1)
              .id("spotlight-search-field")
          }
          .padding(horizontal: theme.spacing.md, vertical: theme.spacing.sm)
          Divider()
          VStack(alignment: .leading, spacing: theme.spacing.xs) {
            ForEach(model.filteredCommands) { command in
              Button {
                model.runCommand(command)
              } label: {
                HStack(alignment: .center, spacing: theme.spacing.sm) {
                  Image(systemName: command.symbolName, size: 16)
                    .foregroundStyle(theme.palette.accent)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(command.title)
                      .font(theme.typography.body)
                      .foregroundStyle(.primary)
                    Text(command.subtitle)
                      .font(theme.typography.caption)
                      .foregroundStyle(.secondary)
                  }
                  Spacer()
                  Text(command.shortcut)
                    .font(theme.typography.caption)
                    .foregroundStyle(.secondary)
                    .padding(horizontal: 8, vertical: 2)
                    .background(theme.palette.surfaceSubtle)
                    .cornerRadius(theme.radii.sm)
                }
                .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
              }
              .buttonStyle(.plain)
              .id("command-\\(command.id)")
              .accessibilityLabel(command.title)
            }
          }
          .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
          Divider()
          HStack(alignment: .center, spacing: theme.spacing.sm) {
            Text(model.statusMessage)
              .font(theme.typography.caption)
              .foregroundStyle(.secondary)
              .id("spotlight-status")
            Spacer()
          }
          .padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs)
        }
        .frame(width: 640)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear {
          model.registerHotkey(in: globalShortcuts, togglePanel: togglePanel)
        }
        .id("spotlight-root")
        .accessibilityLabel("\(name) Command Palette")
      }
    }
    """ + "\n"
  }

  private static func renderSpotlightEntrypoint(_ options: InitOptions) -> String {
    let header: String
    if options.slim {
      header = """
        @main
        struct \(options.name)App: App {
        """
    } else {
      header = """
        @main
        struct \(options.name)App: ToolingApp {
          static let executableName = "\(options.name)"
          static let abstract = "Floating translucent command palette with MenuBarExtra daemon."
        """
    }

    return """
      \(header)
        var body: some Scene {
          OverlayPanel(
            "\(options.name)",
            id: "spotlight-hud",
            width: 640,
            height: 420,
            overlaySpec: .commandPalette,
            behindWindowMaterial: .hudWindow,
            contentSizing: .fitHeight,
            initiallyVisible: false,
            transparent: true
          ) {
            SpotlightHUDView()
          }
          .behindWindowMaterial(.hudWindow, cornerRadius: 16)
          .preferredColorScheme(.dark)

          MenuBarExtra(
            "\(options.name)",
            id: "spotlight-tray",
            systemImage: "magnifyingglass",
            tooltip: "\(options.name) (Cmd+Space)",
            menuItems: [
              SystemTrayMenuItem(id: "open-palette", title: "Toggle Palette"),
              .separator(id: "sep-main"),
              SystemTrayMenuItem(id: "quit", title: "Quit"),
            ],
            panelID: "spotlight-hud"
          )
          .daemonMode(true)
        }
      }
      """ + "\n"
  }
}
