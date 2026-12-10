public import SerenaCore
import Synchronization

/// Energy thresholds and echo-suppression ratios governing duplex voice activity detection.
public struct VADConfiguration: Sendable, Equatable {
  public var speechThresholdRMS: Float
  public var silenceThresholdRMS: Float
  public var echoSuppressionRatio: Float
  public var hangoverFrames: Int

  public init(
    speechThresholdRMS: Float = 0.05,
    silenceThresholdRMS: Float = 0.02,
    echoSuppressionRatio: Float = 1.5,
    hangoverFrames: Int = 3
  ) {
    let speech = speechThresholdRMS.isFinite ? min(max(speechThresholdRMS, 0.001), 1.0) : 0.05
    let silence = silenceThresholdRMS.isFinite ? min(max(silenceThresholdRMS, 0.0), speech) : 0.02
    self.speechThresholdRMS = speech
    self.silenceThresholdRMS = silence
    self.echoSuppressionRatio =
      echoSuppressionRatio.isFinite ? min(max(echoSuppressionRatio, 0.0), 10.0) : 1.5
    self.hangoverFrames = max(hangoverFrames, 0)
  }
}

/// High-level duplex voice session phase.
@frozen
public enum VoiceActivityPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case idle = 0
  case listening = 1
  case speaking = 2
  case playbackOnly = 3
  case duplexBargeIn = 4
}

/// Explicit duplex voice session state coordinating simultaneous playback, mic capture, and
/// echo-aware VAD energy thresholding.
public struct VoiceSessionState: Sendable, Equatable {
  public var phase: VoiceActivityPhase
  public var isPlaybackActive: Bool
  public var isCaptureActive: Bool
  public var micRMS: Float
  public var playbackRMS: Float
  public var effectiveThresholdRMS: Float
  public var isSpeechDetected: Bool
  public var isEchoSuppressed: Bool
  public var hangoverRemaining: Int
  public var speechTriggerCount: UInt64
  public var bargeInCount: UInt64
  public var activeAttempt: Attempt?

  public init(
    phase: VoiceActivityPhase = .idle,
    isPlaybackActive: Bool = false,
    isCaptureActive: Bool = false,
    micRMS: Float = 0.0,
    playbackRMS: Float = 0.0,
    effectiveThresholdRMS: Float = 0.05,
    isSpeechDetected: Bool = false,
    isEchoSuppressed: Bool = false,
    hangoverRemaining: Int = 0,
    speechTriggerCount: UInt64 = 0,
    bargeInCount: UInt64 = 0,
    activeAttempt: Attempt? = nil
  ) {
    self.phase = phase
    self.isPlaybackActive = isPlaybackActive
    self.isCaptureActive = isCaptureActive
    self.micRMS = micRMS
    self.playbackRMS = playbackRMS
    self.effectiveThresholdRMS = effectiveThresholdRMS
    self.isSpeechDetected = isSpeechDetected
    self.isEchoSuppressed = isEchoSuppressed
    self.hangoverRemaining = hangoverRemaining
    self.speechTriggerCount = speechTriggerCount
    self.bargeInCount = bargeInCount
    self.activeAttempt = activeAttempt
  }
}

/// Events processed by `VoiceSessionMachine`.
public enum VoiceSessionEvent: Sendable, Equatable {
  case startCapture
  case stopCapture
  case startPlayback
  case stopPlayback
  case audioLevels(micRMS: Float, playbackRMS: Float, config: VADConfiguration)
}

/// Effects emitted by `VoiceSessionMachine`.
public enum VoiceSessionEffect: Sendable, Equatable {
  case speechStarted
  case speechEnded
  case bargeInDetected
  case echoSuppressed
}

/// Pure `StateMachine` coordinating simultaneous audio playback and microphone capture with
/// hysteresis VAD and speaker-echo energy thresholding.
public enum VoiceSessionMachine: StateMachine {
  public static func step(
    state: inout VoiceSessionState,
    sequence: inout AttemptSequence,
    event: VoiceSessionEvent
  ) -> Effects<VoiceSessionEffect> {
    switch event {
    case .startCapture:
      state.isCaptureActive = true
      state.activeAttempt = sequence.next()
      state.phase = .listening
      return .none

    case .stopCapture:
      let wasSpeaking = state.isSpeechDetected
      state.isCaptureActive = false
      state.micRMS = 0.0
      state.isSpeechDetected = false
      state.isEchoSuppressed = false
      state.hangoverRemaining = 0
      state.phase = state.isPlaybackActive ? .playbackOnly : .idle
      return wasSpeaking ? .one(.speechEnded) : .none

    case .startPlayback:
      state.isPlaybackActive = true
      if !state.isCaptureActive {
        state.phase = .playbackOnly
      }
      return .none

    case .stopPlayback:
      state.isPlaybackActive = false
      state.playbackRMS = 0.0
      state.isEchoSuppressed = false
      if !state.isCaptureActive {
        state.phase = .idle
      } else if state.phase == .duplexBargeIn {
        state.phase = .speaking
      }
      return .none

    case .audioLevels(let rawMic, let rawPlayback, let config):
      return stepAudioLevels(
        state: &state,
        rawMic: rawMic,
        rawPlayback: rawPlayback,
        config: config
      )
    }
  }

  private static func stepAudioLevels(
    state: inout VoiceSessionState,
    rawMic: Float,
    rawPlayback: Float,
    config: VADConfiguration
  ) -> Effects<VoiceSessionEffect> {
    let mic = rawMic.isFinite ? min(max(rawMic, 0.0), 1.0) : 0.0
    let play =
      state.isPlaybackActive && rawPlayback.isFinite ? min(max(rawPlayback, 0.0), 1.0) : 0.0
    state.micRMS = mic
    state.playbackRMS = play
    guard state.isCaptureActive else {
      state.isSpeechDetected = false
      state.isEchoSuppressed = false
      state.phase = state.isPlaybackActive ? .playbackOnly : .idle
      return .none
    }

    let echoFloor = state.isPlaybackActive ? play * config.echoSuppressionRatio : 0.0
    let threshold = max(config.speechThresholdRMS, echoFloor)
    state.effectiveThresholdRMS = threshold

    if state.isPlaybackActive && mic >= config.speechThresholdRMS && mic < threshold {
      state.isEchoSuppressed = true
      if !state.isSpeechDetected {
        state.phase = .listening
        return .one(.echoSuppressed)
      }
    } else {
      state.isEchoSuppressed = false
    }

    if mic >= threshold {
      return enterSpeaking(state: &state, config: config)
    }
    return stepSilenceRelease(state: &state, mic: mic, echoFloor: echoFloor, config: config)
  }

  private static func enterSpeaking(
    state: inout VoiceSessionState,
    config: VADConfiguration
  ) -> Effects<VoiceSessionEffect> {
    let wasSpeaking = state.isSpeechDetected
    state.isSpeechDetected = true
    state.hangoverRemaining = config.hangoverFrames
    if state.isPlaybackActive {
      let wasBargeIn = state.phase == .duplexBargeIn
      state.phase = .duplexBargeIn
      if !wasBargeIn {
        state.bargeInCount &+= 1
        state.speechTriggerCount &+= wasSpeaking ? 0 : 1
        return wasSpeaking ? .one(.bargeInDetected) : .two(.speechStarted, .bargeInDetected)
      }
      return .none
    }
    state.phase = .speaking
    if !wasSpeaking {
      state.speechTriggerCount &+= 1
      return .one(.speechStarted)
    }
    return .none
  }

  private static func stepSilenceRelease(
    state: inout VoiceSessionState,
    mic: Float,
    echoFloor: Float,
    config: VADConfiguration
  ) -> Effects<VoiceSessionEffect> {
    guard state.isSpeechDetected else { return .none }
    let releaseThreshold = max(config.silenceThresholdRMS, echoFloor * 0.5)
    guard mic < releaseThreshold else { return .none }
    if state.hangoverRemaining > 0 {
      state.hangoverRemaining -= 1
      return .none
    }
    state.isSpeechDetected = false
    state.phase = .listening
    return .one(.speechEnded)
  }
}

/// Thread-safe duplex coordinator wiring `MediaPlayer`, `AudioRecorder`, and `VoiceSessionMachine`.
public final class DuplexVoiceSession: Sendable {
  private struct InternalState: Sendable {
    var session: VoiceSessionState = VoiceSessionState()
    var sequence: AttemptSequence = AttemptSequence()
    var config: VADConfiguration
  }

  public let player: MediaPlayer
  public let recorder: AudioRecorder
  private let lock: Mutex<InternalState>

  public init(
    player: MediaPlayer,
    recorder: AudioRecorder,
    configuration: VADConfiguration = VADConfiguration()
  ) {
    self.player = player
    self.recorder = recorder
    self.lock = Mutex(InternalState(config: configuration))
  }

  public var state: VoiceSessionState { lock.withLock { $0.session } }

  @discardableResult
  public func startCapture() -> Bool {
    guard recorder.start() else { return false }
    lock.withLock { current in
      _ = VoiceSessionMachine.step(
        state: &current.session,
        sequence: &current.sequence,
        event: .startCapture
      )
    }
    return true
  }

  @discardableResult
  public func stopCapture() -> Bool {
    guard recorder.stop() else { return false }
    lock.withLock { current in
      _ = VoiceSessionMachine.step(
        state: &current.session,
        sequence: &current.sequence,
        event: .stopCapture
      )
    }
    return true
  }

  @discardableResult
  public func startPlayback() -> Bool {
    guard player.play() else { return false }
    lock.withLock { current in
      _ = VoiceSessionMachine.step(
        state: &current.session,
        sequence: &current.sequence,
        event: .startPlayback
      )
    }
    return true
  }

  @discardableResult
  public func stopPlayback() -> Bool {
    _ = player.pause()
    return lock.withLock { current in
      guard current.session.isPlaybackActive else { return false }
      _ = VoiceSessionMachine.step(
        state: &current.session,
        sequence: &current.sequence,
        event: .stopPlayback
      )
      return true
    }
  }

  /// Evaluates the latest mic and playback RMS levels through `VoiceSessionMachine`.
  @discardableResult
  public func evaluateCurrentLevels() -> Effects<VoiceSessionEffect> {
    let isPlaying = player.state == .playing
    let micRMS = recorder.lastMeterSnapshot.rms
    let playRMS = isPlaying ? player.lastMeterSnapshot.rms : 0.0
    return lock.withLock { current in
      if !isPlaying && current.session.isPlaybackActive {
        _ = VoiceSessionMachine.step(
          state: &current.session,
          sequence: &current.sequence,
          event: .stopPlayback
        )
      }
      return VoiceSessionMachine.step(
        state: &current.session,
        sequence: &current.sequence,
        event: .audioLevels(micRMS: micRMS, playbackRMS: playRMS, config: current.config)
      )
    }
  }
}
