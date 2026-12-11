import Serena
import SerenaAppTooling

@main
struct SerenaMailApp: ToolingApp {
  static let executableName = "serena-mail"
  static let abstract = "Three-pane mail for the Fieldwork architecture studio."

  var body: some Scene {
    Window("Serena Mail", id: "main", width: 1280, height: 800) {
      MailView(model: MailModel.preset(for: "inbox-light"))
    }
    .windowStyle(.hiddenTitleBar)
    .windowToolbarStyle(.unified)
    .windowMinSize(width: 960, height: 600)
    .preferredColorScheme(.light)
    .environment(\.fontResolutionPolicy, .synchronous)

    WindowGroup("Compose Message", id: "composer", for: ComposeDraft.self) { draft in
      MailComposerWindowView(draft: draft)
    }
    .windowAutoOpen(false)
    .defaultSize(width: 560, height: 480)
    .windowStyle(.hiddenTitleBar)
    .windowToolbarStyle(.unified)
    .preferredColorScheme(.light)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "inbox-dark",
      description:
        "Fieldwork inbox and the Orchard House correspondence in dark mode"
    ) {
      MailView(model: MailModel.preset(for: "inbox-dark"))
    }
    .defaultSize(width: 1280, height: 800)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "inbox-light",
      description: "Fieldwork inbox and the Orchard House correspondence in light mode"
    ) {
      MailView(model: MailModel.preset(for: "inbox-light"))
    }
    .defaultSize(width: 1280, height: 800)
    .preferredColorScheme(.light)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "composer-sheet",
      description: "Inbox with interactive modal Compose Message sheet open"
    ) {
      MailView(model: MailModel.preset(for: "composer-sheet"))
    }
    .defaultSize(width: 1280, height: 800)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)
  }

  func formatSummary(for result: AppRunResult) -> String? {
    let sceneLabel = result.sceneName ?? "default"
    var lines = ["serena-mail completed (scene: \(sceneLabel))"]
    if !result.writtenFiles.isEmpty {
      lines.append("artifacts: \(result.writtenFiles.joined(separator: ", "))")
    }
    return lines.joined(separator: "\n")
  }
}
