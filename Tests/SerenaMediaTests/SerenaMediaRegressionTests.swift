import SerenaCore
import SerenaRender
import Testing

@testable import SerenaMedia

private struct ZeroChannelDriver: AudioInputDriver {
  let sampleRate = 0
  let channelCount = 0
  func start(onSamples _: @escaping @Sendable ([Float]) -> Void) -> Bool { true }
  func stop() {}
}

extension SerenaMediaTests {
  @Test("Extreme durations, zero-channel drivers, and huge advance deltas never trap or yield NaN")
  func overflowAndZeroChannelDefenses() {
    let cappedClip = AudioClip.sineWave(frequencyHz: 440.0, durationSeconds: 1e20)
    #expect(cappedClip.samples.count == AudioClip.maxDecodedSampleCount)

    let zeroRec = AudioRecorder(driver: ZeroChannelDriver(), maxDurationSeconds: 1e20)
    #expect(zeroRec.channelCount == 1 && zeroRec.sampleRate == 1)
    #expect(zeroRec.maxSampleCount == AudioClip.maxDecodedSampleCount)
    #expect(zeroRec.recordedFrameCount == 0 && zeroRec.recordedClip().channelCount == 1)

    let src = SyntheticVideoFrameSource(width: 16, height: 16, durationSeconds: 1e20)
    let frame = src.frame(at: 1e18, maxWidth: 16, maxHeight: 16)
    #expect(frame != nil && frame?.width == 16 && frame?.height == 16)
    #expect(!VideoPlayerView.formatTime(1e20).isEmpty)

    let nonLoop = MediaPlayer(
      videoSource: SyntheticVideoFrameSource(width: 16, height: 16, durationSeconds: 2.0),
      spec: MediaPlaybackSpec(rate: 2.0, isLooping: false)
    )
    #expect(nonLoop.play())
    #expect(nonLoop.advance(by: .greatestFiniteMagnitude) == .ended)
    #expect(nonLoop.currentTimeSeconds == 2.0 && nonLoop.currentTimeSeconds.isFinite)

    let looping = MediaPlayer(
      videoSource: SyntheticVideoFrameSource(width: 16, height: 16, durationSeconds: 2.0),
      spec: MediaPlaybackSpec(rate: 2.0, isLooping: true)
    )
    #expect(looping.play())
    #expect(looping.advance(by: .greatestFiniteMagnitude) == .playing)
    #expect(looping.currentTimeSeconds == 0.0 && looping.currentTimeSeconds.isFinite)

    let zeroDur = MediaPlayer(
      videoSource: SyntheticVideoFrameSource(width: 16, height: 16, durationSeconds: 0.0),
      spec: MediaPlaybackSpec(rate: 2.0, isLooping: false)
    )
    #expect(zeroDur.play())
    #expect(zeroDur.advance(by: .greatestFiniteMagnitude) == .playing)
    #expect(zeroDur.currentTimeSeconds == 0.0 && zeroDur.currentTimeSeconds.isFinite)
  }

  @Test("AudioSpectrumAnalyzer clamps extreme gain/sample magnitudes and sanitizes NaN snapshots")
  func spectrumOverflowAndNaNSanitization() {
    var analyzer = AudioSpectrumAnalyzer(sampleRate: 44_100, smoothing: 0.0)
    var samples: [Float] = []
    samples.reserveCapacity(512)
    for i in 0..<512 {
      samples.append((i & 1) == 0 ? .greatestFiniteMagnitude : -.greatestFiniteMagnitude)
    }
    let snap = analyzer.analyze(samples: samples, channelCount: 1, gain: 1e38)
    #expect(snap.rms.isFinite && snap.rms > 0.0 && snap.rms <= 1.0)
    #expect(snap.peak.isFinite && snap.peak > 0.0 && snap.peak <= 1.0)
    var hasEnergy = false
    for idx in 0..<16 {
      let b = snap.bands[idx]
      #expect(b.isFinite && b >= 0.0 && b <= 1.0)
      if b > 0.0 { hasEnergy = true }
    }
    #expect(hasEnergy)

    let sanitized = AudioMeterSnapshot(
      rms: .nan, peak: .infinity, bands: InlineArray(repeating: .nan)
    )
    #expect(sanitized.rms == 0.0 && sanitized.peak == 0.0)
    for idx in 0..<16 {
      #expect(sanitized.bands[idx] == 0.0)
    }
  }

  @Test("DuplexVoiceSession reconciles natural MediaPlayer end in evaluateCurrentLevels and stop")
  func duplexVoiceSessionPlaybackEndReconciliation() {
    let driver = MockAudioInputDriver(sampleRate: 44_100, channelCount: 1)
    let recorder = AudioRecorder(driver: driver, maxDurationSeconds: 1.0)
    let clip = AudioClip.sineWave(frequencyHz: 440.0, durationSeconds: 0.5, amplitude: 0.6)
    let player = MediaPlayer(audioClip: clip)
    let session = DuplexVoiceSession(player: player, recorder: recorder)

    // Case 1: playbackOnly -> natural end reconciled by evaluateCurrentLevels().
    #expect(session.startPlayback())
    #expect(session.state.isPlaybackActive && session.state.phase == .playbackOnly)
    #expect(player.advance(by: 1.0) == .ended)
    _ = session.evaluateCurrentLevels()
    #expect(!session.state.isPlaybackActive && session.state.phase == .idle)

    // Case 2: duplexBargeIn -> natural end reconciled by stopPlayback().
    #expect(session.startCapture())
    #expect(session.startPlayback())
    _ = player.advance(by: 0.1)
    #expect(driver.pushSineWave(frequencyHz: 500.0, frameCount: 512, amplitude: 0.95))
    _ = session.evaluateCurrentLevels()
    #expect(session.state.phase == .duplexBargeIn && session.state.isPlaybackActive)
    #expect(player.advance(by: 1.0) == .ended)
    #expect(session.stopPlayback())
    #expect(!session.state.isPlaybackActive && session.state.phase == .speaking)
    #expect(!session.stopPlayback())
  }
}
