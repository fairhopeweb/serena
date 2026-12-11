import Serena
import SerenaAppTooling

@main
struct SerenaPressApp: ToolingApp {
  static let executableName = "serena-press"
  static let abstract = "A two-ink poster workshop with a live print proof."

  var body: some Scene {
    Window("Serena Press", id: "main", width: 1280, height: 800) {
      PressStudio()
    }
    .windowMinSize(width: 880, height: 660)
    .preferredColorScheme(.light)

    NamedScene("overprint", description: "Two-ink poster workshop") {
      PressStudio()
    }
    .defaultSize(width: 1280, height: 800)
    .preferredColorScheme(.light)
  }
}
