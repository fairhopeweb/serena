import Serena
import SerenaAppTooling

@main
struct SerenaAgentWorkspaceApp: ToolingApp {
  static let executableName = "serena-agent-workspace"

  var body: some Scene {
    Window("Serena Agent Workspace", width: 1280, height: 800) {
      WorkspaceView(model: WorkspaceModel.preset(for: "default"))
    }
    NamedScene(
      "diff-review",
      description:
        "Split diff review highlighting staged Swift patch hunks and verification telemetry"
    ) {
      WorkspaceView(model: WorkspaceModel.preset(for: "diff-review"))
    }
    NamedScene(
      "log-stream",
      description: "50,000-row virtualized agent tool log stream scrolled deep to active tail"
    ) {
      WorkspaceView(model: WorkspaceModel.preset(for: "log-stream"))
    }
  }

  func formatSummary(for result: AppRunResult) -> String? {
    let sceneLabel = result.sceneName ?? "default"
    var lines = ["serena-agent-workspace completed (scene: \(sceneLabel))"]
    if !result.writtenFiles.isEmpty {
      lines.append("artifacts: \(result.writtenFiles.joined(separator: ", "))")
    }
    if result.traceFrameCount > 0 {
      let hitchStatus = result.traceHasHitch == true ? "hitch" : "clean"
      lines.append("trace: \(result.traceFrameCount) frames (\(hitchStatus))")
    }
    if result.appliedHotTokens {
      lines.append("hot-tokens: applied")
    }
    return lines.joined(separator: "\n")
  }
}
