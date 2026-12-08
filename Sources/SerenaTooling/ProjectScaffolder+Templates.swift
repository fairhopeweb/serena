extension ProjectScaffolder {
  internal static func renderPackageManifest(_ options: InitOptions) -> String {
    let dependencyLine: String
    let packageIdentity: String
    if let localPath = options.serenaPath {
      let escapedPath = Self.escapeSwiftStringLiteral(localPath)
      dependencyLine = ".package(path: \"\(escapedPath)\"),"
      let rawIdentity = PackageFileSystem.lastPathComponent(of: localPath)
      let sanitized = Self.sanitizePackageIdentity(rawIdentity)
      packageIdentity = Self.escapeSwiftStringLiteral(sanitized)
    } else {
      dependencyLine =
        ".package(url: \"\(Self.defaultSerenaRepositoryURL)\", from: \"\(options.serenaVersion)\"),"
      packageIdentity = "serena"
    }

    return """
      // swift-tools-version: 6.4

      import PackageDescription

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
              .product(name: "Serena", package: "\(packageIdentity)"),
              .product(name: "SerenaTooling", package: "\(packageIdentity)"),
            ]
          ),
        ]
      )
      """ + "\n"
  }

  internal static func renderAppSource(_ options: InitOptions) -> String {
    switch options.template {
    case .counter:
      return Self.renderCounterTemplate(name: options.name)
    case .workspace:
      return Self.renderWorkspaceModelSection(name: options.name) + "\n"
        + Self.renderWorkspaceViewSection(name: options.name) + "\n"
        + Self.renderWorkspaceEntrypointSection(name: options.name)
    }
  }

  private static func renderCounterTemplate(name: String) -> String {
    """
    import Observation
    import Serena
    import SerenaTooling

    @AppActor
    @Observable
    final class CounterModel {
      var count: Int = 0

      func increment() { count += 1 }
      func decrement() { count -= 1 }
      func reset() { count = 0 }
    }

    struct CounterView: View {
      @Environment(\\.theme) var theme
      let model: CounterModel

      var body: some View {
        VStack(alignment: .center, spacing: theme.spacing.lg) {
          Text("\(name)")
            .font(theme.typography.headline)
            .foregroundStyle(theme.palette.foreground)
            .accessibilityAddTraits(.isHeader)
            .id("app-title")
          Text("Count: \\(model.count)")
            .font(theme.typography.title)
            .foregroundStyle(theme.palette.accent)
            .id("counter-value")
          HStack(alignment: .center, spacing: theme.spacing.sm) {
            Button("Decrement") { model.decrement() }
              .background(theme.palette.surfaceInteractive)
              .foregroundStyle(theme.palette.foreground)
              .cornerRadius(theme.radii.sm)
              .id("decrement-button")
            Button("Reset") { model.reset() }
              .background(theme.palette.surfaceSubtle)
              .foregroundStyle(theme.palette.foregroundMuted)
              .cornerRadius(theme.radii.sm)
              .id("reset-button")
            Button("Increment") { model.increment() }
              .background(theme.palette.accent)
              .foregroundStyle(theme.palette.foregroundOnAccent)
              .cornerRadius(theme.radii.sm)
              .id("increment-button")
          }
        }
        .frame(width: .percent(1.0), height: .percent(1.0))
        .padding(theme.spacing.xl)
        .background(theme.palette.canvas)
        .id("counter-root")
        .accessibilityLabel("\(name)")
      }
    }

    @main
    struct \(name)App: ToolingApp {
      static let executableName = "\(name)"
      static let abstract = "Interactive Serena counter application."

      var body: some Scene {
        Window("\(name)", width: 800, height: 600) {
          CounterView(model: CounterModel())
        }
      }
    }
    """ + "\n"
  }

  private static func renderWorkspaceModelSection(name: String) -> String {
    """
    import Observation
    import Serena
    import SerenaTooling

    struct WorkspaceFile: Sendable, Equatable {
      let name: String
      let tag: String
      let source: String
    }

    @AppActor
    @Observable
    final class WorkspaceModel {
      var selectedIndex: Int = 0
      var splitRatio: Float = 0.30
      var useDarkTheme: Bool = true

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
        files[min(max(selectedIndex, 0), files.count - 1)]
      }

      func toggleTheme() { useDarkTheme.toggle() }
    }
    """ + "\n"
  }

  private static func renderWorkspaceViewSection(name: String) -> String {
    """
    struct WorkspaceView: View {
      let model: WorkspaceModel

      var body: some View {
        let theme: Theme = model.useDarkTheme ? .dark : .light
        let file = model.selectedFile

        VStack(alignment: .leading, spacing: 0) {
          HStack(alignment: .center, spacing: theme.spacing.sm) {
            Text("\(name)")
              .font(theme.typography.title)
              .foregroundStyle(theme.palette.foreground)
              .accessibilityAddTraits(.isHeader)
              .id("workspace-title")
            Badge(file.tag, variant: .accent).id("workspace-file-badge")
            Spacer()
            Button(model.useDarkTheme ? "Light Theme" : "Dark Theme") { model.toggleTheme() }
              .background(theme.palette.surfaceInteractive)
              .foregroundStyle(theme.palette.foreground)
              .cornerRadius(theme.radii.sm)
              .id("theme-toggle-button")
          }
          .alignSelf(.stretch)
          .padding(horizontal: theme.spacing.md, vertical: theme.spacing.sm)
          .background(theme.palette.surface)
          Divider()
          SplitPane(
            orientation: .horizontal,
            ratio: model.splitRatio,
            minRatio: 0.22,
            maxRatio: 0.45,
            keyPrefix: "workspace-split",
            onRatioChange: { next in model.splitRatio = next }
          ) {
            VStack(alignment: .leading, spacing: theme.spacing.sm) {
              Text("Files")
                .font(theme.typography.caption)
                .foregroundStyle(theme.palette.foregroundMuted)
                .id("files-heading")
              List(count: model.files.count, estimatedRowHeight: 36, spacing: 4) { index in
                let item = model.files[index]
                let active = index == model.selectedIndex
                Button(item.name) { model.selectedIndex = index }
                  .background(active ? theme.palette.accentSubtle : theme.palette.surface)
                  .foregroundStyle(active ? theme.palette.accent : theme.palette.foreground)
                  .cornerRadius(theme.radii.sm)
                  .id("file-row-\\(index)")
              }
              .alignSelf(.stretch)
              .flexGrow(1)
              .id("file-list")
            }
            .padding(theme.spacing.md)
            .frame(width: .percent(1.0), height: .percent(1.0))
            .background(theme.palette.surfaceSubtle)
          } second: {
            Card(title: file.name, subtitle: "Live SerenaKit code preview") {
              CodeView(file.source, language: .swift, showLineNumbers: true)
                .id("workspace-code-view")
            }
            .padding(theme.spacing.md)
            .id("workspace-preview-card")
          }
          .alignSelf(.stretch)
          .flexGrow(1)
          .id("workspace-main-split")
        }
        .frame(width: .percent(1.0), height: .percent(1.0))
        .background(theme.palette.canvas)
        .id("workspace-root")
        .accessibilityLabel("\(name)")
        .preferredTheme(theme)
      }
    }
    """ + "\n"
  }

  private static func renderWorkspaceEntrypointSection(name: String) -> String {
    """
    @main
    struct \(name)App: ToolingApp {
      static let executableName = "\(name)"
      static let abstract = "SerenaKit split-pane developer workspace."

      var body: some Scene {
        Window("\(name)", width: 1280, height: 800) {
          WorkspaceView(model: WorkspaceModel())
        }
      }
    }
    """ + "\n"
  }
}

extension ProjectScaffolder {
  internal static func renderStarterTokensJSON() -> String {
    """
    {
      "colorScheme": "dark",
      "palette": {
        "background": "#0f172a",
        "surface": "#1e293b",
        "text": "#f8fafc",
        "accent": "#38bdf8"
      },
      "radii": {
        "sm": 6,
        "md": 10,
        "lg": 14
      },
      "spacing": {
        "sm": 8,
        "md": 14,
        "lg": 20
      }
    }
    """ + "\n"
  }

  internal static func renderGitIgnore() -> String {
    """
    .build/
    .serena-dist/
    .swiftpm/
    *.sock
    """ + "\n"
  }

  internal static func renderReadme(_ options: InitOptions) -> String {
    """
    # \(options.name)

    A cross-platform GPU-rendered Serena desktop application built with Swift 6.4+.

    ## Run

    ```zsh
    swift run
    ```

    ## Live Development Loop

    Start hot-reload development watching `Sources/` and `tokens.json` with a live inspector socket:

    ```zsh
    swift package serena dev
    ```

    Edits to `tokens.json` hot-reload live without restarting the running app. Edits to `.swift`
    files trigger an incremental rebuild and graceful restart.

    ## Package Standalone App

    ```zsh
    swift package serena
    ```
    """ + "\n"
  }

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
