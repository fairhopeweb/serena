import Serena
import SerenaAppTooling
import SerenaInspector

@main
struct SerenaMailApp: ToolingApp {
  static let executableName = "serena-mail"
  static let abstract = "Mimestream-grade 3-pane macOS Mail reference app built with Serena."

  var body: some Scene {
    Window("Serena Mail", id: "main", width: 1280, height: 800) {
      MailView(model: MailModel.preset(for: "inbox-dark"))
    }
    .windowStyle(.hiddenTitleBar)
    .windowToolbarStyle(.unified)
    .windowMinSize(width: 960, height: 600)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)

    WindowGroup("Compose Message", id: "composer", for: ComposeDraft.self) { draft in
      MailComposerWindowView(draft: draft)
    }
    .windowAutoOpen(false)
    .defaultSize(width: 560, height: 480)
    .windowStyle(.hiddenTitleBar)
    .windowToolbarStyle(.unified)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "inbox-dark",
      description:
        "3-pane Mimestream-grade dark inbox with search tokens, rich thread, and inline links"
    ) {
      MailView(model: MailModel.preset(for: "inbox-dark"))
    }
    .defaultSize(width: 1280, height: 800)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "inbox-light",
      description: "3-pane Mimestream-grade light inbox with clean macOS surface hierarchy"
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
