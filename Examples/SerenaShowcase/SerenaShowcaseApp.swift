import Serena
import SerenaInspector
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
      SceneDescriptor(
        name: "default",
        description:
          "Light showcase with spring toggle, glass card, live meter, and 100k virtual list"
      ),
      SceneDescriptor(
        name: "lights-on",
        description:
          "Studio lights enabled with spring-animated switch, active hero banner, and live meter"
      ),
      SceneDescriptor(
        name: "dark-mode",
        description:
          "Dark semantic theme highlighting frosted backdropBlur glass and OKLab contrast"
      ),
      SceneDescriptor(
        name: "virtual-scrolled",
        description:
          "100,000-row VirtualList scrolled to row 42,000 with O(1) visible row materialization"
      ),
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
    entries.append(
      AppSceneEntry<ShowcaseRootView>(
        name: "primitives",
        description:
          "SwiftUI primitives: controls, TextEditor, SecureField, shapes, Canvas, and 1M List"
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
