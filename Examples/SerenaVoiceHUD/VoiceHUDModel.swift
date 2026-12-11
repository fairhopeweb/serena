import Observation
import Serena

enum VoiceHUDPhase: Sendable {
  case idle
  case recording
  case transcribing

  var levels: [Float] {
    switch self {
    case .idle:
      Array(repeating: 0, count: LiveBars.capacity)
    case .recording:
      [
        0.12, 0.28, 0.52, 0.36, 0.18, 0.48, 0.96, 0.66,
        0.32, 0.56, 0.26, 0.43, 0.78, 0.50, 0.26, 0.12,
      ]
    case .transcribing:
      [
        0.18, 0.24, 0.32, 0.28, 0.36, 0.42, 0.38, 0.34,
        0.36, 0.30, 0.34, 0.26, 0.24, 0.22, 0.18, 0.16,
      ]
    }
  }
}

/// Buttons and the hold shortcut share one set of phase transitions.
private enum Dictation: StateMachine {
  struct State: Sendable {
    var phase: VoiceHUDPhase
    var seconds: Int
    var attempt: Attempt?
    var hold: Attempt?
  }

  enum Event: Sendable {
    case start, stop, dismiss, press, release
    case tick(Attempt, Int)
  }

  static func step(
    state: inout State, sequence: inout AttemptSequence, event: Event
  ) -> Effects<VoiceHUDPhase> {
    switch event {
    case .start, .press:
      guard state.phase != .recording else { return .none }
      state = State(phase: .recording, seconds: 0, attempt: sequence.next())
      if case .press = event { state.hold = state.attempt }
    case .release:
      guard let owner = state.hold, owner == state.attempt else { return .none }
      fallthrough
    case .stop:
      guard state.phase == .recording else { return .none }
      state.hold = nil
      state.phase = .transcribing
      state.attempt = nil
    case .dismiss:
      state = State(phase: .idle, seconds: 0)
    case .tick(let token, let seconds):
      guard token == state.attempt, seconds > state.seconds else { return .none }
      state.seconds = seconds
      return .none
    }
    return .one(state.phase)
  }
}

@AppActor
@Observable
final class VoiceHUDModel {
  private var dictation: StateMachineRunner<Dictation>
  private var triggerRegistered = false
  private let simulatesSpeech: Bool
  @ObservationIgnored private var samples = VoiceHUDPhase.recording.levels
  private static let envelope = VoiceHUDPhase.recording.levels
  var partialTranscript: String
  let audioBars: LiveBars

  var phase: VoiceHUDPhase { dictation.state.phase }
  var elapsedSeconds: Int { dictation.state.seconds }
  var recordingAttempt: Attempt? { simulatesSpeech ? dictation.state.attempt : nil }

  init(
    phase: VoiceHUDPhase = .recording,
    elapsedSeconds: Int = 14,
    simulatesSpeech: Bool = false,
    partialTranscript: String = "Let’s take the long way home and stop by the lake for sunset"
  ) {
    dictation = StateMachineRunner(
      initialState: .init(phase: phase, seconds: max(0, elapsedSeconds))
    )
    self.simulatesSpeech = simulatesSpeech
    self.partialTranscript = partialTranscript
    audioBars = LiveBars(levels: phase.levels)
  }

  static func preset(for scene: String) -> VoiceHUDModel {
    switch scene {
    case "live-panel": VoiceHUDModel(phase: .idle, elapsedSeconds: 0, simulatesSpeech: true)
    case "idle-pill": VoiceHUDModel(phase: .idle, elapsedSeconds: 0)
    case "transcribing": VoiceHUDModel(phase: .transcribing, elapsedSeconds: 18)
    default: VoiceHUDModel()
    }
  }

  var formattedTimer: String {
    let mins = elapsedSeconds / 60
    let secs = elapsedSeconds % 60
    let mStr = mins < 10 ? "0\(mins)" : "\(mins)"
    let sStr = secs < 10 ? "0\(secs)" : "\(secs)"
    return "\(mStr):\(sStr)"
  }

  /// Publish to the renderer without invalidating the view or its layout.
  nonisolated func applyAudioSample(levels: [Float]) {
    audioBars.set(levels: levels)
  }

  func toggleRecording() {
    switch phase {
    case .idle: send(.start)
    case .recording: send(.stop)
    case .transcribing: send(.dismiss)
    }
  }

  /// The view owns this task. Use absolute deadlines so skipped samples do not slow the timer.
  func simulateSpeech(for attempt: Attempt) async {
    let origin = ContinuousClock.now
    let period = Duration.milliseconds(16)
    while !Task.isCancelled, recordingAttempt == attempt {
      let elapsed = origin.duration(to: .now)
      sample(at: elapsed, for: attempt)
      let next = origin + period * (Int(elapsed / period) + 1)
      do {
        try await Task.sleep(until: next, clock: .continuous)
      } catch { return }
    }
  }

  /// Interpolate a rolling envelope. Only whole seconds enter the observed state machine.
  func sample(at elapsed: Duration, for attempt: Attempt) {
    guard recordingAttempt == attempt, elapsed >= .zero else { return }
    let seconds = Int(elapsed.components.seconds)
    let fraction = Double(elapsed.components.attoseconds) / 1e18
    let position = (Double(seconds % LiveBars.capacity) + fraction) * 9
    let offset = Int(position)
    let blend = Float(position - Double(offset))
    for i in samples.indices {
      let a = Self.envelope[(i + offset) % LiveBars.capacity]
      let b = Self.envelope[(i + offset + 1) % LiveBars.capacity]
      samples[i] = a + (b - a) * blend
    }
    applyAudioSample(levels: samples)
    if seconds > elapsedSeconds { send(.tick(attempt, seconds)) }
  }

  private func send(_ event: Dictation.Event) {
    withAnimation(.snappy(duration: 0.22)) {
      let effects = dictation.send(event)
      effects.forEachEffect { applyAudioSample(levels: $0.levels) }
    }
  }

  func holdToTalk(pressed: Bool) {
    send(pressed ? .press : .release)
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
      let pressed: Bool
      switch event {
      case .pressed:
        panelController.show(id: "voice-hud")
        pressed = true
      case .released:
        pressed = false
      case .triggered:
        panelController.toggle(id: "voice-hud")
        return
      }
      Task { @AppActor [weak self] in self?.holdToTalk(pressed: pressed) }
    }
  }
}
