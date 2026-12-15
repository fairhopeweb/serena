import Serena
import Testing

private struct DisplayContent: View {
  @Environment(\.reduceTransparency) var flat
  @Environment(\.increaseContrast) var highContrast
  @Environment(\.systemAccentColor) var accent
  @Environment(\.voiceOverEnabled) var voiceOver
  @Environment(\.setBehindWindowMaterial) var apply

  var body: some View {
    Button(voiceOver ? "Change window material" : "Material") {
      apply(flat ? .none : .glass(style: .clear, tint: accent))
    }
  }
}

private struct DisplayApp: App {
  var body: some Scene {
    let style = GlassBackdropStyle.clear
    let mask = BackdropMask(radius: SIMD2(0.6, 0.4))
    Window("Editor") { DisplayContent() }
      .behindWindowMaterial(.glass(style: style, tint: .teal), mask: mask)
      .themeResolver { scheme, contrast in
        var theme = Theme.preset(for: scheme)
        theme.palette.accent = contrast ? .red : .blue
        return theme
      }
  }
}

@Suite @AppActor
struct DisplayPreferencesTests {
  @Test
  func displayPreferences() async throws {
    let descriptor = try #require(AppSceneCatalog.resolve(DisplayApp()).windows.first)
    #expect(descriptor.transparent && descriptor.backdropMask?.radius == SIMD2(0.6, 0.4))
    #expect(descriptor.resolvedTheme(increaseContrast: true).palette.accent == .red)
    let host = await SerenaAppHost.start(root: DisplayContent())
    let options = AccessibilityDisplayOptions(
      reducedMotion: true, reduceTransparency: true, increaseContrast: true,
      voiceOverEnabled: true, systemAccentColor: .green)
    try await host.dispatch(.accessibilityDisplayChange(options))
    #expect(host.environment.increaseContrast && host.environment.voiceOverEnabled)
    #expect(host.environment.systemAccentColor == .green)
    let color = OKLabColor(Color.black.mix(with: .white, by: 0.5, in: .oklab)).toColor()
    #expect(color.relativeLuminance > 0 && color.contrastRatio(against: .white) > 4.5)
    let _: (String, AccessibilityAnnouncement.Priority) -> Void = AccessibilityAnnouncement.post
  }
}
