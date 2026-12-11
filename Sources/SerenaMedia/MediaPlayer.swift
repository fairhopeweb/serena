public import SerenaCore
public import SerenaRender
import Synchronization

// MARK: - Thumbnail Generator

/// Single bounded RGBA8 thumbnail extracted at a requested timestamp.
public struct ThumbnailResult: Sendable, Equatable {
  public let timestampSeconds: Double
  public let framebuffer: RGBA8Framebuffer

  public init(timestampSeconds: Double, framebuffer: RGBA8Framebuffer) {
    self.timestampSeconds = timestampSeconds
    self.framebuffer = framebuffer
  }
}

/// Generates bounded `RGBA8Framebuffer` thumbnails from a `VideoFrameSource` or local media file.
public enum ThumbnailGenerator {
  public static func generate(
    from source: any VideoFrameSource,
    at timestamps: [Double],
    maxWidth: Int = 320,
    maxHeight: Int = 180
  ) -> [ThumbnailResult] {
    let clampedW = min(max(maxWidth, 1), MacMediaBridge.maxVideoDimension)
    let clampedH = min(max(maxHeight, 1), MacMediaBridge.maxVideoDimension)
    var results: [ThumbnailResult] = []
    results.reserveCapacity(timestamps.count)
    for ts in timestamps {
      guard ts.isFinite else { continue }
      let clamped = min(max(ts, 0.0), max(source.durationSeconds, 0.0))
      if let frame = source.frame(at: clamped, maxWidth: clampedW, maxHeight: clampedH) {
        results.append(ThumbnailResult(timestampSeconds: clamped, framebuffer: frame))
      }
    }
    return results
  }

  public static func generate(
    fromFile path: String,
    at timestamps: [Double],
    maxWidth: Int = 320,
    maxHeight: Int = 180
  ) -> [ThumbnailResult] {
    guard MacMediaBridge.isAvailable, !path.isEmpty else { return [] }
    let clampedW = min(max(maxWidth, 1), MacMediaBridge.maxVideoDimension)
    let clampedH = min(max(maxHeight, 1), MacMediaBridge.maxVideoDimension)
    var results: [ThumbnailResult] = []
    results.reserveCapacity(timestamps.count)
    for ts in timestamps {
      guard ts.isFinite, ts >= 0.0 else { continue }
      if let extracted = MacMediaBridge.extractVideoFrameRGBA(
        at: path,
        timeSeconds: ts,
        maxWidth: clampedW,
        maxHeight: clampedH
      ) {
        results.append(
          ThumbnailResult(
            timestampSeconds: extracted.timestampSeconds,
            framebuffer: extracted.framebuffer
          )
        )
      }
    }
    return results
  }
}

// MARK: - MediaPlayer

/// Thread-safe cross-platform audio/video player backed by `MediaPlayerMachine`,
/// `VideoFrameSource`, `AudioClip`, and zero-commit 120 Hz `LiveBars` / `Live<Float>` telemetry.
public final class MediaPlayer: Sendable {
  private struct CachedFrame: Sendable {
    var frameIndex: Int
    var maxWidth: Int
    var maxHeight: Int
    var framebuffer: RGBA8Framebuffer
  }

  private struct InternalState: Sendable {
    var machine: MediaPlayerMachineState
    var sequence: AttemptSequence = AttemptSequence()
    var videoSource: (any VideoFrameSource)?
    var audioClip: AudioClip?
    var analyzer: AudioSpectrumAnalyzer
    var lastMeter: AudioMeterSnapshot = .silent
    var cachedFrame: CachedFrame?
    var loadGeneration: UInt64 = 0
  }

  /// 16-band real-time audio spectrum feed updated directly on playback ticks.
  public let liveBars: LiveBars
  /// Normalized playback progress (`0...1`) updated directly on playback ticks.
  public let liveProgress: Live<Float>

  private let lock: Mutex<InternalState>

  public init(
    videoSource: (any VideoFrameSource)? = nil,
    audioClip: AudioClip? = nil,
    spec: MediaPlaybackSpec = MediaPlaybackSpec(),
    liveBars: LiveBars = LiveBars()
  ) {
    let duration = max(videoSource?.durationSeconds ?? 0.0, audioClip?.durationSeconds ?? 0.0)
    let initialPhase: MediaPlayerState = (videoSource != nil || audioClip != nil) ? .ready : .idle
    let sampleRate = audioClip?.sampleRate ?? 44_100
    self.liveBars = liveBars
    self.liveProgress = Live<Float>(0.0)
    self.lock = Mutex(
      InternalState(
        machine: MediaPlayerMachineState(
          phase: initialPhase,
          durationSeconds: duration,
          currentTimeSeconds: 0.0,
          spec: spec
        ),
        videoSource: videoSource,
        audioClip: audioClip,
        analyzer: AudioSpectrumAnalyzer(sampleRate: sampleRate, smoothing: 0.0)
      )
    )
  }

  public var state: MediaPlayerState { lock.withLock { $0.machine.phase } }
  public var currentTimeSeconds: Double { lock.withLock { $0.machine.currentTimeSeconds } }
  public var durationSeconds: Double { lock.withLock { $0.machine.durationSeconds } }
  public var spec: MediaPlaybackSpec { lock.withLock { $0.machine.spec } }
  public var lastMeterSnapshot: AudioMeterSnapshot { lock.withLock { $0.lastMeter } }

  public var progress: Float {
    lock.withLock { Self.computeProgress($0.machine) }
  }

  /// Starts an `Attempt`-fenced media load transition into `.loading`.
  public func beginLoad() -> Attempt {
    let attempt = lock.withLock { current -> Attempt in
      _ = MediaPlayerMachine.step(
        state: &current.machine,
        sequence: &current.sequence,
        event: .beginLoad
      )
      current.cachedFrame = nil
      current.loadGeneration &+= 1
      return current.machine.activeLoadAttempt ?? current.sequence.current
    }
    liveBars.set(InlineArray(repeating: 0.0))
    liveProgress.set(0.0)
    return attempt
  }

  /// Completes a pending load if `attempt` matches the active load token.
  @discardableResult
  public func completeLoad(
    attempt: Attempt,
    videoSource: (any VideoFrameSource)?,
    audioClip: AudioClip?
  ) -> Bool {
    let duration = max(videoSource?.durationSeconds ?? 0.0, audioClip?.durationSeconds ?? 0.0)
    let applied = lock.withLock { current -> Bool in
      let effects = MediaPlayerMachine.step(
        state: &current.machine,
        sequence: &current.sequence,
        event: .finishLoad(attempt: attempt, durationSeconds: duration)
      )
      guard !effects.isEmpty else { return false }
      current.videoSource = videoSource
      current.audioClip = audioClip
      current.analyzer = AudioSpectrumAnalyzer(
        sampleRate: audioClip?.sampleRate ?? 44_100,
        smoothing: 0.0
      )
      current.cachedFrame = nil
      current.loadGeneration &+= 1
      current.lastMeter = .silent
      return true
    }
    if applied {
      liveBars.set(InlineArray(repeating: 0.0))
      liveProgress.set(0.0)
    }
    return applied
  }

  /// Fails a pending load if `attempt` matches the active load token.
  @discardableResult
  public func failLoad(attempt: Attempt, reason: String) -> Bool {
    let applied = lock.withLock { current -> Bool in
      let effects = MediaPlayerMachine.step(
        state: &current.machine,
        sequence: &current.sequence,
        event: .failLoad(attempt: attempt, reason: reason)
      )
      if !effects.isEmpty {
        current.cachedFrame = nil
        current.loadGeneration &+= 1
      }
      return !effects.isEmpty
    }
    if applied {
      liveBars.set(InlineArray(repeating: 0.0))
    }
    return applied
  }

  public func updateSpec(_ newSpec: MediaPlaybackSpec) {
    let shouldClear = lock.withLock { current -> Bool in
      _ = MediaPlayerMachine.step(
        state: &current.machine,
        sequence: &current.sequence,
        event: .updateSpec(newSpec)
      )
      return newSpec.isMuted || newSpec.volume <= 0.0
    }
    if shouldClear {
      liveBars.set(InlineArray(repeating: 0.0))
    }
  }

  @discardableResult
  public func play() -> Bool {
    let result = lock.withLock { current -> (changed: Bool, progress: Float) in
      let effects = MediaPlayerMachine.step(
        state: &current.machine,
        sequence: &current.sequence,
        event: .play
      )
      return (!effects.isEmpty, Self.computeProgress(current.machine))
    }
    if result.changed {
      liveProgress.set(result.progress)
    }
    return result.changed
  }

  @discardableResult
  public func pause() -> Bool {
    let changed = lock.withLock { current -> Bool in
      let effects = MediaPlayerMachine.step(
        state: &current.machine,
        sequence: &current.sequence,
        event: .pause
      )
      if !effects.isEmpty {
        current.lastMeter = .silent
      }
      return !effects.isEmpty
    }
    if changed {
      liveBars.set(InlineArray(repeating: 0.0))
    }
    return changed
  }

  @discardableResult
  public func stop() -> Bool {
    let changed = lock.withLock { current -> Bool in
      let effects = MediaPlayerMachine.step(
        state: &current.machine,
        sequence: &current.sequence,
        event: .stop
      )
      if !effects.isEmpty {
        current.cachedFrame = nil
        current.lastMeter = .silent
      }
      return !effects.isEmpty
    }
    if changed {
      liveBars.set(InlineArray(repeating: 0.0))
      liveProgress.set(0.0)
    }
    return changed
  }

  @discardableResult
  public func seek(to timeSeconds: Double) -> Bool {
    let result = lock.withLock { current -> (changed: Bool, progress: Float) in
      let effects = MediaPlayerMachine.step(
        state: &current.machine,
        sequence: &current.sequence,
        event: .seek(timeSeconds)
      )
      if !effects.isEmpty {
        current.cachedFrame = nil
      }
      return (!effects.isEmpty, Self.computeProgress(current.machine))
    }
    if result.changed {
      liveProgress.set(result.progress)
    }
    return result.changed
  }

  /// Advances playback by `deltaSeconds`, updating `liveProgress` and real-time `liveBars`.
  @discardableResult
  public func advance(by deltaSeconds: Double) -> MediaPlayerState {
    let outcome = lock.withLock {
      current -> (
        phase: MediaPlayerState,
        progress: Float,
        bands: InlineArray<16, Float>,
        clearBars: Bool
      ) in
      _ = MediaPlayerMachine.step(
        state: &current.machine,
        sequence: &current.sequence,
        event: .advance(deltaSeconds)
      )
      let prog = Self.computeProgress(current.machine)
      if current.machine.phase == .playing,
        let clip = current.audioClip,
        current.machine.spec.effectiveGain > 0.0
      {
        let frameOffset = Self.clampedFrameIndex(
          timeSeconds: current.machine.currentTimeSeconds,
          rate: Double(clip.sampleRate),
          maxIndex: clip.frameCount
        )
        let meter = current.analyzer.analyze(
          clip: clip,
          atFrameOffset: frameOffset,
          frameCount: AudioSpectrumAnalyzer.fftSize,
          gain: current.machine.spec.effectiveGain,
          into: nil
        )
        current.lastMeter = meter
        return (current.machine.phase, prog, meter.bands, false)
      }
      current.lastMeter = .silent
      return (current.machine.phase, prog, InlineArray(repeating: 0.0), true)
    }
    liveProgress.set(outcome.progress)
    if outcome.clearBars {
      liveBars.set(InlineArray(repeating: 0.0))
    } else {
      liveBars.set(outcome.bands)
    }
    return outcome.phase
  }

  /// Returns the bounded RGBA8 video frame at `currentTimeSeconds`, cached by frame index.
  public func currentFrame(maxWidth: Int = 1_920, maxHeight: Int = 1_080) -> RGBA8Framebuffer? {
    let clampedW = min(max(maxWidth, 1), MacMediaBridge.maxVideoDimension)
    let clampedH = min(max(maxHeight, 1), MacMediaBridge.maxVideoDimension)
    let lookup = lock.withLock {
      current -> (
        cached: RGBA8Framebuffer?,
        source: (any VideoFrameSource)?,
        time: Double,
        idx: Int,
        generation: UInt64
      ) in
      guard let source = current.videoSource else { return (nil, nil, 0.0, -1, 0) }
      let time = current.machine.currentTimeSeconds
      let idx = Self.clampedFrameIndex(
        timeSeconds: time,
        rate: source.frameRate,
        maxIndex: Int.max / 2
      )
      if let cached = current.cachedFrame,
        cached.frameIndex == idx,
        cached.maxWidth == clampedW,
        cached.maxHeight == clampedH
      {
        return (cached.framebuffer, nil, time, idx, current.loadGeneration)
      }
      return (nil, source, time, idx, current.loadGeneration)
    }
    if let hit = lookup.cached {
      return hit
    }
    guard let source = lookup.source,
      let decoded = source.frame(at: lookup.time, maxWidth: clampedW, maxHeight: clampedH)
    else {
      return nil
    }
    lock.withLock { current in
      guard current.loadGeneration == lookup.generation else { return }
      current.cachedFrame = CachedFrame(
        frameIndex: lookup.idx,
        maxWidth: clampedW,
        maxHeight: clampedH,
        framebuffer: decoded
      )
    }
    return decoded
  }

  /// Extracts a bounded thumbnail at `timeSeconds` from this player's active `VideoFrameSource`.
  public func extractThumbnail(
    at timeSeconds: Double,
    maxSize: (width: Int, height: Int) = (320, 180)
  ) -> RGBA8Framebuffer? {
    let source = lock.withLock { $0.videoSource }
    guard let source else { return nil }
    return ThumbnailGenerator.generate(
      from: source,
      at: [timeSeconds],
      maxWidth: maxSize.width,
      maxHeight: maxSize.height
    ).first?.framebuffer
  }
}

extension MediaPlayer {
  internal static func computeProgress(_ machine: MediaPlayerMachineState) -> Float {
    guard machine.durationSeconds > 0.0 else { return 0.0 }
    return Float(min(max(machine.currentTimeSeconds / machine.durationSeconds, 0.0), 1.0))
  }

  internal static func clampedFrameIndex(
    timeSeconds: Double,
    rate: Double,
    maxIndex: Int
  ) -> Int {
    guard timeSeconds.isFinite, rate.isFinite, timeSeconds > 0.0, rate > 0.0, maxIndex > 0 else {
      return 0
    }
    let raw = (timeSeconds * rate).rounded(.down)
    let cap = Double(maxIndex)
    return Int(raw.isFinite ? min(max(raw, 0.0), cap) : cap)
  }
}
