import Serena
import SerenaAppTooling

@main
struct SerenaVoiceHUDApp: ToolingApp {
  static let executableName = "serena-voice-hud"
  static let abstract = "Hex Voice: a floating dictation control with sample speech levels."

  @AppActor
  static var panel: OverlayPanel<VoiceHUDView> {
    OverlayPanel(
      "Serena Voice",
      id: "voice-hud",
      width: 394,
      height: 182,
      overlaySpec: .init(
        anchors: [.top, .right], nonActivating: true, passThroughPointer: false,
        cornerRadius: 28, behindWindowMaterial: .none, windowLevel: .overlay, canBecomeKey: false
      ),
      contentSizing: .fit,
      initiallyVisible: false,
      transparent: true
    ) {
      VoiceHUDView(model: VoiceHUDModel.preset(for: "live-panel"))
    }
  }

  var body: some Scene {
    #if os(macOS)
      Self.panel
        .preferredColorScheme(.dark)
        .environment(\.fontResolutionPolicy, .synchronous)

      MenuBarExtra(
        "Voice HUD",
        id: "voice-tray",
        systemImage: "mic",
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
        ZStack(alignment: .center) {
          VoiceHUDView(model: VoiceHUDModel.preset(for: "live-panel"))
        }
        .frame(width: .percent(1), height: .percent(1))
      }
      .windowMinSize(width: 580, height: 200)
      .preferredColorScheme(.dark)
      .environment(\.fontResolutionPolicy, .synchronous)
    #endif

    NamedScene(
      "recording-dark",
      description: "Recording with a live waveform, elapsed time and sample transcript at sunset."
    ) {
      VoiceHUDShowcaseBackdropView(model: VoiceHUDModel.preset(for: "recording-dark"))
    }
    .defaultSize(width: 960, height: 540)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "idle-pill",
      description: "Standby with a record button."
    ) {
      VoiceHUDShowcaseBackdropView(model: VoiceHUDModel.preset(for: "idle-pill"))
    }
    .defaultSize(width: 960, height: 540)
    .preferredColorScheme(.dark)
    .environment(\.fontResolutionPolicy, .synchronous)

    NamedScene(
      "transcribing",
      description: "Transcription preview with the completed recording duration."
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
