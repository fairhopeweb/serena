import Serena
import SerenaAppTooling

@main
struct SerenaLauncherApp: ToolingApp {
  static let executableName = "serena-launcher"
  static let abstract = "Raycast-class floating command palette launcher built with Serena."

  var body: some Scene {
    #if os(macOS)
      OverlayPanel(
        "Serena Launcher",
        id: "launcher",
        width: 680,
        height: 492,
        overlaySpec: .commandPalette,
        contentSizing: .fitHeight,
        initiallyVisible: false,
        transparent: true
      ) {
        LauncherView(model: LauncherModel.preset(for: "live-panel"))
      }
      .behindWindowMaterial(.hudWindow, cornerRadius: 16)
      .windowMinSize(width: 680, height: 120)
      .preferredColorScheme(.dark)
      .environment(\.fontResolutionPolicy, .synchronous)

      MenuBarExtra(
        "Launcher",
        id: "launcher-tray",
        systemImage: "magnifyingglass",
        tooltip: "Serena Launcher (⌘Space)",
        menuItems: [
          .init(id: "open", title: "Open Launcher (⌘Space)"),
          .separator(id: "sep-main"),
          .init(id: "quit", title: "Quit"),
        ],
        panelID: "launcher"
      )
      .daemonMode(true)
    #else
      Window("Serena Launcher", id: "launcher", width: 680, height: 640) {
        LauncherView(model: LauncherModel.preset(for: "live-panel"))
      }
      .windowMinSize(width: 680, height: 640)
      .preferredColorScheme(.dark)
      .environment(\.fontResolutionPolicy, .synchronous)
    #endif

    NamedScene(
      "palette-dark",
      description:
        "Raycast-class dark desktop backdrop with floating Liquid Glass command palette, "
        + "calculator banner, and springy selection pill"
    ) {
      LauncherShowcaseBackdropView(model: LauncherModel.preset(for: "palette-dark"), isDark: true)
    }
    .defaultSize(width: 1080, height: 700)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "palette-light",
      description: "Raycast-class light desktop backdrop with translucent Liquid Glass palette"
    ) {
      LauncherShowcaseBackdropView(model: LauncherModel.preset(for: "palette-light"), isDark: false)
    }
    .defaultSize(width: 1080, height: 700)
    .preferredColorScheme(.light)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "palette-actions",
      description:
        "Floating command palette with Raycast Actions popover and NavigationStack drill-down open"
    ) {
      LauncherShowcaseBackdropView(
        model: LauncherModel.preset(for: "palette-actions"),
        isDark: true
      )
    }
    .defaultSize(width: 1080, height: 700)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)
  }

  func formatSummary(for result: AppRunResult) -> String? {
    let sceneLabel = result.sceneName ?? "default"
    var lines = ["serena-launcher completed (scene: \(sceneLabel))"]
    if !result.writtenFiles.isEmpty {
      lines.append("artifacts: \(result.writtenFiles.joined(separator: ", "))")
    }
    return lines.joined(separator: "\n")
  }
}
