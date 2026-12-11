import Observation
import Serena
import SerenaRender

/// Dark ambient studio wallpaper showcase framing the Hex-class floating voice HUD so physical
/// `LiquidGlass` refraction, Fresnel specular, and `GlassEffectContainer` `smin` union shine.
struct VoiceHUDShowcaseBackdropView: View {
  @Bindable var model: VoiceHUDModel

  var body: some View {
    ZStack(alignment: .center) {
      wallpaperBackdrop()
      ambientWorkspaceContext()
      VStack(alignment: .center, spacing: 0) {
        Spacer()
        VoiceHUDView(model: model)
        Spacer()
      }
      .padding(top: 120, leading: 24, bottom: 32, trailing: 24)
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .id("voice-hud-showcase-root")
  }

  @AppActor
  private func wallpaperBackdrop() -> some View {
    ZStack(alignment: .center) {
      MeshGradient(
        colors: [
          Color.srgb(red: 0.04, green: 0.05, blue: 0.13),
          Color.srgb(red: 0.14, green: 0.10, blue: 0.36),
          Color.srgb(red: 0.05, green: 0.24, blue: 0.36),
          Color.srgb(red: 0.28, green: 0.08, blue: 0.30),
        ],
        speed: 0.24,
        intensity: 0.22
      )
      .frame(width: .percent(1.0), height: .percent(1.0))

      // High-contrast ambient color orbs positioned behind the morphing Liquid Glass pill + chip.
      Circle()
        .fill(
          RadialGradient(
            colors: [
              Color.srgb(red: 0.12, green: 0.84, blue: 0.98, alpha: 0.72),
              Color.srgb(red: 0.16, green: 0.44, blue: 0.98, alpha: 0.28),
              Color.clear,
            ],
            center: .center,
            startRadius: 8,
            endRadius: 195
          )
        )
        .frame(width: 390, height: 390)
        .offset(x: -175, y: 55)

      Circle()
        .fill(
          RadialGradient(
            colors: [
              Color.srgb(red: 1.0, green: 0.26, blue: 0.54, alpha: 0.70),
              Color.srgb(red: 0.64, green: 0.20, blue: 0.96, alpha: 0.28),
              Color.clear,
            ],
            center: .center,
            startRadius: 8,
            endRadius: 190
          )
        )
        .frame(width: 380, height: 380)
        .offset(x: 185, y: 40)

      Circle()
        .fill(
          RadialGradient(
            colors: [
              Color.srgb(red: 0.46, green: 0.32, blue: 1.0, alpha: 0.56),
              Color.srgb(red: 0.10, green: 0.78, blue: 0.74, alpha: 0.20),
              Color.clear,
            ],
            center: .center,
            startRadius: 6,
            endRadius: 175
          )
        )
        .frame(width: 350, height: 350)
        .offset(x: 15, y: 155)
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
  }

  @AppActor
  private func ambientWorkspaceContext() -> some View {
    let muted = Color.srgb(red: 0.90, green: 0.93, blue: 1.0, alpha: 0.85)
    let rose = Color.srgb(red: 1.0, green: 0.34, blue: 0.48)

    return VStack(alignment: .center, spacing: 20) {
      HStack(alignment: .center, spacing: 14) {
        HStack(alignment: .center, spacing: 6) {
          Image(systemName: "bolt.fill", size: 11).foregroundStyle(muted)
          Text("Cursor").font(.system(size: 12, weight: .bold)).foregroundStyle(muted)
        }
        Text("File").font(.system(size: 12, weight: .medium)).foregroundStyle(muted)
        Text("Edit").font(.system(size: 12, weight: .medium)).foregroundStyle(muted)
        Text("View").font(.system(size: 12, weight: .medium)).foregroundStyle(muted)
        Spacer()
        HStack(alignment: .center, spacing: 10) {
          HStack(alignment: .center, spacing: 5) {
            Circle().fill(rose).frame(width: 6, height: 6)
            Image(systemName: "mic", size: 12).foregroundStyle(rose)
          }
          .padding(horizontal: 7, vertical: 2)
          .background(rose.scaledOpacity(by: 0.18))
          .cornerRadius(999)
          Image(systemName: "wifi", size: 12).foregroundStyle(muted)
          Image(systemName: "battery.100", size: 13).foregroundStyle(muted)
          Text("Thu 9:41 AM").font(.system(size: 12, weight: .medium)).foregroundStyle(muted)
        }
      }
      .padding(horizontal: 16, vertical: 0)
      .frame(width: .percent(1.0), height: .points(28))
      .background(Color.srgb(red: 0.05, green: 0.06, blue: 0.11, alpha: 0.48))

      editorPreviewCard()
      Spacer()
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
  }

  @AppActor
  private func editorPreviewCard() -> some View {
    let cardBg = Color.srgb(red: 0.08, green: 0.10, blue: 0.17, alpha: 0.52)
    let cardBorder = Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.10)
    return VStack(alignment: .leading, spacing: 9) {
      HStack(alignment: .center, spacing: 8) {
        HStack(spacing: 6) {
          Circle().fill(Color.srgb(red: 1.0, green: 0.37, blue: 0.34, alpha: 0.7)).frame(
            width: 9, height: 9)
          Circle().fill(Color.srgb(red: 1.0, green: 0.74, blue: 0.20, alpha: 0.7)).frame(
            width: 9, height: 9)
          Circle().fill(Color.srgb(red: 0.16, green: 0.80, blue: 0.36, alpha: 0.7)).frame(
            width: 9, height: 9)
        }
        Spacer()
        Text("SerenaVoiceHUD.swift — Non-Activating Overlay Target")
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(Color.srgb(red: 0.68, green: 0.74, blue: 0.88, alpha: 0.78))
        Spacer()
        Text("120 Hz Metal")
          .font(.system(size: 10.5, weight: .semiBold, design: .monospaced))
          .foregroundStyle(Color.srgb(red: 0.36, green: 0.86, blue: 0.98, alpha: 0.85))
      }
      .frame(width: .percent(1.0))

      Box()
        .frame(width: .percent(1.0), height: .points(1))
        .background(Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.08))

      codePreviewLine("01", "let audioBars = LiveBars() // 120 Hz @RenderActor zero-commit")
      codePreviewLine("02", "GlassEffectContainer(spacing: 14) {")
      codePreviewLine("03", "  LiveWaveformView(bars: model.audioBars, barCount: 16)")
      codePreviewLine("04", "  // Dictation inserts here without stealing editor focus...")
    }
    .padding(horizontal: 16, vertical: 12)
    .frame(width: 680)
    .background(cardBg)
    .border(cardBorder, width: 1)
    .cornerRadius(14)
  }

  @AppActor
  private func codePreviewLine(_ lineNo: String, _ text: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(lineNo)
        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
        .foregroundStyle(Color.srgb(red: 0.45, green: 0.52, blue: 0.66, alpha: 0.65))
      Text(text)
        .font(.system(size: 12, weight: .regular, design: .monospaced))
        .foregroundStyle(Color.srgb(red: 0.78, green: 0.84, blue: 0.96, alpha: 0.70))
        .lineLimit(1)
    }
  }
}

/// Hex-class floating voice-to-text HUD pill with `GlassEffectContainer(spacing: 14)` `smin`
/// smooth-union morphing, 16-bar zero-commit `LiveWaveformView`, pulsing orb, and rolling timer.
struct VoiceHUDView: View {
  @Bindable var model: VoiceHUDModel
  @Environment(\.globalShortcuts) private var globalShortcuts
  @Environment(\.panelController) private var panelController

  var body: some View {
    GlassEffectContainer(spacing: 14) {
      primaryPill()
        .stackAlignment(horizontal: .center)
      transcriptChip()
        .stackAlignment(horizontal: .center)
    }
    .onAppear {
      model.registerHoldToTalkTrigger(in: globalShortcuts, panelController: panelController)
    }
    .id("serena-voice-hud-root")
    .accessibilityLabel("Serena Voice HUD")
  }

  @AppActor
  private func primaryPill() -> some View {
    let pillTint = Color.srgb(red: 0.08, green: 0.10, blue: 0.16, alpha: 0.46)

    return HStack(alignment: .center, spacing: 14) {
      switch model.phase {
      case .recording:
        recordingPillContent()
      case .idle:
        idlePillContent()
      case .transcribing:
        transcribingPillContent()
      }
    }
    .padding(horizontal: 16, vertical: 11)
    .frame(height: 62)
    .glassEffect(.regular.tint(pillTint).interactive(), in: Capsule())
    .border(.clear, width: 0)
    .shadow(
      color: Color.srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.48),
      radius: 24,
      x: 0,
      y: 12
    )
    .id("voice-hud-primary-pill")
  }

  @AppActor
  private func recordingPillContent() -> some View {
    let coral = Color.srgb(red: 1.0, green: 0.28, blue: 0.46)
    let violet = Color.srgb(red: 0.62, green: 0.30, blue: 1.0)
    let cyan = Color.srgb(red: 0.20, green: 0.86, blue: 1.0)

    return HStack(alignment: .center, spacing: 14) {
      recordingMicOrb(coral: coral, violet: violet)

      LiveWaveformView(
        bars: model.audioBars,
        color: cyan,
        secondaryColor: coral,
        barCount: 16,
        gapRatio: 0.34
      )
      .frame(width: 176, height: 32)
      .flexShrink(0)
      .id("voice-hud-waveform")

      AnimatedSymbolView(symbol: .waveformPulse, size: 18, color: cyan, time: 0.28)
        .flexShrink(0)
        .id("voice-hud-smil-wave")

      Text(model.formattedTimer)
        .font(.system(size: 15, weight: .semiBold, design: .monospaced))
        .foregroundStyle(Color.white)
        .contentTransition(.numericText())
        .animation(.snappy(duration: 0.20), value: model.elapsedSeconds)
        .fixedSize(horizontal: true, vertical: false)
        .id("voice-hud-timer")

      Button {
        model.toggleRecording()
      } label: {
        ZStack(alignment: .center) {
          Box()
            .frame(width: 30, height: 30)
            .background(Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
            .border(Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.24), width: 1)
            .cornerRadius(15)
          Image(systemName: "stop.fill", size: 10)
            .foregroundStyle(Color.white)
        }
        .frame(width: 30, height: 30)
      }
      .buttonStyle(.plain)
      .cursor(.pointer)
      .accessibilityLabel("Stop Recording")
      .id("voice-hud-stop-btn")
    }
  }

  @AppActor
  private func recordingMicOrb(coral: Color, violet: Color) -> some View {
    ZStack(alignment: .center) {
      Circle()
        .fill(coral.scaledOpacity(by: 0.28))
        .frame(width: 40, height: 40)
        .liveScale(model.haloScale)
        .liveOpacity(model.haloOpacity)
        .pulseEffect(color: coral, radius: 18, speed: 0.37, intensity: 0.85, style: .breathe)
        .id("voice-hud-halo")

      ZStack(alignment: .center) {
        Circle()
          .fill(
            LinearGradient(
              colors: [coral, violet],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          )
          .frame(width: 34, height: 34)
          .glowEffect(
            color: coral,
            radius: 14,
            intensity: 0.90,
            style: .aura,
            secondaryColor: violet
          )
        Image(systemName: "mic", size: 15)
          .foregroundStyle(Color.white)
      }
      .frame(width: 34, height: 34)
    }
    .frame(width: 40, height: 40)
    .flexShrink(0)
  }

  @AppActor
  private func idlePillContent() -> some View {
    let cyan = Color.srgb(red: 0.24, green: 0.84, blue: 1.0)
    return HStack(alignment: .center, spacing: 12) {
      ZStack(alignment: .center) {
        Circle()
          .fill(Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.12))
          .frame(width: 34, height: 34)
        Image(systemName: "mic", size: 15)
          .foregroundStyle(cyan)
      }
      .frame(width: 34, height: 34)

      Text("Hold Right ⌥ to Speak")
        .font(.system(size: 14, weight: .semiBold))
        .foregroundStyle(Color.white)
        .fixedSize(horizontal: true, vertical: false)

      Button {
        model.toggleRecording()
      } label: {
        Text("Record")
          .font(.system(size: 12, weight: .semiBold))
          .foregroundStyle(Color.white)
          .padding(horizontal: 10, vertical: 5)
          .background(Color.srgb(red: 0.20, green: 0.56, blue: 1.0, alpha: 0.82))
          .cornerRadius(999)
      }
      .buttonStyle(.plain)
      .cursor(.pointer)
      .id("voice-hud-record-btn")
    }
  }

  @AppActor
  private func transcribingPillContent() -> some View {
    let cyan = Color.srgb(red: 0.24, green: 0.86, blue: 1.0)
    let violet = Color.srgb(red: 0.68, green: 0.40, blue: 1.0)
    return HStack(alignment: .center, spacing: 14) {
      AnimatedSymbolView(symbol: .spinner, size: 22, color: cyan, time: 0.30)
        .id("voice-hud-smil-spinner")

      VStack(alignment: .leading, spacing: 1) {
        Text("Transcribing…")
          .font(.system(size: 14, weight: .semiBold))
          .foregroundStyle(Color.white)
          .fixedSize(horizontal: true, vertical: false)
        Text(model.modelLabel)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(Color.srgb(red: 0.72, green: 0.80, blue: 0.94))
          .fixedSize(horizontal: true, vertical: false)
      }

      LiveWaveformView(
        bars: model.audioBars,
        color: cyan,
        secondaryColor: violet,
        barCount: 16,
        gapRatio: 0.34
      )
      .frame(width: 96, height: 24)
      .id("voice-hud-transcribing-wave")

      Text(model.formattedTimer)
        .font(.system(size: 14, weight: .semiBold, design: .monospaced))
        .foregroundStyle(Color.srgb(red: 0.86, green: 0.92, blue: 1.0))
        .contentTransition(.numericText())
        .fixedSize(horizontal: true, vertical: false)
        .id("voice-hud-timer")
    }
  }

  @AppActor
  private func transcriptChip() -> some View {
    let chipTint = Color.srgb(red: 0.09, green: 0.11, blue: 0.18, alpha: 0.44)
    let cyan = Color.srgb(red: 0.26, green: 0.88, blue: 1.0)

    let inner = VStack(alignment: .leading, spacing: 6) {
      transcriptChipHeader(cyan: cyan)
      HStack(alignment: .center, spacing: 6) {
        Text(model.partialTranscript)
          .font(.system(size: 13.5, weight: .medium))
          .foregroundStyle(Color.srgb(red: 0.96, green: 0.97, blue: 1.0))
          .lineLimit(1)
          .id("voice-hud-transcript-text")

        if model.phase == .recording {
          RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(cyan)
            .frame(width: 2.5, height: 15)
        }
        Spacer()
      }
      .frame(width: .percent(1.0))
    }
    .padding(horizontal: 18, vertical: 12)
    .frame(width: 548)
    .glassEffect(
      .regular.tint(chipTint).interactive(),
      in: RoundedRectangle(cornerRadius: 18, style: .continuous)
    )
    .border(.clear, width: 0)
    .shadow(
      color: Color.srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.36),
      radius: 18,
      x: 0,
      y: 8
    )
    .id("voice-hud-transcript-chip")

    if model.phase == .transcribing {
      return inner.shimmerEffect(
        color: .white,
        speed: 0.38,
        angle: 0.38,
        intensity: 0.44,
        bandWidth: 0.28
      )
    }
    return inner
  }

  @AppActor
  private func transcriptChipHeader(cyan: Color) -> some View {
    let mint = Color.srgb(red: 0.22, green: 0.92, blue: 0.66)
    let subtle = Color.srgb(red: 0.72, green: 0.78, blue: 0.92)
    return HStack(alignment: .center, spacing: 8) {
      HStack(alignment: .center, spacing: 5) {
        Circle()
          .fill(model.phase == .recording ? mint : cyan)
          .frame(width: 6, height: 6)
        Text(
          model.phase == .recording
            ? "LIVE TRANSCRIPT"
            : (model.phase == .transcribing ? "PROCESSING" : "STANDBY")
        )
        .font(.system(size: 10, weight: .bold, design: .monospaced))
        .foregroundStyle(model.phase == .recording ? mint : cyan)
      }

      Text("·")
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(subtle.scaledOpacity(by: 0.5))

      Text(model.modelLabel)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(subtle)

      Spacer()

      Text(model.targetDestination)
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(Color.srgb(red: 0.82, green: 0.88, blue: 1.0, alpha: 0.85))
        .padding(horizontal: 7, vertical: 2)
        .background(Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.09))
        .cornerRadius(6)
    }
    .frame(width: .percent(1.0))
  }
}
