// MARK: - Settings Archetype

extension ProjectScaffolder {
  internal static func renderSettingsTemplate(_ options: InitOptions) -> String {
    let imports = Self.renderAppImports(slim: options.slim)
    let entry = Self.renderWindowEntrypoint(
      options: options,
      abstract: "System Settings starter with NavigationSplitView and grouped Form.",
      width: 960,
      height: 680,
      rootView: "SettingsView()"
    )
    return imports + "\n" + Self.renderSettingsModelSection() + "\n"
      + Self.renderSettingsSidebarSection(name: options.name) + "\n"
      + Self.renderSettingsDetailSection(name: options.name) + "\n" + entry
  }

  private static func renderSettingsModelSection() -> String {
    """
    struct SettingsSectionItem: Identifiable, Sendable, Equatable {
      let id: String
      let title: String
      let symbolName: String
    }

    @AppActor
    @Observable
    final class SettingsModel {
      var columnVisibility: NavigationSplitViewVisibility = .all
      var selectedSectionID: String? = "appearance"
      var useDarkMode: Bool = false
      var notificationsEnabled: Bool = true
      var reduceMotion: Bool = false
      var textScale: Double = 1.0
      var sidebarDensity: String = "Medium"

      let sections: [SettingsSectionItem] = [
        SettingsSectionItem(id: "appearance", title: "Appearance", symbolName: "paintpalette"),
        SettingsSectionItem(id: "notifications", title: "Notifications", symbolName: "bell"),
        SettingsSectionItem(id: "general", title: "General", symbolName: "gearshape"),
      ]

      var activeTitle: String {
        sections.first { $0.id == selectedSectionID }?.title ?? "Appearance"
      }
    }
    """ + "\n"
  }

  private static func renderSettingsSidebarSection(name: String) -> String {
    """
    struct SettingsView: View {
      @Environment(\\.theme) private var envTheme
      @State private var model = SettingsModel()

      var body: some View {
        let theme: Theme = model.useDarkMode ? .dark : envTheme

        NavigationSplitView(columnVisibility: $model.columnVisibility, showsHeaderBar: false) {
          VStack(alignment: .leading, spacing: theme.spacing.sm) {
            Text("\(name)")
              .font(theme.typography.headline)
              .foregroundStyle(.primary)
              .accessibilityAddTraits(.isHeader)
              .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
              .id("settings-title")
            List(
              model.sections,
              selection: $model.selectedSectionID,
              estimatedRowHeight: 36,
              spacing: 4
            ) { section in
              HStack(alignment: .center, spacing: theme.spacing.sm) {
                Image(systemName: section.symbolName, size: 15)
                  .foregroundStyle(theme.palette.accent)
                Text(section.title)
                  .foregroundStyle(.primary)
              }
              .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
              .id("settings-row-\\(section.id)")
            }
            .listStyle(.sidebar)
            .fillCrossAxis()
            .flexGrow(1)
            .id("settings-sidebar")
          }
          .padding(theme.spacing.sm)
          .background(theme.palette.surfaceSubtle)
          .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 280)
    """
  }

  private static func renderSettingsDetailSection(name: String) -> String {
    """
        } detail: {
          Form {
            Section(model.activeTitle) {
              Toggle("Dark Appearance", isOn: $model.useDarkMode)
                .id("settings-dark-toggle")
              Picker("Sidebar Density", selection: $model.sidebarDensity) {
                Text("Compact").tag("Compact")
                Text("Medium").tag("Medium")
                Text("Spacious").tag("Spacious")
              }
              .pickerStyle(.menu)
              .id("settings-density-picker")
              Slider(value: $model.textScale, in: 0.8...1.4, step: 0.1) {
                Text("Text Scale")
              }
              .id("settings-scale-slider")
            }
            Section("System") {
              Toggle("Enable Notifications", isOn: $model.notificationsEnabled)
                .id("settings-notifications-toggle")
              Toggle("Reduce Motion", isOn: $model.reduceMotion)
                .id("settings-motion-toggle")
              LabeledContent("Engine", value: "Serena GPU")
                .id("settings-engine-info")
            }
          }
          .formStyle(.grouped)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(theme.palette.canvas)
          .id("settings-form")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.palette.canvas)
        .preferredTheme(theme)
        .id("settings-root")
        .accessibilityLabel("\(name)")
      }
    }
    """ + "\n"
  }
}

// MARK: - Three-Pane Archetype

extension ProjectScaffolder {
  internal static func renderThreePaneTemplate(_ options: InitOptions) -> String {
    let imports = Self.renderAppImports(slim: options.slim)
    let entry = Self.renderWindowEntrypoint(
      options: options,
      abstract: "Three-pane mail and notes starter with NavigationSplitView.",
      width: 1200,
      height: 760,
      rootView: "ThreePaneView()"
    )
    return imports + "\n" + Self.renderThreePaneModelSection(name: options.name) + "\n"
      + Self.renderThreePaneSplitSection(name: options.name) + "\n"
      + Self.renderThreePaneDetailSection() + "\n" + entry
  }

  private static func renderThreePaneModelSection(name: String) -> String {
    Self.renderThreePaneTypesSection() + "\n" + Self.renderThreePaneStateSection(name: name)
  }

  private static func renderThreePaneTypesSection() -> String {
    """
    struct FolderItem: Identifiable, Sendable, Equatable {
      let id: String
      let title: String
      let symbolName: String
    }

    struct MessageItem: Identifiable, Sendable, Equatable {
      let id: String
      let folderID: String
      let sender: String
      let subject: String
      let body: String
      var isStarred: Bool
    }
    """ + "\n"
  }

  private static func renderThreePaneStateSection(name: String) -> String {
    """
    @AppActor
    @Observable
    final class ThreePaneModel {
      var columnVisibility: NavigationSplitViewVisibility = .all
      var selectedFolderID: String? = "inbox"
      var selectedMessageID: String? = "msg-1"
      var searchQuery: String = ""

      let folders: [FolderItem] = [
        FolderItem(id: "inbox", title: "Inbox", symbolName: "envelope"),
        FolderItem(id: "starred", title: "Starred", symbolName: "star"),
        FolderItem(id: "archive", title: "Archive", symbolName: "archivebox"),
      ]

      var messages: [MessageItem] = [
        MessageItem(
          id: "msg-1",
          folderID: "inbox",
          sender: "Serena Team",
          subject: "Welcome to \(name)",
          body: "Explore this 3-pane starter with NavigationSplitView, search, and selection.",
          isStarred: true
        ),
        MessageItem(
          id: "msg-2",
          folderID: "inbox",
          sender: "Build Bot",
          subject: "Swift \(SerenaCLIInfo.minimumSwiftVersion) strict safety green",
          body: "All targets compiled cleanly under .strictMemorySafety() and warnings-as-errors.",
          isStarred: false
        ),
        MessageItem(
          id: "msg-3",
          folderID: "archive",
          sender: "Design Systems",
          subject: "Tokenized palette ready",
          body: "Use theme tokens for consistent colors and corner radii across views.",
          isStarred: false
        ),
      ]

      var filteredMessages: [MessageItem] {
        let query = searchQuery.lowercased()
        return messages.filter { item in
          let matchesFolder =
            selectedFolderID == "starred"
            ? item.isStarred
            : (selectedFolderID == nil || item.folderID == selectedFolderID)
          let matchesQuery =
            query.isEmpty
            || item.subject.lowercased().contains(query)
            || item.sender.lowercased().contains(query)
          return matchesFolder && matchesQuery
        }
      }

      var selectedMessage: MessageItem? {
        filteredMessages.first { $0.id == selectedMessageID } ?? filteredMessages.first
      }

      func toggleStarForSelected() {
        guard let targetID = selectedMessage?.id,
          let index = messages.firstIndex(where: { $0.id == targetID })
        else { return }
        messages[index].isStarred.toggle()
      }
    }
    """ + "\n"
  }

  private static func renderThreePaneSplitSection(name: String) -> String {
    """
    struct ThreePaneView: View {
      @Environment(\\.theme) private var theme
      @State private var model = ThreePaneModel()

      var body: some View {
        NavigationStack {
          NavigationSplitView(columnVisibility: $model.columnVisibility, showsHeaderBar: false) {
            List(
              model.folders,
              selection: $model.selectedFolderID,
              estimatedRowHeight: 36,
              spacing: 4
            ) { folder in
              HStack(alignment: .center, spacing: theme.spacing.sm) {
                Image(systemName: folder.symbolName, size: 15)
                  .foregroundStyle(theme.palette.accent)
                Text(folder.title)
                  .foregroundStyle(.primary)
              }
              .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
              .id("folder-row-\\(folder.id)")
            }
            .listStyle(.sidebar)
            .padding(theme.spacing.sm)
            .background(theme.palette.surfaceSubtle)
            .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 260)
            .id("folder-list")
          } content: {
            List(
              model.filteredMessages,
              selection: $model.selectedMessageID,
              estimatedRowHeight: 58,
              spacing: 6
            ) { message in
              VStack(alignment: .leading, spacing: 2) {
                Text(message.subject)
                  .font(theme.typography.body)
                  .foregroundStyle(.primary)
                Text(message.sender)
                  .font(theme.typography.caption)
                  .foregroundStyle(.secondary)
              }
              .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
              .id("message-row-\\(message.id)")
            }
            .padding(theme.spacing.sm)
            .background(theme.palette.surface)
            .navigationSplitViewColumnWidth(min: 250, ideal: 310, max: 420)
            .id("message-list")
          } detail: {
            detailPane()
          }
          .searchable(text: $model.searchQuery, prompt: "Search messages")
          .flexGrow(1)
          .id("three-pane-split")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.palette.canvas)
        .id("three-pane-root")
        .accessibilityLabel("\(name)")
      }
    """
  }

  private static func renderThreePaneDetailSection() -> String {
    """

      @AppActor
      private func detailPane() -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.md) {
          if let message = model.selectedMessage {
            HStack(alignment: .center, spacing: theme.spacing.sm) {
              Text(message.subject)
                .font(theme.typography.headline)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
                .id("detail-subject")
              Spacer()
              Text(message.sender)
                .font(theme.typography.caption)
                .foregroundStyle(theme.palette.accent)
                .padding(horizontal: 8, vertical: 2)
                .background(theme.palette.accentSubtle)
                .cornerRadius(theme.radii.pill)
              Button(message.isStarred ? "Unstar" : "Star") { model.toggleStarForSelected() }
                .buttonStyle(.bordered)
                .id("toggle-star-button")
            }
            Divider()
            Text(message.body)
              .font(theme.typography.body)
              .foregroundStyle(.primary)
              .id("detail-body")
          } else {
            Text("No message selected")
              .foregroundStyle(.secondary)
              .id("detail-empty")
          }
          Spacer()
        }
        .padding(theme.spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.palette.canvas)
        .id("detail-pane")
      }
    }
    """ + "\n"
  }
}
