import SerenaCore
import SerenaRender
import SerenaUI
import Synchronization
import Testing

@testable import SerenaMedia

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Phase 41 — SerenaMedia Audio, Spectrum, Video Player, Recorder, & Mac Bridge")
struct SerenaMediaTests {
  // MARK: - Pure-Swift WAV & AIFF Codecs

  @Test("WAV round-trip encode/decode across 8/16/24/32-bit PCM & IEEE Float32 mono/stereo")
  func wavRoundTripAllBitDepths() throws {
    let stereo = AudioClip.sineWave(
      frequencyHz: 440.0,
      durationSeconds: 0.02,
      sampleRate: 44_100,
      channelCount: 2,
      amplitude: 0.75
    )
    let tolerances: [(AudioBitDepth, Float)] = [
      (.pcm8, 0.02),
      (.pcm16, 0.0002),
      (.pcm24, 0.00001),
      (.pcm32, 0.00001),
      (.float32, 0.000001),
    ]
    for (depth, tol) in tolerances {
      let encoded = stereo.encodeWAV(bitDepth: depth)
      let decoded = try AudioClip.decodeWAV(encoded)
      #expect(decoded.sampleRate == stereo.sampleRate)
      #expect(decoded.channelCount == stereo.channelCount)
      #expect(decoded.samples.count == stereo.samples.count)
      #expect(abs(decoded.durationSeconds - stereo.durationSeconds) < 1e-6)
      for idx in 0..<stereo.samples.count {
        #expect(abs(decoded.samples[idx] - stereo.samples[idx]) <= tol)
      }
    }
  }

  @Test("AIFF pure-Swift decoder parses 80-bit extended sample rate and big-endian PCM")
  func aiffDecodeExtended80AndBigEndianPCM() throws {
    let samples16: [Int16] = [0, 16_384, -16_384, 32_767, -32_768, 8_192]
    let aiff16 = Self.makeTestAIFF(
      sampleRate: 44_100,
      channels: 2,
      bitsPerSample: 16,
      pcmBytes: samples16.flatMap { s in
        let u = UInt16(bitPattern: s)
        return [UInt8(u >> 8), UInt8(u & 0xFF)]
      }
    )
    let decoded16 = try AudioClip.decodeAIFF(aiff16)
    #expect(decoded16.sampleRate == 44_100)
    #expect(decoded16.channelCount == 2)
    #expect(decoded16.frameCount == 3)
    #expect(abs(decoded16.samples[1] - 0.5) < 0.001)
    #expect(abs(decoded16.samples[2] + 0.5) < 0.001)

    let samples8: [Int8] = [0, 64, -64, 127]
    let aiff8 = Self.makeTestAIFF(
      sampleRate: 48_000,
      channels: 1,
      bitsPerSample: 8,
      pcmBytes: samples8.map { UInt8(bitPattern: $0) }
    )
    let decoded8 = try AudioClip.decodeAIFF(aiff8)
    #expect(decoded8.sampleRate == 48_000)
    #expect(decoded8.channelCount == 1)
    #expect(abs(decoded8.samples[1] - 0.5) < 0.01)
    #expect(abs(decoded8.samples[2] + 0.5) < 0.01)
  }

  @Test("Adversarial and corrupt WAV/AIFF payloads reject cleanly without traps or OOM")
  func adversarialAudioRejection() {
    #expect(throws: AudioCodecError.truncatedHeader) { _ = try AudioClip.decodeWAV([]) }
    #expect(throws: AudioCodecError.invalidSignature) {
      _ = try AudioClip.decodeWAV(Array("NOTAWAVFILE!".utf8))
    }
    // Overflow chunk size 0xFFFF_FFFF in RIFF WAV.
    var overflowWav = Array("RIFF".utf8) + [36, 0, 0, 0] + Array("WAVE".utf8)
    overflowWav += Array("fmt ".utf8) + [0xFF, 0xFF, 0xFF, 0xFF]
    #expect(throws: AudioCodecError.corruptChunkSize) { _ = try AudioClip.decodeWAV(overflowWav) }

    // Missing data chunk in WAV.
    var noDataWav = AudioClip(sampleRate: 44_100, channelCount: 1, samples: [0.0]).encodeWAV()
    noDataWav = Array(noDataWav.prefix(36))
    #expect(throws: AudioCodecError.missingChunk("data")) { _ = try AudioClip.decodeWAV(noDataWav) }

    // Unsupported format tag (e.g. 0x0055 MP3 inside WAV) and zero channels.
    var badFmt = AudioClip(sampleRate: 44_100, channelCount: 1, samples: [0.0]).encodeWAV()
    badFmt[20] = 0x55
    badFmt[21] = 0x00
    #expect(throws: AudioCodecError.unsupportedFormat(0x0055)) {
      _ = try AudioClip.decodeWAV(badFmt)
    }

    // Corrupt AIFF payloads: truncated, bad signature, huge frame count > 64 MiB.
    #expect(throws: AudioCodecError.truncatedHeader) { _ = try AudioClip.decodeAIFF([1, 2, 3]) }
    #expect(throws: AudioCodecError.invalidSignature) {
      _ = try AudioClip.decodeAIFF(Array("FORM0000AIFC".utf8))
    }
    var hugeAIFF = Self.makeTestAIFF(
      sampleRate: 44_100,
      channels: 2,
      bitsPerSample: 16,
      pcmBytes: [0, 0, 0, 0]
    )
    // Overwrite COMM numSampleFrames (bytes 22..25) to 50_000_000 frames (> 64 MiB cap).
    hugeAIFF[22] = 0x02
    hugeAIFF[23] = 0xFA
    hugeAIFF[24] = 0xF0
    hugeAIFF[25] = 0x80
    #expect(throws: AudioCodecError.exceedsByteLimit(AudioClip.maxDecodedByteCount)) {
      _ = try AudioClip.decodeAIFF(hugeAIFF)
    }
  }

  // MARK: - 16-Band Spectrum Analyzer & LiveBars

  @Test("AudioSpectrumAnalyzer separates low-freq vs high-freq tones and feeds LiveBars")
  func spectrumAnalyzerDistinguishesFrequencyBands() {
    let wakeCount = Mutex(0)
    let liveBars = LiveBars { wakeCount.withLock { $0 += 1 } }
    var analyzer = AudioSpectrumAnalyzer(sampleRate: 44_100, smoothing: 0.0)

    let lowClip = AudioClip.sineWave(frequencyHz: 172.0, durationSeconds: 0.05, amplitude: 0.9)
    let lowMeter = analyzer.analyze(clip: lowClip, atFrameOffset: 0, into: liveBars)
    let lowSnap = liveBars.snapshot()
    #expect(lowMeter.rms > 0.5 && lowMeter.peak > 0.85)
    #expect(wakeCount.withLock { $0 } >= 1)
    let lowEnergyLowBands = max(lowSnap[0], max(lowSnap[1], lowSnap[2]))
    let lowEnergyHighBands = max(lowSnap[11], max(lowSnap[12], max(lowSnap[13], lowSnap[14])))
    #expect(lowEnergyLowBands > 0.55)
    #expect(lowEnergyHighBands < 0.15)

    let highClip = AudioClip.sineWave(frequencyHz: 7_500.0, durationSeconds: 0.05, amplitude: 0.9)
    let highMeter = analyzer.analyze(clip: highClip, atFrameOffset: 0, into: liveBars)
    let highSnap = liveBars.snapshot()
    #expect(highMeter.rms > 0.5)
    let highEnergyLowBands = max(highSnap[0], max(highSnap[1], highSnap[2]))
    let highEnergyHighBands = max(highSnap[11], max(highSnap[12], max(highSnap[13], highSnap[14])))
    #expect(highEnergyHighBands > 0.55)
    #expect(highEnergyLowBands < 0.15)

    let silentMeter = analyzer.analyze(samples: [Float](repeating: 0.0, count: 512), into: liveBars)
    #expect(silentMeter.rms == 0.0 && silentMeter.peak == 0.0)
    #expect(liveBars[1] == 0.0 && liveBars[12] == 0.0)
  }

  // MARK: - MediaPlayer State Machine & Thumbnails

  @Test("MediaPlayer state machine enforces Attempt fencing, play/pause/seek/loop/ended, LiveBars")
  func mediaPlayerStateMachineAndLiveBars() {
    let player = MediaPlayer()
    #expect(player.state == .idle)
    #expect(!player.play())
    #expect(!player.seek(to: 1.0))

    let staleAttempt = player.beginLoad()
    #expect(player.state == .loading)
    let freshAttempt = player.beginLoad()
    #expect(freshAttempt > staleAttempt)

    let video = SyntheticVideoFrameSource(
      width: 160, height: 90, durationSeconds: 2.0, frameRate: 30.0)
    let audio = AudioClip.sineWave(frequencyHz: 344.0, durationSeconds: 2.0, amplitude: 0.85)
    #expect(!player.completeLoad(attempt: staleAttempt, videoSource: video, audioClip: audio))
    #expect(player.state == .loading)
    #expect(player.completeLoad(attempt: freshAttempt, videoSource: video, audioClip: audio))
    #expect(player.state == .ready)
    #expect(abs(player.durationSeconds - 2.0) < 1e-6)

    #expect(player.play())
    #expect(player.state == .playing)
    #expect(player.advance(by: 0.5) == .playing)
    #expect(abs(player.currentTimeSeconds - 0.5) < 1e-6)
    #expect(player.lastMeterSnapshot.rms > 0.4)
    #expect(player.liveBars[3] > 0.3 || player.liveBars[2] > 0.3)

    // Muting silences LiveBars on tick.
    player.updateSpec(MediaPlaybackSpec(rate: 1.0, isLooping: false, volume: 1.0, isMuted: true))
    #expect(player.advance(by: 0.25) == .playing)
    #expect(player.liveBars[3] == 0.0)

    // Pause, seek, resume, and reach .ended.
    #expect(player.pause())
    #expect(player.state == .paused)
    #expect(player.seek(to: 1.8))
    #expect(abs(player.currentTimeSeconds - 1.8) < 1e-6)
    #expect(player.play())
    #expect(player.advance(by: 0.5) == .ended)
    #expect(abs(player.currentTimeSeconds - 2.0) < 1e-6)

    // Looping wraps cleanly past duration.
    player.updateSpec(MediaPlaybackSpec(rate: 1.0, isLooping: true, volume: 1.0, isMuted: false))
    #expect(player.play())
    #expect(player.advance(by: 2.3) == .playing)
    #expect(abs(player.currentTimeSeconds - 0.3) < 1e-5)
    #expect(player.stop())
    #expect(player.state == .ready && player.currentTimeSeconds == 0.0)
  }

  @Test("ThumbnailGenerator produces bounded distinct RGBA8 frames across timestamps")
  func thumbnailGeneratorBoundedFrames() {
    let source = SyntheticVideoFrameSource(
      width: 640, height: 360, durationSeconds: 5.0, frameRate: 30.0)
    let thumbs = ThumbnailGenerator.generate(
      from: source,
      at: [0.0, 1.5, 4.0, .nan],
      maxWidth: 160,
      maxHeight: 90
    )
    #expect(thumbs.count == 3)
    for thumb in thumbs {
      #expect(thumb.framebuffer.width <= 160 && thumb.framebuffer.height <= 90)
      #expect(thumb.framebuffer.width == 160 && thumb.framebuffer.height == 90)
    }
    #expect(thumbs[0].framebuffer != thumbs[1].framebuffer)
    #expect(thumbs[1].framebuffer != thumbs[2].framebuffer)

    let player = MediaPlayer(videoSource: source)
    let single = player.extractThumbnail(at: 2.5, maxSize: (80, 80))
    #expect(single != nil)
    #expect((single?.width ?? 0) == 80 && (single?.height ?? 0) == 45)
  }
}

extension SerenaMediaTests {
  // MARK: - AudioRecorder & Duplex Voice Session

  @Test("AudioRecorder captures bounded circular ring, feeds LiveBars, and exports AudioClip")
  func audioRecorderBoundedRingAndLiveBars() {
    let driver = MockAudioInputDriver(sampleRate: 8_000, channelCount: 1)
    let recorder = AudioRecorder(driver: driver, maxDurationSeconds: 0.1)  // 800 sample ring
    #expect(recorder.maxSampleCount == 800)
    #expect(recorder.start())
    #expect(driver.isRunning)

    // Push 512 samples of low-amplitude ramp, then 512 samples of sine -> 224 dropped.
    #expect(driver.pushSamples((0..<512).map { Float($0) / 1_024.0 }))
    #expect(driver.pushSineWave(frequencyHz: 440.0, frameCount: 512, amplitude: 0.7))
    #expect(recorder.recordedSampleCount == 800)
    #expect(recorder.droppedSampleCount == 224)
    #expect(recorder.lastMeterSnapshot.rms > 0.35)
    #expect(recorder.liveBars.version > 1)

    #expect(recorder.stop())
    #expect(!driver.isRunning)
    let clip = recorder.recordedClip()
    #expect(clip.sampleRate == 8_000 && clip.channelCount == 1 && clip.frameCount == 800)
    // First retained sample should be index 224 of the first chunk (~224/1024).
    #expect(abs(clip.samples[0] - (224.0 / 1_024.0)) < 1e-5)
  }

  @Test("Duplex VoiceSessionState enforces VAD hysteresis, echo suppression, and barge-in")
  func duplexVoiceSessionEchoAndVAD() {
    let driver = MockAudioInputDriver(sampleRate: 44_100, channelCount: 1)
    let recorder = AudioRecorder(driver: driver, maxDurationSeconds: 1.0)
    let playClip = AudioClip.sineWave(frequencyHz: 300.0, durationSeconds: 2.0, amplitude: 0.5)
    let player = MediaPlayer(audioClip: playClip)
    let config = VADConfiguration(
      speechThresholdRMS: 0.05,
      silenceThresholdRMS: 0.02,
      echoSuppressionRatio: 1.5,
      hangoverFrames: 1
    )
    let session = DuplexVoiceSession(player: player, recorder: recorder, configuration: config)

    #expect(session.startCapture())
    #expect(session.startPlayback())
    _ = player.advance(by: 0.1)
    // Playback RMS ~0.35 -> echo floor ~0.53. Mic at 0.25 amplitude is suppressed below floor.
    #expect(driver.pushSineWave(frequencyHz: 300.0, frameCount: 512, amplitude: 0.25))
    let echoEffects = session.evaluateCurrentLevels()
    #expect(echoEffects == .one(.echoSuppressed))
    #expect(session.state.isEchoSuppressed && !session.state.isSpeechDetected)
    #expect(session.state.phase == .listening)

    // User speaks loudly above echo floor -> duplex barge-in!
    #expect(driver.pushSineWave(frequencyHz: 500.0, frameCount: 512, amplitude: 0.95))
    let bargeEffects = session.evaluateCurrentLevels()
    #expect(bargeEffects == .two(.speechStarted, .bargeInDetected))
    #expect(session.state.phase == .duplexBargeIn && session.state.bargeInCount == 1)

    // Stop playback and let hangover release back to listening on silence.
    #expect(session.stopPlayback())
    #expect(session.state.phase == .speaking)
    #expect(driver.pushSilence(frameCount: 512))
    #expect(session.evaluateCurrentLevels().isEmpty)  // 1 hangover frame held
    #expect(session.evaluateCurrentLevels() == .one(.speechEnded))
    #expect(session.state.phase == .listening && !session.state.isSpeechDetected)
  }

  // MARK: - VideoPlayerView in SerenaAppHost & MacMediaBridge Non-Interactive Safety

  @Test(
    "VideoPlayerView renders RGBA8 frame and exposes accessible transport labels in SerenaAppHost")
  @UIActor
  func videoPlayerViewRendersInAppHost() async throws {
    let source = SyntheticVideoFrameSource(width: 160, height: 90, durationSeconds: 4.0)
    let player = MediaPlayer(videoSource: source)
    let host = await SerenaAppHost.start(
      root: VideoPlayerView(
        player: player, showsControls: true, maxFrameWidth: 160, maxFrameHeight: 90
      ),
      width: 320,
      height: 220
    )
    _ = try await host.commitAndRender(at: 0.0)
    let semanticDump = String(describing: host.semanticTree)
    #expect(semanticDump.contains("Video player"))
    #expect(semanticDump.contains("Play video"))
    #expect(semanticDump.contains("Mute audio"))
    #expect(semanticDump.contains("Playback timeline scrubber"))

    // Empty-source placeholder renders cleanly too.
    let emptyHost = await SerenaAppHost.start(
      root: VideoPlayerView(player: MediaPlayer(), showsControls: false),
      width: 160,
      height: 120
    )
    _ = try await emptyHost.commitAndRender(at: 0.0)
    #expect(String(describing: emptyHost.semanticTree).contains("Empty video surface"))
  }

  @Test(
    "MacMediaBridge C-ABI handles invalid inputs safely and probes/decodes synthetic WAV on macOS")
  func macMediaBridgeNonInteractiveSafety() throws {
    #expect(MacMediaBridge.probeFile(at: "") == nil)
    #expect(MacMediaBridge.probeFile(at: "/nonexistent/serena-media-missing.mp4") == nil)
    #expect(MacMediaBridge.extractVideoFrameRGBA(at: "", timeSeconds: 0.0) == nil)
    #expect(MacMediaBridge.extractVideoFrameRGBA(at: "/tmp", timeSeconds: -1.0) == nil)
    #expect(MacMediaBridge.extractVideoFrameRGBA(at: "/tmp", timeSeconds: .nan) == nil)
    #expect(MacMediaBridge.decodeAudioPCM(at: "/nonexistent/serena-audio.m4a") == nil)
    #expect(MacVideoFrameSource(path: "/nonexistent/serena-video.mov") == nil)

    #if os(macOS)
      #expect(MacMediaBridge.isAvailable)
      let tmpDir = URL(fileURLWithPath: "/tmp")
      let wavURL = tmpDir.appendingPathComponent(
        "serena-p41-probe-\(Int.random(in: 1...999_999)).wav")
      let badURL = tmpDir.appendingPathComponent(
        "serena-p41-bad-\(Int.random(in: 1...999_999)).mp4")
      defer {
        try? FileManager.default.removeItem(at: wavURL)
        try? FileManager.default.removeItem(at: badURL)
      }
      let clip = AudioClip.sineWave(frequencyHz: 440.0, durationSeconds: 0.05, sampleRate: 44_100)
      try Data(clip.encodeWAV(bitDepth: .pcm16)).write(to: wavURL)
      try Data([0x00, 0x11, 0x22, 0x33, 0x44, 0x55]).write(to: badURL)

      #expect(MacMediaBridge.probeFile(at: badURL.path) == nil)
      #expect(MacMediaBridge.extractVideoFrameRGBA(at: wavURL.path, timeSeconds: 1e30) == nil)
      #expect(
        MacMediaBridge.extractVideoFrameRGBA(
          at: wavURL.path, timeSeconds: .greatestFiniteMagnitude) == nil
      )
      #expect(
        MacMediaBridge.extractVideoFrameRGBA(
          at: "/nonexistent/serena-media.mp4", timeSeconds: 1e30) == nil
      )
      #expect(
        MacMediaBridge.extractVideoFrameRGBA(
          at: "/nonexistent/serena-media.mp4", timeSeconds: .greatestFiniteMagnitude) == nil
      )
      let info = try #require(MacMediaBridge.probeFile(at: wavURL.path))
      #expect(info.hasAudio && !info.hasVideo && info.durationSeconds > 0.03)
      let hwDecoded = try #require(
        MacMediaBridge.decodeAudioPCM(at: wavURL.path, targetSampleRate: 44_100, targetChannels: 1)
      )
      #expect(hwDecoded.sampleRate == 44_100 && hwDecoded.channelCount == 1)
      #expect(hwDecoded.frameCount > 1_000)

      let loaded = try AudioClip.load(fromFile: wavURL.path)
      #expect(loaded.sampleRate == 44_100 && loaded.frameCount == clip.frameCount)
    #else
      #expect(!MacMediaBridge.isAvailable)
    #endif
  }

  // MARK: - Deterministic AIFF Test Fixture Builder

  private static func makeTestAIFF(
    sampleRate: Int,
    channels: Int,
    bitsPerSample: Int,
    pcmBytes: [UInt8]
  ) -> [UInt8] {
    let bytesPerFrame = channels * (bitsPerSample / 8)
    let numFrames = UInt32(pcmBytes.count / max(bytesPerFrame, 1))
    var comm: [UInt8] = []
    appendBE16(UInt16(channels), to: &comm)
    appendBE32(numFrames, to: &comm)
    appendBE16(UInt16(bitsPerSample), to: &comm)
    comm.append(contentsOf: encodeExtended80(sampleRate))

    var ssnd: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0]
    ssnd.append(contentsOf: pcmBytes)
    if (ssnd.count & 1) != 0 { ssnd.append(0) }

    var body = Array("AIFF".utf8)
    body += Array("COMM".utf8)
    appendBE32(UInt32(comm.count), to: &body)
    body += comm
    body += Array("SSND".utf8)
    appendBE32(UInt32(8 + pcmBytes.count), to: &body)
    body += ssnd

    var out = Array("FORM".utf8)
    appendBE32(UInt32(body.count), to: &out)
    out += body
    return out
  }

  private static func encodeExtended80(_ value: Int) -> [UInt8] {
    guard value > 0 else { return [UInt8](repeating: 0, count: 10) }
    var v = UInt64(value)
    var exp = 16_383 + 63
    while (v & (UInt64(1) << 63)) == 0 {
      v <<= 1
      exp -= 1
    }
    return [
      UInt8((exp >> 8) & 0x7F),
      UInt8(exp & 0xFF),
      UInt8((v >> 56) & 0xFF),
      UInt8((v >> 48) & 0xFF),
      UInt8((v >> 40) & 0xFF),
      UInt8((v >> 32) & 0xFF),
      UInt8((v >> 24) & 0xFF),
      UInt8((v >> 16) & 0xFF),
      UInt8((v >> 8) & 0xFF),
      UInt8(v & 0xFF),
    ]
  }

  private static func appendBE16(_ v: UInt16, to out: inout [UInt8]) {
    out.append(UInt8(v >> 8))
    out.append(UInt8(v & 0xFF))
  }

  private static func appendBE32(_ v: UInt32, to out: inout [UInt8]) {
    out.append(UInt8((v >> 24) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
  }
}
