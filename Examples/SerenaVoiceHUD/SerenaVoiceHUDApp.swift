import Serena
import SerenaAppTooling

@main
struct SerenaVoiceHUDApp: ToolingApp {
  static let executableName = "serena-voice-hud"
  static let abstract = "Hex-class 120 Hz floating voice-to-text pill HUD built with Serena."

  var body: some Scene {
    #if os(macOS)
      OverlayPanel(
        "Serena Voice",
        id: "voice-hud",
        width: 440,
        height: 168,
        overlaySpec: .floatingHUD,
        contentSizing: .fit,
        initiallyVisible: false,
        transparent: true
      ) {
        VoiceHUDView(model: VoiceHUDModel.preset(for: "live-panel"))
      }
      .behindWindowMaterial(.glass, cornerRadius: 28)
      .preferredColorScheme(.dark)
      .environment(\.fontResolutionPolicy, .synchronous)

      MenuBarExtra(
        "Voice HUD",
        id: "voice-tray",
        systemImage: "mic.fill",
        tooltip: "Serena Voice HUD — Hold Right ⌥ to Talk",
        menuItems: [
          .init(id: "toggle", title: "Toggle Voice HUD"),
          .init(
            id: "trigger-mode", title: "Hold Right ⌥ to Talk", isEnabled: false, isChecked: true),
          .separator(id: "sep-voice"),
          .init(id: "quit", title: "Quit"),
        ],
        panelID: "voice-hud"
      )
      .daemonMode(true)
    #else
      Window("Serena Voice", id: "voice-hud", width: 580, height: 200) {
        VoiceHUDView(model: VoiceHUDModel.preset(for: "live-panel"))
      }
      .windowMinSize(width: 580, height: 200)
      .preferredColorScheme(.dark)
      .environment(\.fontResolutionPolicy, .synchronous)
    #endif

    NamedScene(
      "recording-dark",
      description:
        "Hex-class dark desktop backdrop with morphing Liquid Glass voice pill, 16-bar LiveBars "
        + "waveform, glowing aura orb, rolling timer, and smooth-union live transcript chip"
    ) {
      VoiceHUDShowcaseBackdropView(model: VoiceHUDModel.preset(for: "recording-dark"))
    }
    .defaultSize(width: 960, height: 540)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "idle-pill",
      description: "Compact floating Hex voice pill in standby idle state awaiting hold-to-talk"
    ) {
      VoiceHUDShowcaseBackdropView(model: VoiceHUDModel.preset(for: "idle-pill"))
    }
    .defaultSize(width: 960, height: 540)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "transcribing",
      description:
        "Floating Hex voice pill in transcribing state with SMIL spinner and shimmering transcript"
    ) {
      VoiceHUDShowcaseBackdropView(model: VoiceHUDModel.preset(for: "transcribing"))
    }
    .defaultSize(width: 960, height: 540)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)
  }

  func formatSummary(for result: AppRunResult) -> String? {
    let sceneLabel = result.sceneName ?? "default"
    var lines = ["serena-voice-hud completed (scene: \(sceneLabel))"]
    if !result.writtenFiles.isEmpty {
      lines.append("artifacts: \(result.writtenFiles.joined(separator: ", "))")
    }
    return lines.joined(separator: "\n")
  }
}
