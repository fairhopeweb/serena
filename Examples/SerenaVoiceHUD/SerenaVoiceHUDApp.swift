import Serena
import SerenaAppTooling
import SerenaInspector

@main
struct SerenaVoiceHUDApp: ToolingApp {
  static let executableName = "serena-voice-hud"
  static let abstract = "Hex-class 120 Hz floating voice-to-text pill HUD built with Serena."

  var body: some Scene {
    OverlayPanel(
      "Serena Voice",
      id: "voice-hud",
      width: 440,
      height: 168,
      overlaySpec: .floatingHUD,
      behindWindowMaterial: .glass,
      contentSizing: .fit,
      initiallyVisible: false,
      transparent: true
    ) {
      VoiceHUDView(model: VoiceHUDModel.preset(for: "live-panel"))
    }
    .overlaySpec(.floatingHUD)
    .behindWindowMaterial(.glass, cornerRadius: 28)
    .contentSizing(.fit)
    .initiallyVisible(false)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)

    MenuBarExtra(
      "Voice HUD",
      id: "voice-tray",
      systemImage: "mic.fill",
      tooltip: "Serena Voice HUD — Hold Right ⌥ to Talk",
      menuItems: [
        SystemTrayMenuItem(id: "toggle-hud", title: "Toggle Voice HUD"),
        SystemTrayMenuItem(id: "trigger-mode", title: "Hold Right ⌥ to Talk", isChecked: true),
        .separator(id: "sep-voice"),
        SystemTrayMenuItem(id: "quit", title: "Quit"),
      ],
      panelID: "voice-hud"
    )
    .daemonMode(true)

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
