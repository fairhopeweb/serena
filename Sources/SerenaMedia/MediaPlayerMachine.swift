public import SerenaCore
public import SerenaRender

/// Lifecycle phase of a `MediaPlayer`.
public enum MediaPlayerState: Sendable, Equatable {
  case idle
  case loading
  case ready
  case playing
  case paused
  case ended
  case failed(String)
}

/// Playback rate, looping, volume, and mute configuration for `MediaPlayer`.
public struct MediaPlaybackSpec: Sendable, Equatable {
  public var rate: Float
  public var isLooping: Bool
  public var volume: Float
  public var isMuted: Bool

  public init(
    rate: Float = 1.0,
    isLooping: Bool = false,
    volume: Float = 1.0,
    isMuted: Bool = false
  ) {
    self.rate = rate.isFinite ? min(max(rate, 0.1), 8.0) : 1.0
    self.isLooping = isLooping
    self.volume = volume.isFinite ? min(max(volume, 0.0), 1.0) : 1.0
    self.isMuted = isMuted
  }

  /// Effective linear audio output gain (`0` when muted).
  public var effectiveGain: Float {
    isMuted ? 0.0 : volume
  }
}

/// Abstract decoded video frame provider implemented by hardware and deterministic sources.
public protocol VideoFrameSource: Sendable {
  var durationSeconds: Double { get }
  var frameRate: Double { get }
  var naturalSize: (width: Int, height: Int) { get }
  func frame(at timeSeconds: Double, maxWidth: Int, maxHeight: Int) -> RGBA8Framebuffer?
}

/// Deterministic animated RGBA8 video frame source for headless, Linux, and CI playback.
public struct SyntheticVideoFrameSource: VideoFrameSource, Sendable, Equatable {
  public let width: Int
  public let height: Int
  public let durationSeconds: Double
  public let frameRate: Double
  public let seed: UInt32

  public var naturalSize: (width: Int, height: Int) {
    (width: width, height: height)
  }

  public init(
    width: Int = 320,
    height: Int = 180,
    durationSeconds: Double = 10.0,
    frameRate: Double = 30.0,
    seed: UInt32 = 0x5345_524E
  ) {
    self.width = min(max(width, 1), MacMediaBridge.maxVideoDimension)
    self.height = min(max(height, 1), MacMediaBridge.maxVideoDimension)
    self.durationSeconds = durationSeconds.isFinite ? max(durationSeconds, 0.0) : 0.0
    self.frameRate = frameRate.isFinite ? min(max(frameRate, 1.0), 240.0) : 30.0
    self.seed = seed
  }

  public func frame(at timeSeconds: Double, maxWidth: Int, maxHeight: Int) -> RGBA8Framebuffer? {
    guard timeSeconds.isFinite, maxWidth > 0, maxHeight > 0 else { return nil }
    let clampedTime = min(max(timeSeconds, 0.0), max(durationSeconds, 0.0))
    let (outW, outH) = Self.fitSize(
      srcW: width,
      srcH: height,
      maxW: min(maxWidth, MacMediaBridge.maxVideoDimension),
      maxH: min(maxHeight, MacMediaBridge.maxVideoDimension)
    )
    let rawIndex = (clampedTime * frameRate).rounded(.down)
    let maxIndex = Double(Int.max / 2)
    let safeIndex = rawIndex.isFinite ? min(max(rawIndex, 0.0), maxIndex) : maxIndex
    let frameIndex = Int(safeIndex)
    let progress = durationSeconds > 0.0 ? Float(clampedTime / durationSeconds) : 0.0
    let phase = UInt8(((frameIndex & 0xFF) * 11 + Int(seed & 0xFF)) & 0xFF)
    var bytes = [UInt8](repeating: 255, count: outW * outH * 4)
    let barY = max(outH - max(outH / 10, 2), 0)
    let progressX = Int((Float(outW) * min(max(progress, 0.0), 1.0)).rounded())
    for y in 0..<outH {
      let gradY = outH > 1 ? (y * 255) / (outH - 1) : 0
      for x in 0..<outW {
        let offset = (y * outW + x) * 4
        if y >= barY {
          let active = x < progressX
          bytes[offset] = active ? 245 : 42
          bytes[offset + 1] = active ? 158 : 48
          bytes[offset + 2] = active ? 11 : 60
          bytes[offset + 3] = 255
        } else {
          let gradX = outW > 1 ? (x * 255) / (outW - 1) : 0
          bytes[offset] = UInt8((gradX &+ Int(phase)) & 0xFF)
          bytes[offset + 1] = UInt8((gradY &+ Int(phase >> 1)) & 0xFF)
          bytes[offset + 2] = UInt8(((gradX ^ gradY) &+ Int(seed & 0x3F)) & 0xFF)
          bytes[offset + 3] = 255
        }
      }
    }
    return RGBA8Framebuffer(width: outW, height: outH, bytes: bytes)
  }

  internal static func fitSize(srcW: Int, srcH: Int, maxW: Int, maxH: Int) -> (Int, Int) {
    let scale = min(Double(maxW) / Double(srcW), Double(maxH) / Double(srcH))
    if scale >= 1.0 {
      return (min(srcW, maxW), min(srcH, maxH))
    }
    let w = min(max(Int((Double(srcW) * scale).rounded()), 1), maxW)
    let h = min(max(Int((Double(srcH) * scale).rounded()), 1), maxH)
    return (w, h)
  }
}

/// Hardware macOS video frame source backed by `MacMediaBridge` (`AVFoundation`).
public struct MacVideoFrameSource: VideoFrameSource, Sendable, Equatable {
  public let path: String
  public let info: MediaFileInfo

  public var durationSeconds: Double { info.durationSeconds }
  public var frameRate: Double { info.videoFPS > 0.0 ? Double(info.videoFPS) : 30.0 }
  public var naturalSize: (width: Int, height: Int) { (info.videoWidth, info.videoHeight) }

  public init?(path: String) {
    guard MacMediaBridge.isAvailable, let probed = MacMediaBridge.probeFile(at: path),
      probed.hasVideo
    else {
      return nil
    }
    self.path = path
    self.info = probed
  }

  public func frame(at timeSeconds: Double, maxWidth: Int, maxHeight: Int) -> RGBA8Framebuffer? {
    guard timeSeconds.isFinite else { return nil }
    let clamped = min(max(timeSeconds, 0.0), max(durationSeconds, 0.0))
    return MacMediaBridge.extractVideoFrameRGBA(
      at: path,
      timeSeconds: clamped,
      maxWidth: maxWidth,
      maxHeight: maxHeight
    )?.framebuffer
  }
}

// MARK: - MediaPlayer State Machine

/// Pure state held by `MediaPlayerMachine`.
public struct MediaPlayerMachineState: Sendable, Equatable {
  public var phase: MediaPlayerState
  public var durationSeconds: Double
  public var currentTimeSeconds: Double
  public var spec: MediaPlaybackSpec
  public var activeLoadAttempt: Attempt?
  public var playbackAttempt: Attempt?

  public init(
    phase: MediaPlayerState = .idle,
    durationSeconds: Double = 0.0,
    currentTimeSeconds: Double = 0.0,
    spec: MediaPlaybackSpec = MediaPlaybackSpec(),
    activeLoadAttempt: Attempt? = nil,
    playbackAttempt: Attempt? = nil
  ) {
    self.phase = phase
    self.durationSeconds = durationSeconds.isFinite ? max(durationSeconds, 0.0) : 0.0
    self.currentTimeSeconds = currentTimeSeconds.isFinite ? max(currentTimeSeconds, 0.0) : 0.0
    self.spec = spec
    self.activeLoadAttempt = activeLoadAttempt
    self.playbackAttempt = playbackAttempt
  }
}

/// Input events processed by `MediaPlayerMachine`.
public enum MediaPlayerEvent: Sendable, Equatable {
  case beginLoad
  case finishLoad(attempt: Attempt, durationSeconds: Double)
  case failLoad(attempt: Attempt, reason: String)
  case play
  case pause
  case stop
  case seek(Double)
  case advance(Double)
  case updateSpec(MediaPlaybackSpec)
}

/// Effects emitted by `MediaPlayerMachine`.
public enum MediaPlayerEffect: Sendable, Equatable {
  case loadStarted(Attempt)
  case stateChanged(MediaPlayerState)
  case seeked(Double)
  case looped
}

/// `Attempt`-fenced state machine governing `MediaPlayer` loading, transport, seeking, and looping.
public enum MediaPlayerMachine: StateMachine {
  public static func step(
    state: inout MediaPlayerMachineState,
    sequence: inout AttemptSequence,
    event: MediaPlayerEvent
  ) -> Effects<MediaPlayerEffect> {
    switch event {
    case .beginLoad:
      let attempt = sequence.next()
      state.phase = .loading
      state.activeLoadAttempt = attempt
      state.playbackAttempt = nil
      return .two(.loadStarted(attempt), .stateChanged(.loading))
    case .finishLoad(let attempt, let duration):
      return finishLoad(state: &state, attempt: attempt, duration: duration)
    case .failLoad(let attempt, let reason):
      guard state.phase == .loading && state.activeLoadAttempt == attempt else { return .none }
      state.activeLoadAttempt = nil
      state.playbackAttempt = nil
      state.phase = .failed(reason)
      return .one(.stateChanged(.failed(reason)))
    case .play:
      return stepPlay(state: &state, sequence: &sequence)
    case .pause:
      guard state.phase == .playing else { return .none }
      state.phase = .paused
      return .one(.stateChanged(.paused))
    case .stop:
      return stepStop(state: &state)
    case .seek(let target):
      return stepSeek(state: &state, target: target)
    case .advance(let delta):
      return stepAdvance(state: &state, delta: delta)
    case .updateSpec(let newSpec):
      state.spec = newSpec
      return .none
    }
  }

  private static func finishLoad(
    state: inout MediaPlayerMachineState,
    attempt: Attempt,
    duration: Double
  ) -> Effects<MediaPlayerEffect> {
    guard state.phase == .loading && state.activeLoadAttempt == attempt else { return .none }
    state.activeLoadAttempt = nil
    state.durationSeconds = duration.isFinite ? max(duration, 0.0) : 0.0
    state.currentTimeSeconds = 0.0
    state.phase = .ready
    return .one(.stateChanged(.ready))
  }

  private static func stepPlay(
    state: inout MediaPlayerMachineState,
    sequence: inout AttemptSequence
  ) -> Effects<MediaPlayerEffect> {
    switch state.phase {
    case .ready, .paused:
      state.playbackAttempt = sequence.next()
      state.phase = .playing
      return .one(.stateChanged(.playing))
    case .ended:
      state.currentTimeSeconds = 0.0
      state.playbackAttempt = sequence.next()
      state.phase = .playing
      return .two(.seeked(0.0), .stateChanged(.playing))
    case .idle, .loading, .playing, .failed:
      return .none
    }
  }

  private static func stepStop(
    state: inout MediaPlayerMachineState
  ) -> Effects<MediaPlayerEffect> {
    switch state.phase {
    case .ready, .playing, .paused, .ended:
      state.currentTimeSeconds = 0.0
      state.playbackAttempt = nil
      state.phase = .ready
      return .two(.seeked(0.0), .stateChanged(.ready))
    case .idle, .loading, .failed:
      return .none
    }
  }

  private static func stepSeek(
    state: inout MediaPlayerMachineState,
    target: Double
  ) -> Effects<MediaPlayerEffect> {
    guard target.isFinite else { return .none }
    switch state.phase {
    case .ready, .playing, .paused, .ended:
      let clamped = min(max(target, 0.0), state.durationSeconds)
      state.currentTimeSeconds = clamped
      if state.phase == .ended && clamped < state.durationSeconds {
        state.phase = .paused
        return .two(.seeked(clamped), .stateChanged(.paused))
      }
      return .one(.seeked(clamped))
    case .idle, .loading, .failed:
      return .none
    }
  }

  private static func stepAdvance(
    state: inout MediaPlayerMachineState,
    delta: Double
  ) -> Effects<MediaPlayerEffect> {
    guard state.phase == .playing, delta.isFinite, delta > 0.0 else { return .none }
    let scaled = delta * Double(state.spec.rate)
    let nextTime = state.currentTimeSeconds + scaled
    if !scaled.isFinite || !nextTime.isFinite {
      guard state.durationSeconds > 0.0 else { return .none }
      if state.spec.isLooping {
        state.currentTimeSeconds = 0.0
        return .one(.looped)
      }
      state.currentTimeSeconds = state.durationSeconds
      state.playbackAttempt = nil
      state.phase = .ended
      return .one(.stateChanged(.ended))
    }
    if state.durationSeconds > 0.0 && nextTime >= state.durationSeconds {
      if state.spec.isLooping {
        let wrapped = nextTime.truncatingRemainder(dividingBy: state.durationSeconds)
        state.currentTimeSeconds = wrapped.isFinite ? max(wrapped, 0.0) : 0.0
        return .one(.looped)
      }
      state.currentTimeSeconds = state.durationSeconds
      state.playbackAttempt = nil
      state.phase = .ended
      return .one(.stateChanged(.ended))
    }
    state.currentTimeSeconds = nextTime
    return .none
  }
}
