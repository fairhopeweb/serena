public import SerenaCore
import Synchronization

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(ucrt)
  private import ucrt
#elseif canImport(WASILibc)
  private import WASILibc
#endif

/// Platform-independent PCM audio capture driver feeding interleaved Float32 chunks into
/// `AudioRecorder`.
public protocol AudioInputDriver: Sendable {
  var sampleRate: Int { get }
  var channelCount: Int { get }
  func start(onSamples: @escaping @Sendable ([Float]) -> Void) -> Bool
  func stop()
}

/// Deterministic mock microphone input driver for automated tests, CI, and headless voice sessions
/// without triggering OS microphone permission prompts.
public final class MockAudioInputDriver: AudioInputDriver, Sendable {
  private struct InternalState: Sendable {
    var isRunning: Bool = false
    var callback: (@Sendable ([Float]) -> Void)?
    var startCount: Int = 0
    var stopCount: Int = 0
  }

  public let sampleRate: Int
  public let channelCount: Int
  private let lock = Mutex(InternalState())

  public init(sampleRate: Int = 44_100, channelCount: Int = 1) {
    self.sampleRate = min(max(sampleRate, 8_000), AudioClip.maxSampleRate)
    self.channelCount = min(max(channelCount, 1), AudioClip.maxChannelCount)
  }

  public var isRunning: Bool { lock.withLock { $0.isRunning } }
  public var startCount: Int { lock.withLock { $0.startCount } }
  public var stopCount: Int { lock.withLock { $0.stopCount } }

  public func start(onSamples: @escaping @Sendable ([Float]) -> Void) -> Bool {
    lock.withLock { current in
      guard !current.isRunning else { return false }
      current.isRunning = true
      current.callback = onSamples
      current.startCount += 1
      return true
    }
  }

  public func stop() {
    lock.withLock { current in
      guard current.isRunning else { return }
      current.isRunning = false
      current.callback = nil
      current.stopCount += 1
    }
  }

  /// Pushes raw interleaved Float32 PCM samples into the active recorder callback.
  @discardableResult
  public func pushSamples(_ samples: [Float]) -> Bool {
    let cb = lock.withLock { current -> (@Sendable ([Float]) -> Void)? in
      current.isRunning ? current.callback : nil
    }
    guard let cb else { return false }
    cb(samples)
    return true
  }

  /// Synthesizes and delivers a deterministic sine-wave chunk while running.
  @discardableResult
  public func pushSineWave(
    frequencyHz: Double,
    frameCount: Int,
    amplitude: Float = 0.6,
    phaseOffsetFrames: Int = 0
  ) -> Bool {
    guard frameCount > 0 else { return false }
    let freq = frequencyHz.isFinite ? max(frequencyHz, 0.0) : 0.0
    let amp = amplitude.isFinite ? min(max(amplitude, 0.0), 1.0) : 0.0
    var chunk = [Float](repeating: 0.0, count: frameCount * channelCount)
    let omega = (2.0 * Double.pi * freq) / Double(sampleRate)
    for frame in 0..<frameCount {
      let value = Float(sin(omega * Double(frame + phaseOffsetFrames))) * amp
      let base = frame * channelCount
      for ch in 0..<channelCount {
        chunk[base + ch] = value
      }
    }
    return pushSamples(chunk)
  }

  /// Delivers a silent PCM chunk of `frameCount` frames while running.
  @discardableResult
  public func pushSilence(frameCount: Int) -> Bool {
    guard frameCount > 0 else { return false }
    return pushSamples([Float](repeating: 0.0, count: frameCount * channelCount))
  }
}

/// Lifecycle state of `AudioRecorder`.
@frozen
public enum AudioRecorderState: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case idle = 0
  case recording = 1
  case stopped = 2
}

/// Bounded circular-ring PCM audio recorder with zero-commit 16-band `LiveBars` metering.
public final class AudioRecorder: Sendable {
  private struct InternalState: Sendable {
    var phase: AudioRecorderState = .idle
    var ring: [Float]
    var writeCursor: Int = 0
    var count: Int = 0
    var droppedSamples: Int = 0
    var analyzer: AudioSpectrumAnalyzer
    var lastMeter: AudioMeterSnapshot = .silent
    var onMeter: (@Sendable (AudioMeterSnapshot) -> Void)?
  }

  public let driver: any AudioInputDriver
  public let sampleRate: Int
  public let channelCount: Int
  public let maxSampleCount: Int
  public let liveBars: LiveBars
  private let lock: Mutex<InternalState>

  public init(
    driver: any AudioInputDriver,
    maxDurationSeconds: Double = 30.0,
    liveBars: LiveBars = LiveBars()
  ) {
    let safeRate = min(max(driver.sampleRate, 1), AudioClip.maxSampleRate)
    let safeChannels = min(max(driver.channelCount, 1), AudioClip.maxChannelCount)
    let safeDur = maxDurationSeconds.isFinite ? max(maxDurationSeconds, 0.05) : 30.0
    let maxCap = Double(AudioClip.maxDecodedSampleCount)
    let rawSamples = safeDur * Double(safeRate) * Double(safeChannels)
    let clampedSamples =
      rawSamples.isFinite
      ? min(max(rawSamples.rounded(), Double(safeChannels)), maxCap)
      : maxCap
    let requested = Int(clampedSamples)
    let aligned = max((requested / safeChannels) * safeChannels, safeChannels)
    self.driver = driver
    self.sampleRate = safeRate
    self.channelCount = safeChannels
    self.maxSampleCount = aligned
    self.liveBars = liveBars
    self.lock = Mutex(
      InternalState(
        ring: [Float](repeating: 0.0, count: aligned),
        analyzer: AudioSpectrumAnalyzer(sampleRate: safeRate, smoothing: 0.0)
      )
    )
  }

  public var state: AudioRecorderState { lock.withLock { $0.phase } }
  public var recordedSampleCount: Int { lock.withLock { $0.count } }
  public var recordedFrameCount: Int { lock.withLock { $0.count / channelCount } }
  public var droppedSampleCount: Int { lock.withLock { $0.droppedSamples } }
  public var lastMeterSnapshot: AudioMeterSnapshot { lock.withLock { $0.lastMeter } }

  /// Registers an optional meter callback invoked outside the recorder lock on every audio chunk.
  public func setMeterHandler(_ handler: (@Sendable (AudioMeterSnapshot) -> Void)?) {
    lock.withLock { $0.onMeter = handler }
  }

  /// Begins recording from `driver`, clearing previously captured ring audio.
  @discardableResult
  public func start() -> Bool {
    let canStart = lock.withLock { current -> Bool in
      guard current.phase != .recording else { return false }
      current.phase = .recording
      current.writeCursor = 0
      current.count = 0
      current.droppedSamples = 0
      current.analyzer.reset()
      current.lastMeter = .silent
      return true
    }
    guard canStart else { return false }
    let started = driver.start { [weak self] chunk in
      self?.ingest(chunk)
    }
    if !started {
      lock.withLock { $0.phase = .idle }
      return false
    }
    return true
  }

  /// Stops active capture while preserving captured samples for `recordedClip()`.
  @discardableResult
  public func stop() -> Bool {
    let wasRecording = lock.withLock { current -> Bool in
      guard current.phase == .recording else { return false }
      current.phase = .stopped
      current.lastMeter = .silent
      return true
    }
    guard wasRecording else { return false }
    driver.stop()
    liveBars.set(InlineArray(repeating: 0.0))
    return true
  }

  /// Stops capture if active and resets the capture ring to empty `.idle`.
  public func reset() {
    let wasRecording = lock.withLock { current -> Bool in
      let active = current.phase == .recording
      current.phase = .idle
      current.writeCursor = 0
      current.count = 0
      current.droppedSamples = 0
      current.analyzer.reset()
      current.lastMeter = .silent
      return active
    }
    if wasRecording {
      driver.stop()
    }
    liveBars.set(InlineArray(repeating: 0.0))
  }

  /// Materializes the bounded PCM ring buffer in chronological order as an `AudioClip`.
  public func recordedClip() -> AudioClip {
    let samples = lock.withLock { current -> [Float] in
      let total = current.count
      guard total > 0 else { return [] }
      let cap = current.ring.count
      var out = [Float](repeating: 0.0, count: total)
      let start = (current.writeCursor - total + cap) % cap
      let firstLen = min(total, cap - start)
      for i in 0..<firstLen {
        out[i] = current.ring[start + i]
      }
      if firstLen < total {
        let remain = total - firstLen
        for i in 0..<remain {
          out[firstLen + i] = current.ring[i]
        }
      }
      return out
    }
    return AudioClip(
      sampleRate: sampleRate,
      channelCount: channelCount,
      samples: samples
    )
  }

  private func ingest(_ chunk: [Float]) {
    guard !chunk.isEmpty else { return }
    let result = lock.withLock {
      current -> (meter: AudioMeterSnapshot, handler: (@Sendable (AudioMeterSnapshot) -> Void)?)? in
      guard current.phase == .recording else { return nil }
      let cap = current.ring.count
      for raw in chunk {
        let s = raw.isFinite ? min(max(raw, -1.0), 1.0) : 0.0
        current.ring[current.writeCursor] = s
        current.writeCursor = (current.writeCursor + 1) % cap
        if current.count < cap {
          current.count += 1
        } else {
          current.droppedSamples += 1
        }
      }
      let meter = current.analyzer.analyze(
        samples: chunk.span,
        channelCount: channelCount,
        gain: 1.0,
        into: nil
      )
      current.lastMeter = meter
      return (meter, current.onMeter)
    }
    guard let result else { return }
    liveBars.set(result.meter.bands)
    result.handler?(result.meter)
  }
}
