public import SerenaRender

#if os(macOS) && canImport(CSerenaMacDesktop)
  internal import CSerenaMacDesktop
#endif

/// Media container metadata probed from a file on disk via the platform media bridge.
public struct MediaFileInfo: Sendable, Equatable {
  public let durationSeconds: Double
  public let videoWidth: Int
  public let videoHeight: Int
  public let videoFPS: Float
  public let hasVideo: Bool
  public let hasAudio: Bool

  public init(
    durationSeconds: Double,
    videoWidth: Int,
    videoHeight: Int,
    videoFPS: Float,
    hasVideo: Bool,
    hasAudio: Bool
  ) {
    self.durationSeconds = durationSeconds.isFinite && durationSeconds > 0.0 ? durationSeconds : 0.0
    self.videoWidth = max(videoWidth, 0)
    self.videoHeight = max(videoHeight, 0)
    self.videoFPS = videoFPS.isFinite && videoFPS > 0.0 ? videoFPS : 0.0
    self.hasVideo = hasVideo
    self.hasAudio = hasAudio
  }
}

/// Extracted RGBA8 video frame paired with its presentation timestamp in seconds.
public struct MacMediaFrame: Sendable, Equatable {
  public let framebuffer: RGBA8Framebuffer
  public let timestampSeconds: Double

  public init(framebuffer: RGBA8Framebuffer, timestampSeconds: Double) {
    self.framebuffer = framebuffer
    self.timestampSeconds = timestampSeconds.isFinite ? max(timestampSeconds, 0.0) : 0.0
  }
}

/// `@safe` leaf wrapping `CSerenaMacDesktop`'s `AVFoundation` media C ABI on macOS with portable
/// no-op fallbacks on non-macOS targets.
@safe
public enum MacMediaBridge {
  /// Maximum dimension accepted by the macOS hardware frame extractor.
  public static let maxVideoDimension = 4_096

  /// Whether hardware macOS `AVFoundation` media decoding is compiled in and available.
  public static var isAvailable: Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return serena_mac_media_is_available() != 0
    #else
      return false
    #endif
  }

  /// Probes container duration, track presence, dimensions, and frame rate for a local media file.
  public static func probeFile(at path: String) -> MediaFileInfo? {
    guard !path.isEmpty else { return nil }
    #if os(macOS) && canImport(CSerenaMacDesktop)
      var raw = SerenaMacMediaInfo()
      let ok = path.withCString { cPath in
        unsafe serena_mac_media_probe_file(cPath, &raw) != 0
      }
      guard ok else { return nil }
      return MediaFileInfo(
        durationSeconds: raw.duration_seconds,
        videoWidth: Int(raw.video_width),
        videoHeight: Int(raw.video_height),
        videoFPS: raw.video_fps,
        hasVideo: raw.has_video != 0,
        hasAudio: raw.has_audio != 0
      )
    #else
      return nil
    #endif
  }

  /// Extracts a single bounded RGBA8 video frame at `timeSeconds` from a local media file.
  public static func extractVideoFrameRGBA(
    at path: String,
    timeSeconds: Double,
    maxWidth: Int = 1_920,
    maxHeight: Int = 1_080
  ) -> MacMediaFrame? {
    guard !path.isEmpty, timeSeconds.isFinite, timeSeconds >= 0.0 else {
      return nil
    }
    let clampedW = min(max(maxWidth, 1), maxVideoDimension)
    let clampedH = min(max(maxHeight, 1), maxVideoDimension)
    #if os(macOS) && canImport(CSerenaMacDesktop)
      var raw = unsafe SerenaMacVideoFrame()
      let ok = path.withCString { cPath in
        unsafe serena_mac_media_extract_video_frame_rgba(
          cPath,
          timeSeconds,
          UInt32(clampedW),
          UInt32(clampedH),
          &raw
        ) != 0
      }
      defer { unsafe serena_mac_media_free_video_frame(&raw) }
      guard ok else { return nil }
      let width = unsafe Int(raw.width)
      let height = unsafe Int(raw.height)
      guard width > 0, height > 0, width <= maxVideoDimension, height <= maxVideoDimension else {
        return nil
      }
      let expectedBytes = width * height * 4
      let byteLen = unsafe raw.byte_len
      guard byteLen == expectedBytes, let base = unsafe raw.rgba_bytes else {
        return nil
      }
      let bytes = unsafe Array(UnsafeBufferPointer(start: base, count: expectedBytes))
      let timestamp = unsafe raw.timestamp_seconds
      let fb = RGBA8Framebuffer(width: width, height: height, bytes: bytes)
      return MacMediaFrame(framebuffer: fb, timestampSeconds: timestamp)
    #else
      _ = (clampedW, clampedH)
      return nil
    #endif
  }

  /// Decodes a local audio or video file's audio track into interleaved Float32 PCM (`-1...1`).
  public static func decodeAudioPCM(
    at path: String,
    targetSampleRate: Int = 44_100,
    targetChannels: Int = 2
  ) -> AudioClip? {
    guard !path.isEmpty else { return nil }
    let rate = min(max(targetSampleRate, 8_000), 192_000)
    let channels = min(max(targetChannels, 1), 8)
    #if os(macOS) && canImport(CSerenaMacDesktop)
      var raw = unsafe SerenaMacAudioBuffer()
      let ok = path.withCString { cPath in
        unsafe serena_mac_media_decode_audio_pcm(cPath, UInt32(rate), UInt32(channels), &raw) != 0
      }
      defer { unsafe serena_mac_media_free_audio_buffer(&raw) }
      guard ok else { return nil }
      let decodedRate = unsafe Int(raw.sample_rate)
      let decodedChannels = unsafe Int(raw.channels)
      let count = unsafe raw.sample_count
      guard
        decodedRate > 0,
        decodedChannels > 0,
        count <= AudioClip.maxDecodedSampleCount,
        count % decodedChannels == 0
      else {
        return nil
      }
      let samples: [Float]
      if count == 0 {
        samples = []
      } else if let base = unsafe raw.samples {
        samples = unsafe Array(UnsafeBufferPointer(start: base, count: count))
      } else {
        return nil
      }
      return AudioClip(sampleRate: decodedRate, channelCount: decodedChannels, samples: samples)
    #else
      _ = (rate, channels)
      return nil
    #endif
  }
}
