import Serena
import SerenaTooling

@main
struct SerenaAgentWorkspaceApp {
  static func main() throws {
    let scenes = makeScenes()
    let result = try SerenaAppRunner.launch(
      scenes: scenes,
      arguments: CommandLine.arguments,
      executableName: "serena-agent-workspace"
    )
    printSummary(result)
  }

  private static func makeScenes() -> [AppSceneEntry<WorkspaceView>] {
    let descriptors: [SceneDescriptor] = [
      SceneDescriptor(
        name: "default",
        description:
          "Agent-native 3-pane coding workspace with file tree, code pane, 50k logs, and prompt"
      ),
      SceneDescriptor(
        name: "diff-review",
        description:
          "Split diff review highlighting staged Swift patch hunks and verification telemetry"
      ),
      SceneDescriptor(
        name: "log-stream",
        description: "50,000-row virtualized agent tool log stream scrolled deep to active tail"
      ),
    ]
    return descriptors.map { descriptor in
      let sceneName = descriptor.name
      return AppSceneEntry(name: sceneName, description: descriptor.description) {
        let model = WorkspaceModel.preset(for: sceneName)
        return WorkspaceView(model: model)
      }
    }
  }

  private static func printSummary(_ result: AppRunResult) {
    if !result.standardOutput.isEmpty {
      print(result.standardOutput)
      return
    }
    let sceneLabel = result.sceneName ?? "default"
    print("serena-agent-workspace completed (scene: \(sceneLabel))")
    if !result.writtenFiles.isEmpty {
      print("artifacts: \(result.writtenFiles.joined(separator: ", "))")
    }
    if result.traceFrameCount > 0 {
      let hitchStatus = result.traceHasHitch == true ? "hitch" : "clean"
      print("trace: \(result.traceFrameCount) frames (\(hitchStatus))")
    }
    if result.appliedHotTokens {
      print("hot-tokens: applied")
    }
  }
}
