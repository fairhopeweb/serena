import Serena
import SerenaAppTooling

@main
struct SerenaTrailApp: ToolingApp {
  static let executableName = "serena-trail"
  static let abstract = "Explore the alpine trails of the fictional Alder Basin."

  var body: some Scene {
    Window("Serena Trail", id: "main", width: 1280, height: 800) {
      TrailView()
    }
    .windowMinSize(width: 1100, height: 780)
    .preferredColorScheme(.light)

    NamedScene("ridge", description: "Alder Basin trail guide and topographic map") {
      TrailView()
    }
    .defaultSize(width: 1280, height: 800)
    .preferredColorScheme(.light)
  }
}

struct TrailView: View {
  @State private var guide = TrailGuide()

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      FieldGuide(guide: guide)
        .frame(width: .points(384), height: .percent(1))
        .background(Paper.cream)
        .flexShrink(0)
      TrailMap(guide: guide)
        .frame(width: .points(0), height: .percent(1))
        .flexGrow(1)
        .clipped()
    }
    .frame(width: .percent(1), height: .percent(1))
    .id("trail-guide")
    .accessibilityLabel("Alder Basin trail guide")
  }
}

enum Paper {
  static let cream = color(250, 248, 239)
  static let ink = color(24, 51, 43)
  static let pine = color(35, 83, 65)
  static let muted = color(91, 107, 94)
  static let rule = color(212, 216, 198)
  static let flame = color(252, 84, 20)
  static let rust = color(179, 57, 10)
  static let peach = color(253, 231, 208)

  static func color(_ r: Float, _ g: Float, _ b: Float) -> Color {
    .srgb(red: r / 255, green: g / 255, blue: b / 255)
  }
}
