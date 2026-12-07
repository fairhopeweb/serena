import Serena
import SerenaInspector
import SerenaMacros
import SerenaTooling

enum ShowcaseRootView: View {
  case classic(ShowcaseModel)
  case primitives(PrimitivesSceneModel)

  var body: some View {
    switch self {
    case .classic(let model):
      ShowcaseView(model: model)
    case .primitives(let model):
      PrimitivesShowcaseView(model: model)
    }
  }
}

@main
struct SerenaShowcaseApp {
  static func main() throws {
    let knobs = ShowcaseKnobs.makeStore()
    let scenes = makeScenes(knobs: knobs)
    let result = try SerenaAppRunner.launch(
      scenes: scenes,
      arguments: CommandLine.arguments,
      executableName: "serena-showcase",
      knobs: knobs
    )
    printSummary(result, knobs: knobs)
  }

  private static func makeScenes(knobs: InspectorKnobStore) -> [AppSceneEntry<ShowcaseRootView>] {
    let classicDescriptors: [SceneDescriptor] = [
      DefaultShowcaseScene.serenaSceneDescriptor,
      LightsOnShowcaseScene.serenaSceneDescriptor,
      DarkModeShowcaseScene.serenaSceneDescriptor,
      VirtualScrolledShowcaseScene.serenaSceneDescriptor,
    ]
    var entries = classicDescriptors.map { descriptor in
      let sceneName = descriptor.name
      return AppSceneEntry<ShowcaseRootView>(
        name: sceneName,
        description: descriptor.description
      ) {
        .classic(ShowcaseModel.preset(for: sceneName, knobStore: knobs))
      }
    }
    let primitivesDescriptor = PrimitivesShowcaseScene.serenaSceneDescriptor
    entries.append(
      AppSceneEntry<ShowcaseRootView>(
        name: primitivesDescriptor.name,
        description: primitivesDescriptor.description
      ) {
        .primitives(PrimitivesSceneModel())
      }
    )
    return entries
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
