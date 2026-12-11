import Serena
import SerenaAppTooling

@main
struct SerenaBeatApp: ToolingApp {
  static let executableName = "serena-beat"
  static let abstract = "Compose and preview sixteen-step visual drum patterns."

  var body: some Scene {
    Window("Serena Beat", id: "main", width: 1280, height: 800) {
      BeatView()
    }
    .windowMinSize(width: 1080, height: 760)
    .preferredColorScheme(.dark)

    NamedScene("groove", description: "Six-track visual drum sequencer") {
      BeatView()
    }
    .defaultSize(width: 1280, height: 800)
    .preferredColorScheme(.dark)
  }
}

struct BeatView: View {
  @State private var model = BeatModel()

  var body: some View { BeatSurface(model: model) }
}
