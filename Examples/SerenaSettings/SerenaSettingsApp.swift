import Serena
import SerenaAppTooling
import SerenaInspector

@main
struct SerenaSettingsApp: ToolingApp {
  static let executableName = "serena-settings"
  static let abstract = "macOS System Settings reference app built with Serena."

  var body: some Scene {
    Window("System Settings", id: "main", width: 980, height: 720) {
      SettingsView(model: SettingsModel.preset(for: "appearance-light"))
    }
    .windowStyle(.hiddenTitleBar)
    .windowToolbarStyle(.unified)
    .windowMinSize(width: 780, height: 560)
    .preferredColorScheme(.light)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "appearance-light",
      description:
        "macOS System Settings Appearance pane in Light mode with visual mode cards and swatches"
    ) {
      SettingsView(model: SettingsModel.preset(for: "appearance-light"))
    }
    .defaultSize(width: 980, height: 720)
    .preferredColorScheme(.light)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "appearance-dark",
      description: "macOS System Settings Appearance pane in Dark mode"
    ) {
      SettingsView(model: SettingsModel.preset(for: "appearance-dark"))
    }
    .defaultSize(width: 980, height: 720)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "sound",
      description:
        "macOS System Settings Sound pane with alert volume slider, device pickers, and toggles"
    ) {
      SettingsView(model: SettingsModel.preset(for: "sound"))
    }
    .defaultSize(width: 980, height: 720)
    .preferredColorScheme(.light)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "displays",
      description:
        "macOS System Settings Displays pane with True Tone, brightness, and Advanced options"
    ) {
      SettingsView(model: SettingsModel.preset(for: "displays"))
    }
    .defaultSize(width: 980, height: 720)
    .preferredColorScheme(.light)
    .environment(\.fontResolutionPolicy, .synchronous)
  }

  func formatSummary(for result: AppRunResult) -> String? {
    let sceneLabel = result.sceneName ?? "default"
    var lines = ["serena-settings completed (scene: \(sceneLabel))"]
    if !result.writtenFiles.isEmpty {
      lines.append("artifacts: \(result.writtenFiles.joined(separator: ", "))")
    }
    return lines.joined(separator: "\n")
  }
}
