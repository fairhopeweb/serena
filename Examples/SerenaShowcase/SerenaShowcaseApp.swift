import Serena

@main
struct SerenaShowcaseApp {
  static func main() async throws {
    let knobs = ShowcaseKnobs.makeStore()
    let scenes = makeScenes(knobs: knobs)
    let result = try await SerenaAppRunner.run(
      scenes: scenes,
      arguments: CommandLine.arguments,
      executableName: "serena-showcase",
      knobs: knobs
    )
    printSummary(result, knobs: knobs)
  }

  private static func makeScenes(knobs: InspectorKnobStore) -> [AppSceneEntry<ShowcaseView>] {
    let descriptors: [SceneDescriptor] = [
      DefaultShowcaseScene.serenaSceneDescriptor,
      LightsOnShowcaseScene.serenaSceneDescriptor,
      DarkModeShowcaseScene.serenaSceneDescriptor,
      VirtualScrolledShowcaseScene.serenaSceneDescriptor,
    ]
    return descriptors.map { descriptor in
      let sceneName = descriptor.name
      return AppSceneEntry(name: sceneName, description: descriptor.description) {
        let model = ShowcaseModel.preset(for: sceneName, knobStore: knobs)
        return ShowcaseView(model: model)
      }
    }
  }

  private static func printSummary(_ result: AppRunResult, knobs: InspectorKnobStore) {
    if !result.standardOutput.isEmpty {
      print(result.standardOutput)
      return
    }
    let sceneLabel = result.sceneName ?? "default"
    let knobIDs = knobs.list().map(\.id).joined(separator: ", ")
    print("serena-showcase completed (scene: \(sceneLabel), knobs: [\(knobIDs)])")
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
