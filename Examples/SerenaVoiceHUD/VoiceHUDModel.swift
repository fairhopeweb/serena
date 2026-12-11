import Observation
import Serena

/// Lifecycle phase of the Hex-class floating voice-to-text pill HUD.
enum VoiceHUDPhase: String, Sendable, Equatable, Hashable {
  case idle
  case recording
  case transcribing
}

/// `@Observable` state driving `VoiceHUDView` while keeping 120 Hz audio waveform bars and
/// peak-reactive halo transforms strictly on `@RenderActor` via `LiveBars` and `Live<T>`.
@AppActor
@Observable
final class VoiceHUDModel {
  var phase: VoiceHUDPhase
  var elapsedSeconds: Int
  var partialTranscript: String
  var targetDestination: String
  var modelLabel: String
  var triggerRegistered: Bool

  /// Lock-free 16-bar audio waveform buffer sampled directly by `@RenderActor` (`0` commits/sec).
  let audioBars: LiveBars
  /// Audio-peak scale binding driving halo breathing on `@RenderActor` (`0` commits/sec).
  let haloScale: Live<SIMD2<Float>>
  /// Audio-peak opacity binding driving halo breathing on `@RenderActor` (`0` commits/sec).
  let haloOpacity: Live<Float>

  init(
    phase: VoiceHUDPhase = .recording,
    elapsedSeconds: Int = 14,
    partialTranscript: String =
      "Ship the 120 Hz Metal Liquid Glass voice HUD with zero commits",
    targetDestination: String = "Cursor · SerenaVoiceHUD.swift",
    modelLabel: String = "Whisper v3 Turbo · Local",
    initialLevels: [Float] = VoiceHUDModel.heroSpeechEnvelope
  ) {
    self.phase = phase
    self.elapsedSeconds = max(elapsedSeconds, 0)
    self.partialTranscript = partialTranscript
    self.targetDestination = targetDestination
    self.modelLabel = modelLabel
    self.triggerRegistered = false
    self.audioBars = LiveBars(levels: initialLevels)
    self.haloScale = Live<SIMD2<Float>>(SIMD2(1.12, 1.12))
    self.haloOpacity = Live<Float>(0.82)
  }

  static func preset(for scene: String) -> VoiceHUDModel {
    switch scene {
    case "idle-pill":
      return VoiceHUDModel(
        phase: .idle,
        elapsedSeconds: 0,
        partialTranscript: "Last dictation copied to clipboard · 48 words in 6.2 s",
        targetDestination: "Ready · Hold Right ⌥",
        initialLevels: Self.idleQuietEnvelope
      )
    case "transcribing":
      return VoiceHUDModel(
        phase: .transcribing,
        elapsedSeconds: 18,
        partialTranscript:
          "Finalizing punctuation and technical Swift 6.4 symbols for inline insertion…",
        targetDestination: "Cursor · SerenaVoiceHUD.swift",
        initialLevels: Self.transcribingEnvelope
      )
    default:
      return VoiceHUDModel(
        phase: .recording,
        elapsedSeconds: 14,
        partialTranscript:
          "Ship the 120 Hz Metal Liquid Glass voice HUD with zero commits",
        targetDestination: "Cursor · SerenaVoiceHUD.swift",
        initialLevels: Self.heroSpeechEnvelope
      )
    }
  }

  var formattedTimer: String {
    let mins = elapsedSeconds / 60
    let secs = elapsedSeconds % 60
    let mStr = mins < 10 ? "0\(mins)" : "\(mins)"
    let sStr = secs < 10 ? "0\(secs)" : "\(secs)"
    return "\(mStr):\(sStr)"
  }

  /// Updates the 16-bar audio waveform and peak-reactive halo scale/opacity directly on
  /// `@RenderActor` without touching any `@Observable` state (`0` `@AppActor` commits).
  nonisolated func applyAudioSample(levels: [Float]) {
    _ = audioBars.set(levels: levels)
    var peak: Float = 0.0
    for level in levels where level.isFinite {
      peak = max(peak, min(max(level, 0.0), 1.0))
    }
    let scale = 1.0 + peak * 0.24
    haloScale.set(SIMD2(scale, scale))
    haloOpacity.set(0.45 + peak * 0.50)
  }

  func toggleRecording() {
    withAnimation(.snappy(duration: 0.24, extraBounce: 0.06)) {
      switch phase {
      case .idle:
        phase = .recording
        elapsedSeconds = 1
        applyAudioSample(levels: Self.heroSpeechEnvelope)
      case .recording:
        phase = .transcribing
        applyAudioSample(levels: Self.transcribingEnvelope)
      case .transcribing:
        phase = .idle
        elapsedSeconds = 0
        applyAudioSample(levels: Self.idleQuietEnvelope)
      }
    }
  }

  func incrementTimer() {
    withAnimation(.snappy(duration: 0.22)) {
      elapsedSeconds += 1
    }
  }

  func registerHoldToTalkTrigger(
    in center: GlobalShortcutCenter,
    panelController: PanelController
  ) {
    guard !triggerRegistered else { return }
    triggerRegistered = true
    center.registerModifier(
      id: "voice.hold",
      trigger: .init(side: .rightAlt, mode: .hold)
    ) { [weak self] event in
      let nextPhase: VoiceHUDPhase
      switch event {
      case .pressed:
        panelController.show(id: "voice-hud")
        nextPhase = .recording
      case .released:
        nextPhase = .transcribing
      case .triggered:
        panelController.toggle(id: "voice-hud")
        return
      }
      Task { @AppActor [weak self] in
        withAnimation(.snappy(duration: 0.22)) {
          self?.phase = nextPhase
        }
      }
    }
  }

  /// Expressive voice-speech spectrum curve for the flagship hero capture.
  static let heroSpeechEnvelope: [Float] = [
    0.22, 0.42, 0.68, 0.54, 0.88, 0.98, 0.76, 0.94,
    0.84, 0.62, 0.92, 0.72, 0.48, 0.60, 0.34, 0.20,
  ]

  static let transcribingEnvelope: [Float] = [
    0.18, 0.24, 0.32, 0.28, 0.36, 0.42, 0.38, 0.34,
    0.36, 0.30, 0.34, 0.26, 0.24, 0.22, 0.18, 0.16,
  ]

  static let idleQuietEnvelope: [Float] = [
    0.10, 0.12, 0.14, 0.12, 0.16, 0.18, 0.15, 0.14,
    0.15, 0.14, 0.16, 0.13, 0.12, 0.11, 0.10, 0.10,
  ]
}
