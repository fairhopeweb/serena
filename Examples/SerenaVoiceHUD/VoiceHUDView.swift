import Serena

private enum Ink {
  static let casework = Color.srgb(red: 0.095, green: 0.098, blue: 0.105)
  static let edge = Color.srgb(red: 0.255, green: 0.25, blue: 0.24)
  static let divider = Color.srgb(red: 0.215, green: 0.21, blue: 0.205)
  static let ivory = Color.srgb(red: 0.992, green: 0.977, blue: 0.945)
  static let muted = Color.srgb(red: 0.75, green: 0.735, blue: 0.72)
  static let vermilion = Color.srgb(red: 1, green: 0.335, blue: 0.295)
}

struct VoiceHUDView: View {
  @Bindable var model: VoiceHUDModel
  @Environment(\.globalShortcuts) private var globalShortcuts
  @Environment(\.panelController) private var panelController

  var body: some View {
    VStack(alignment: .center, spacing: 0) {
      if model.phase == .idle {
        standby()
      } else {
        transcript()
        Box().frame(width: 344, height: 1).background(Ink.divider)
        controls()
      }
    }
    .background(Ink.casework)
    .border(Ink.edge, width: 1)
    .cornerRadius(model.phase == .idle ? 36 : 30)
    .shadow(color: Color.black.scaledOpacity(by: 0.32), radius: 21, x: 0, y: 12)
    .fixedSize()
    .onAppear {
      #if os(macOS)
        model.registerHoldToTalkTrigger(in: globalShortcuts, panelController: panelController)
      #endif
    }
    .task(id: model.recordingAttempt) { [attempt = model.recordingAttempt] in
      if let attempt { await model.simulateSpeech(for: attempt) }
    }
    .id("serena-voice-hud-root")
    .accessibilityLabel("Hex Voice")
  }

  @AppActor
  private func standby() -> some View {
    HStack(alignment: .center, spacing: 12) {
      Image(systemName: "mic", size: 21).foregroundStyle(Ink.ivory)
      #if os(macOS)
        let shortcut = "Hold Right Option to talk"
      #else
        let shortcut = "Select Record to start"
      #endif
      Text(shortcut)
        .font(.system(size: 16, weight: .medium))
        .foregroundStyle(Ink.ivory)
        .fixedSize(horizontal: true, vertical: false)
      Button {
        model.toggleRecording()
      } label: {
        HStack(spacing: 7) {
          Circle().fill(Ink.vermilion).frame(width: 10, height: 10)
          Text("Record")
            .font(.system(size: 14, weight: .semiBold))
            .foregroundStyle(Ink.ivory)
        }
        .padding(horizontal: 16, vertical: 12)
        .background(Ink.divider)
        .cornerRadius(24)
      }
      .buttonStyle(.plain)
      .cursor(.pointer)
      .id("voice-hud-record-btn")
      .accessibilityLabel("Start recording")
    }
    .padding(top: 10, leading: 24, bottom: 10, trailing: 10)
    .id("voice-hud-primary-pill")
  }

  @AppActor
  private func transcript() -> some View {
    let style = TextStyle(
      fontSize: 20, weight: .medium, color: Ink.ivory, lineHeightMultiple: 1.32,
      letterSpacing: -0.35, maxLines: 2
    )
    let caret = Text(model.phase == .recording ? "|" : "").foregroundStyle(Ink.vermilion)
    return (Text(model.partialTranscript, style: style) + caret)
      .frame(width: 344)
      .id("voice-hud-transcript-text")
      .accessibilityLabel(model.partialTranscript)
      .padding(top: 20, leading: 24, bottom: 18, trailing: 24)
      .id("voice-hud-transcript-chip")
  }

  @AppActor
  private func controls() -> some View {
    let recording = model.phase == .recording
    return HStack(alignment: .center, spacing: 0) {
      HStack(alignment: .center, spacing: 9) {
        if recording {
          Circle().fill(Ink.vermilion).frame(width: 10, height: 10)
        } else {
          AnimatedSymbolView(symbol: .spinner, size: 18, color: Ink.ivory, time: 0.30)
            .id("voice-hud-smil-spinner")
          Text("Transcribing")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Ink.ivory)
            .fixedSize(horizontal: true, vertical: false)
        }
        Text(model.formattedTimer)
          .font(.system(size: recording ? 18 : 15, weight: .medium, design: .monospaced))
          .foregroundStyle(recording ? Ink.ivory : Ink.muted)
          .contentTransition(.numericText())
          .animation(.snappy(duration: 0.20), value: model.elapsedSeconds)
          .fixedSize(horizontal: true, vertical: false)
          .id("voice-hud-timer")
      }
      Spacer()
      LiveWaveformView(
        bars: model.audioBars, color: recording ? Ink.ivory : Ink.muted, gapRatio: 0.52
      )
      .frame(width: recording ? 160 : 88, height: 40)
      .flexShrink(0)
      .id(recording ? "voice-hud-waveform" : "voice-hud-transcribing-wave")
      .accessibilityLabel("Speech levels")
      Spacer()
      actionButton(recording: recording)
    }
    .frame(width: 344)
    .padding(top: 15, leading: 24, bottom: 16, trailing: 24)
    .id("voice-hud-primary-pill")
    .accessibilityLabel(recording ? "Recording" : "Transcribing")
  }

  @AppActor
  private func actionButton(recording: Bool) -> some View {
    Button {
      model.toggleRecording()
    } label: {
      ZStack(alignment: .center) {
        Circle().fill(Ink.ivory).frame(width: 44, height: 44)
        if recording {
          Box().frame(width: 15, height: 15).background(Ink.casework).cornerRadius(4)
        } else {
          Image(systemName: "check", size: 20).foregroundStyle(Ink.casework)
        }
      }
      .frame(width: 44, height: 44)
    }
    .buttonStyle(.plain)
    .cursor(.pointer)
    .id(recording ? "voice-hud-stop-btn" : "voice-hud-done-btn")
    .accessibilityLabel(recording ? "Stop recording" : "Return to standby")
  }
}
