extension ProjectScaffolder {
  internal static func renderPackageManifest(_ options: InitOptions) -> String {
    let dependencyLine: String
    let packageIdentity: String
    if let localPath = options.serenaPath {
      let escapedPath = Self.escapeSwiftStringLiteral(localPath)
      dependencyLine = ".package(path: \"\(escapedPath)\")"
      let rawIdentity = PackageFileSystem.lastPathComponent(of: localPath)
      let sanitized = Self.sanitizePackageIdentity(rawIdentity)
      packageIdentity = Self.escapeSwiftStringLiteral(sanitized)
    } else if let version = options.serenaVersion {
      let url = Self.defaultSerenaRepositoryURL
      dependencyLine = ".package(url: \"\(url)\", from: \"\(version)\")"
      packageIdentity = "serena"
    } else {
      let url = Self.defaultSerenaRepositoryURL
      let branch = Self.defaultSerenaBranch
      dependencyLine = ".package(url: \"\(url)\", branch: \"\(branch)\")"
      packageIdentity = "serena"
    }

    let execDeps: String
    if options.slim {
      execDeps = """
                .product(name: "Serena", package: "\(packageIdentity)")
        """
    } else {
      execDeps = """
                .product(name: "Serena", package: "\(packageIdentity)"),
                .product(name: "SerenaAppTooling", package: "\(packageIdentity)"),
        """
    }

    return """
      // swift-tools-version: 6.4

      import PackageDescription

      let strictSwiftSettings: [SwiftSetting] = [
        .treatAllWarnings(as: .error),
        .strictMemorySafety(),
      ]

      let package = Package(
        name: "\(options.name)",
        platforms: [
          .macOS("27.0"),
          .iOS("27.0"),
        ],
        dependencies: [
          \(dependencyLine)
        ],
        targets: [
          .executableTarget(
            name: "\(options.name)",
            dependencies: [
      \(execDeps)
            ],
            swiftSettings: strictSwiftSettings
          ),
          .testTarget(
            name: "\(options.name)Tests",
            dependencies: [
              .target(name: "\(options.name)"),
              .product(name: "Serena", package: "\(packageIdentity)"),
              .product(name: "SerenaRender", package: "\(packageIdentity)"),
              .product(name: "SerenaTesting", package: "\(packageIdentity)"),
            ],
            swiftSettings: strictSwiftSettings
          ),
        ]
      )
      """ + "\n"
  }

  internal static func renderAppSource(_ options: InitOptions) -> String {
    switch options.template {
    case .counter:
      return Self.renderCounterTemplate(options)
    case .workspace:
      return Self.renderWorkspaceTemplate(options)
    case .settings:
      return Self.renderSettingsTemplate(options)
    case .threePane:
      return Self.renderThreePaneTemplate(options)
    case .spotlightHUD:
      return Self.renderSpotlightHUDTemplate(options)
    }
  }

  private static func renderCounterTemplate(_ options: InitOptions) -> String {
    let imports = Self.renderAppImports(slim: options.slim)
    let entry = Self.renderWindowEntrypoint(
      options: options,
      abstract: "Interactive Serena counter application.",
      width: 800,
      height: 600,
      rootView: "CounterView()"
    )
    return imports + "\n" + Self.renderCounterModelAndView(name: options.name) + "\n" + entry
  }

  private static func renderCounterModelAndView(name: String) -> String {
    """
    @AppActor
    @Observable
    final class CounterModel {
      var count: Int = 0
      var stepSize: Double = 1.0
      var useDarkTheme: Bool = false

      func increment() { count += Int(stepSize) }
      func decrement() { count -= Int(stepSize) }
      func reset() { count = 0 }
    }

    struct CounterView: View {
      @Environment(\\.theme) var theme
      @State private var model = CounterModel()

      var body: some View {
        let activeTheme: Theme = model.useDarkTheme ? .dark : theme

        VStack(alignment: .center, spacing: activeTheme.spacing.lg) {
          HStack(alignment: .center, spacing: activeTheme.spacing.sm) {
            Image(systemName: model.useDarkTheme ? "moon.stars" : "sun.max", size: 22)
              .foregroundStyle(activeTheme.palette.accent)
            Text("\(name)")
              .font(activeTheme.typography.headline)
              .foregroundStyle(.primary)
              .accessibilityAddTraits(.isHeader)
              .id("app-title")
          }
          Text("Count: \\(model.count)")
            .font(activeTheme.typography.title)
            .foregroundStyle(activeTheme.palette.accent)
            .id("counter-value")
          ProgressView(value: min(Double(max(model.count, 0)), 10.0), total: 10.0)
            .frame(width: 240)
            .id("counter-progress")
          Slider(value: $model.stepSize, in: 1...5, step: 1) {
            Text("Step: \\(Int(model.stepSize))")
          }
          .frame(width: 240)
          .id("step-slider")
          Toggle("Dark Mode", isOn: $model.useDarkTheme)
            .id("theme-toggle")
          HStack(alignment: .center, spacing: activeTheme.spacing.sm) {
            Button("Decrement") { model.decrement() }
              .buttonStyle(.bordered)
              .id("decrement-button")
            Button("Reset") { model.reset() }
              .buttonStyle(.bordered)
              .id("reset-button")
            Button("Increment") { model.increment() }
              .buttonStyle(.borderedProminent)
              .id("increment-button")
          }
        }
        .padding(activeTheme.spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .preferredTheme(activeTheme)
        .id("counter-root")
        .accessibilityLabel("\(name)")
      }
    }
    """ + "\n"
  }

  private static func renderWorkspaceTemplate(_ options: InitOptions) -> String {
    let imports = Self.renderAppImports(slim: options.slim)
    let entry = Self.renderWindowEntrypoint(
      options: options,
      abstract: "Serena split-pane developer workspace.",
      width: 1280,
      height: 800,
      rootView: "WorkspaceView()"
    )
    return imports + "\n" + Self.renderWorkspaceModelSection(name: options.name) + "\n"
      + Self.renderWorkspaceViewSection(name: options.name) + "\n" + entry
  }

  private static func renderWorkspaceModelSection(name: String) -> String {
    """
    struct WorkspaceFile: Identifiable, Sendable, Equatable {
      let name: String
      let tag: String
      let source: String

      var id: String { name }
    }

    @AppActor
    @Observable
    final class WorkspaceModel {
      var activeTabID: String = "editor"
      var selectedFileID: String? = "App.swift"
      var useDarkTheme: Bool = true

      let tabs: [(id: String, title: String)] = [
        ("editor", "Editor"),
        ("tokens", "Tokens"),
      ]

      let files: [WorkspaceFile] = [
        WorkspaceFile(
          name: "App.swift",
          tag: "Swift",
          source: "import Serena\\n\\nstruct ContentView: View {\\n"
            + "  var body: some View { Text(\\"\(name)\\") }\\n}"
        ),
        WorkspaceFile(
          name: "tokens.json",
          tag: "Tokens",
          source: "{\\n  \\"colorScheme\\": \\"dark\\",\\n"
            + "  \\"palette\\": { \\"accent\\": \\"#38bdf8\\" }\\n}"
        ),
        WorkspaceFile(
          name: "Package.swift",
          tag: "Manifest",
          source: "// swift-tools-version: 6.4\\nimport PackageDescription"
        ),
      ]

      var selectedFile: WorkspaceFile {
        files.first { $0.id == selectedFileID } ?? files[0]
      }

      func toggleTheme() { useDarkTheme.toggle() }
    }
    """ + "\n"
  }

  private static func renderWorkspaceViewSection(name: String) -> String {
    Self.renderWorkspaceHeaderSection(name: name) + "\n"
      + Self.renderWorkspaceSplitSection(name: name)
  }

  private static func renderWorkspaceHeaderSection(name: String) -> String {
    """
    struct WorkspaceView: View {
      @State private var model = WorkspaceModel()

      var body: some View {
        let theme: Theme = model.useDarkTheme ? .dark : .light
        let file = model.selectedFile

        VStack(alignment: .leading, spacing: 0) {
          HStack(alignment: .center, spacing: theme.spacing.sm) {
            Image(systemName: "chevron.left.forwardslash.chevron.right", size: 16)
              .foregroundStyle(theme.palette.accent)
            Text("\(name)")
              .font(theme.typography.title)
              .foregroundStyle(.primary)
              .accessibilityAddTraits(.isHeader)
              .id("workspace-title")
            Text(file.tag)
              .font(theme.typography.caption)
              .fontWeight(.semiBold)
              .foregroundStyle(theme.palette.accent)
              .padding(horizontal: 8, vertical: 2)
              .background(theme.palette.accentSubtle)
              .cornerRadius(theme.radii.pill)
              .id("workspace-file-badge")
            HStack(alignment: .center, spacing: 4) {
              ForEach(model.tabs, id: \\.id) { tab in
                let isSelected = model.activeTabID == tab.id
                Button(tab.title) { model.activeTabID = tab.id }
                  .padding(horizontal: 10, vertical: 4)
                  .background(isSelected ? theme.palette.accent : theme.palette.surfaceSubtle)
                  .foregroundStyle(
                    isSelected ? theme.palette.foregroundOnAccent : theme.palette.foreground
                  )
                  .cornerRadius(theme.radii.sm)
                  .id("workspace-tabs.\\(tab.id)")
              }
            }
            .id("workspace-tabs")
            Spacer()
            Button(model.useDarkTheme ? "Light Theme" : "Dark Theme") { model.toggleTheme() }
              .buttonStyle(.bordered)
              .id("theme-toggle-button")
          }
          .fillCrossAxis()
          .padding(horizontal: theme.spacing.md, vertical: theme.spacing.sm)
          .background(theme.palette.surface)
          Divider()
    """
  }

  private static func renderWorkspaceSplitSection(name: String) -> String {
    """
          NavigationSplitView(sidebarWidth: 260, showsHeaderBar: false) {
            VStack(alignment: .leading, spacing: theme.spacing.sm) {
              Text("Files")
                .font(theme.typography.caption)
                .foregroundStyle(.secondary)
                .id("files-heading")
              List(
                model.files,
                selection: $model.selectedFileID,
                estimatedRowHeight: 36,
                spacing: 4
              ) { item in
                HStack(alignment: .center, spacing: theme.spacing.xs) {
                  Image(systemName: "doc.text", size: 14)
                    .foregroundStyle(theme.palette.foregroundMuted)
                  Text(item.name)
                    .foregroundStyle(.primary)
                }
                .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
                .id("file-row-\\(item.id)")
              }
              .fillCrossAxis()
              .flexGrow(1)
              .id("file-list")
            }
            .padding(theme.spacing.md)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.palette.surfaceSubtle)
          } detail: {
            VStack(alignment: .leading, spacing: theme.spacing.sm) {
              Text(model.activeTabID == "editor" ? file.name : "Theme Tokens")
                .font(theme.typography.headline)
                .foregroundStyle(.primary)
              Text(
                model.activeTabID == "editor"
                  ? "Live Serena monospace source preview"
                  : "Active semantic palette"
              )
              .font(theme.typography.caption)
              .foregroundStyle(.secondary)
              Text(model.activeTabID == "editor" ? file.source : model.files[1].source)
                .font(theme.typography.mono)
                .foregroundStyle(theme.palette.foreground)
                .padding(theme.spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.palette.surfaceSubtle)
                .border(theme.palette.border, width: 1)
                .cornerRadius(theme.radii.md)
                .id("workspace-source-preview")
            }
            .padding(theme.spacing.md)
            .background(theme.palette.surface)
            .border(theme.palette.border, width: 1)
            .cornerRadius(theme.radii.md)
            .padding(theme.spacing.md)
            .id("workspace-preview-card")
          }
          .fillCrossAxis()
          .flexGrow(1)
          .id("workspace-main-split")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.palette.canvas)
        .id("workspace-root")
        .accessibilityLabel("\(name)")
        .preferredTheme(theme)
      }
    }
    """ + "\n"
  }
}

extension ProjectScaffolder {
  internal static func sanitizePackageIdentity(_ raw: String) -> String {
    var cleaned = ""
    cleaned.reserveCapacity(raw.utf8.count)
    for scalar in raw.unicodeScalars {
      if scalar == "\"" || scalar == "\\" || scalar.value < 0x20 || scalar.value == 0x7F
        || scalar.value == 0x2028 || scalar.value == 0x2029
      {
        continue
      }
      cleaned.unicodeScalars.append(scalar)
    }
    if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
      return "serena"
    }
    return cleaned
  }

  internal static func escapeSwiftStringLiteral(_ raw: String) -> String {
    var out = ""
    out.reserveCapacity(raw.utf8.count)
    for scalar in raw.unicodeScalars {
      switch scalar.value {
      case 0x5C:
        out += "\\\\"
      case 0x22:
        out += "\\\""
      case 0x0A:
        out += "\\n"
      case 0x0D:
        out += "\\r"
      case 0x09:
        out += "\\t"
      case 0x00:
        out += "\\0"
      case 0x2028:
        out += "\\u{2028}"
      case 0x2029:
        out += "\\u{2029}"
      default:
        if scalar.value < 0x20 || scalar.value == 0x7F
          || (scalar.value >= 0x80 && scalar.value <= 0x9F)
        {
          out += "\\u{\(String(scalar.value, radix: 16))}"
        } else {
          out.unicodeScalars.append(scalar)
        }
      }
    }
    return out
  }
}
