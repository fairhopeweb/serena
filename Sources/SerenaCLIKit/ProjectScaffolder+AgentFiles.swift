extension ProjectScaffolder {
  internal static func renderAppManifest(_ options: InitOptions) -> String {
    let bundleID = "com.example.\(options.name.lowercased())"
    let category: String
    let desktopCategory: String
    let isDaemon = options.template == .spotlightHUD
    switch options.template {
    case .workspace:
      category = "public.app-category.developer-tools"
      desktopCategory = "Development"
    case .spotlightHUD:
      category = "public.app-category.utilities"
      desktopCategory = "Utility"
    case .counter, .settings, .threePane:
      category = "public.app-category.productivity"
      desktopCategory = "Utility"
    }

    return """
      {
        "name": "\(options.name)",
        "product": "\(options.name)",
        "displayName": "\(options.name)",
        "bundleId": "\(bundleID)",
        "version": "0.1.0",
        "build": "1",
        "minimumOSVersion": "27.0",
        "category": "\(category)",
        "lsUIElement": \(isDaemon ? "true" : "false"),
        "desktopCategories": [
          "\(desktopCategory)"
        ],
        "startupWMClass": "\(options.name)",
        "guiSubsystem": true
      }
      """ + "\n"
  }

  internal static func renderMCPConfig() -> String {
    """
    {
      "mcpServers": {
        "serena": {
          "command": "serena",
          "args": ["mcp"]
        }
      }
    }
    """ + "\n"
  }

  internal static func renderSwiftFormat() -> String {
    """
    {
      "version": 1,
      "indentation": {
        "spaces": 2
      },
      "lineLength": 100,
      "maximumBlankLines": 1,
      "respectsExistingLineBreaks": true,
      "multiElementCollectionTrailingCommas": true,
      "multilineTrailingCommaBehavior": "keptAsWritten",
      "orderedImports": {
        "includeConditionalImports": false,
        "shouldGroupImports": true
      },
      "rules": {
        "AlwaysUseLiteralForEmptyCollectionInit": true,
        "AlwaysUseLowerCamelCase": true,
        "DoNotUseSemicolons": true,
        "NeverForceUnwrap": true,
        "NeverUseForceTry": true,
        "NoBlockComments": true,
        "OneCasePerLine": true,
        "OneVariableDeclarationPerLine": true,
        "OrderedImports": true,
        "UseExplicitNilCheckInConditions": true,
        "UseShorthandTypeNames": true
      }
    }
    """ + "\n"
  }

  internal static func renderAgentsGuide(_ options: InitOptions) -> String {
    let appModeNote =
      options.slim
      ? "Slim `App` (`Serena` only); `Tests/` links `SerenaTesting` for `HeadlessSession`."
      : "`ToolingApp` (`Serena` + `SerenaAppTooling`) with `--snap`, `--tree`, and `serena dev`."

    return """
      # \(options.name) — Agent Guidelines

      Template: `\(options.template.rawValue)` · Mode: \(appModeNote)

      ## Commands

      - Build: `swift build`
      - Test (`HeadlessSession` + PNG + `PixelDiff` + a11y): `swift test`
      - Format lint: `swift format lint --strict --recursive Sources Tests Package.swift`
      - Run app: `swift run`
      - Live dev loop (hot `tokens.json` + `.serena/dev-session.json`): `serena dev`
      - Stdio MCP v2 bridge (auto-configured in `.mcp.json`): `serena mcp`
      - Package release bundle (reads `serena.json`): `serena package --dry-run` / `serena package`

      ## Serena Invariants

      - Swift 6.4+ with `.strictMemorySafety()` and `.treatAllWarnings(as: .error)`.
      - Zero legacy Apple UI imports (`AppKit`, `UIKit`, `CoreGraphics`, `CoreText`,
        `CoreAnimation`, `QuartzCore`, `Combine`, `SwiftUI`, `Dispatch`, `ObjectiveC`,
        or bare unguarded `Foundation`).
      - Isolate `@Observable` models and view helpers to `@AppActor` (never `@MainActor`).
      - Add stable `.id("kebab-case-id")` and `.accessibilityLabel(...)` to interactive controls.
      - Write tests with `Swift Testing` (`import Testing`, `@Suite`, `@Test`, `#expect`) only.

      ## Visual & Accessibility Verification Loop

      1. Run `swift test` to verify `HeadlessSession` rendering, `PixelDiff`, and semantic IDs.
      2. Start `serena dev` and use MCP v2 tools via `.mcp.json`:
         - `serena_ping`, `serena_dev_status`, `serena_dev_logs`
         - `serena_capture_png`, `serena_layout_overlay`, `serena_a11y_audit`, `serena_tree_dump`
         - `serena_action_invoke`, `serena_input_dispatch`, `serena_pixel_diff`
         - `serena_tokens_patch`, `serena_theme_set`, `serena_window_resize`
      """ + "\n"
  }

  internal static func renderStarterTests(_ options: InitOptions) -> String {
    let spec = Self.starterTestSpec(for: options.template)
    return """
      import Serena
      import SerenaTesting
      import Testing

      @testable import \(options.name)

      @Suite("\(options.name) Headless Visual & Accessibility Suite")
      struct \(options.name)Tests {
        @Test("Mounts, captures valid PNG, updates pixels on interaction, and exposes a11y hooks")
        @AppActor
        func rendersInteractsAndExposesSemanticTree() async throws {
          let session = try await HeadlessSession(
            width: \(spec.width),
            height: \(spec.height),
            theme: \(spec.theme),
            reducedMotion: true
          ) {
            \(spec.rootView)
          }
          _ = try await session.settle()

          let png = try await session.snapPNG()
          #expect(png.count > 64)
          #expect(Array(png.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

          let before = try await session.framebuffer()
          let treeBefore = try await session.treeJSON(includeProvenance: true, includeBounds: true)
          #expect(treeBefore.contains("\\"\(spec.rootID)\\""))
          #expect(treeBefore.contains("\\"\(spec.actionID)\\""))

          let invoked = try await session.press(id: "\(spec.actionID)")
          #expect(invoked)
          _ = try await session.settle()

          let after = try await session.framebuffer()
          let diff = PixelDiff.compare(before, after)
          #expect(diff.mismatchedPixels > 0)

          let treeAfter = try await session.treeJSON(includeProvenance: false, includeBounds: true)
          #expect(treeAfter.contains("\(spec.expectedAfterText)"))
        }
      }
      """ + "\n"
  }

  private static func starterTestSpec(
    for template: InitTemplate
  ) -> (
    width: Int,
    height: Int,
    theme: String,
    rootView: String,
    rootID: String,
    actionID: String,
    expectedAfterText: String
  ) {
    switch template {
    case .counter:
      return (800, 600, ".light", "CounterView()", "counter-root", "increment-button", "Count: 1")
    case .workspace:
      return (
        1024, 680, ".dark", "WorkspaceView()", "workspace-root", "theme-toggle-button",
        "Dark Theme"
      )
    case .settings:
      return (
        960, 680, ".light", "SettingsView()", "settings-root", "settings-dark-toggle",
        "Dark Appearance"
      )
    case .threePane:
      return (
        1200, 760, ".light", "ThreePaneView()", "three-pane-root", "toggle-star-button", "Star"
      )
    case .spotlightHUD:
      return (
        640, 420, ".dark", "SpotlightHUDView()", "spotlight-root", "command-run-tests",
        "Ran: Run Swift Tests"
      )
    }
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
    .serena/
    .serena-dist/
    .swiftpm/
    dist/
    .DS_Store
    *.sock
    """ + "\n"
  }

  internal static func renderReadme(_ options: InitOptions) -> String {
    """
    # \(options.name)

    A cross-platform GPU-rendered Serena desktop app (`\(options.template.rawValue)`) in Swift 6.4+.

    ## Run & Test

    ```zsh
    swift run
    swift test
    ```

    ## Live Development & MCP Inspection

    Start hot-reload development watching `Sources/` and `tokens.json` with
    `.serena/dev-session.json` auto-discovery for `.mcp.json` (`serena mcp`):

    ```zsh
    serena dev
    # Or via SwiftPM command plugin (interactive: `swift package serena dev`):
    swift package --allow-writing-to-package-directory serena dev
    ```

    ## Package Standalone App

    Configure bundle metadata in `serena.json`, then package:

    ```zsh
    serena package
    # Or via SwiftPM command plugin (interactive: `swift package serena`):
    swift package --allow-writing-to-package-directory serena
    ```
    """ + "\n"
  }
}
