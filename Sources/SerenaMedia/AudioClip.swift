#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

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

/// Structured failure diagnostics emitted when decoding or loading an `AudioClip`.
public enum AudioCodecError: Error, Sendable, Equatable, CustomStringConvertible {
  case truncatedHeader
  case invalidSignature
  case unsupportedFormat(UInt16)
  case unsupportedBitDepth(Int)
  case invalidChannelCount(Int)
  case invalidSampleRate(Int)
  case missingChunk(String)
  case corruptChunkSize
  case exceedsByteLimit(Int)
  case fileReadFailed(String)
  case hardwareDecodeUnavailable

  public var description: String {
    switch self {
    case .truncatedHeader:
      return "Audio container header is truncated"
    case .invalidSignature:
      return "Invalid audio container signature"
    case .unsupportedFormat(let tag):
      return "Unsupported audio format tag \(tag)"
    case .unsupportedBitDepth(let bits):
      return "Unsupported PCM bit depth \(bits)"
    case .invalidChannelCount(let count):
      return "Invalid audio channel count \(count)"
    case .invalidSampleRate(let rate):
      return "Invalid audio sample rate \(rate)"
    case .missingChunk(let name):
      return "Missing required audio chunk '\(name)'"
    case .corruptChunkSize:
      return "Corrupt or out-of-bounds audio chunk size"
    case .exceedsByteLimit(let limit):
      return "Decoded audio exceeds maximum byte limit (\(limit) bytes)"
    case .fileReadFailed(let detail):
      return "Failed to read audio file: \(detail)"
    case .hardwareDecodeUnavailable:
      return "Hardware audio decoder is unavailable for this format on the current platform"
    }
  }
}

/// Sample encoding precision supported by `AudioClip.encodeWAV(bitDepth:)`.
@frozen
public enum AudioBitDepth: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case pcm8 = 8
  case pcm16 = 16
  case pcm24 = 24
  case pcm32 = 32
  case float32 = 33

  public var bitsPerSample: Int {
    switch self {
    case .pcm8: return 8
    case .pcm16: return 16
    case .pcm24: return 24
    case .pcm32: return 32
    case .float32: return 32
    }
  }

  public var formatTag: UInt16 {
    self == .float32 ? 3 : 1
  }
}

/// Decoded interleaved floating-point PCM audio buffer normalized to `-1...1`.
public struct AudioClip: Sendable, Equatable {
  /// Hard cap on decoded Float32 PCM buffer memory (64 MiB).
  public static let maxDecodedByteCount = 64 * 1_024 * 1_024
  /// Hard cap on decoded Float32 sample count (16,777,216 samples).
  public static let maxDecodedSampleCount = maxDecodedByteCount / MemoryLayout<Float>.size
  /// Highest accepted audio sample rate in Hz.
  public static let maxSampleRate = 384_000
  /// Highest accepted channel count.
  public static let maxChannelCount = 32

  public let sampleRate: Int
  public let channelCount: Int
  public let samples: [Float]

  /// Number of interleaved multi-channel frames stored in `samples`.
  public var frameCount: Int {
    channelCount > 0 ? samples.count / channelCount : 0
  }

  /// Playback duration of this clip in seconds.
  public var durationSeconds: Double {
    sampleRate > 0 ? Double(frameCount) / Double(sampleRate) : 0.0
  }

  public init(sampleRate: Int, channelCount: Int, samples: [Float]) {
    let safeRate = min(max(sampleRate, 1), Self.maxSampleRate)
    let safeChannels = min(max(channelCount, 1), Self.maxChannelCount)
    let alignedCount = min(samples.count, Self.maxDecodedSampleCount)
    let frameAligned = (alignedCount / safeChannels) * safeChannels
    var sanitized: [Float] = []
    sanitized.reserveCapacity(frameAligned)
    for idx in 0..<frameAligned {
      let s = samples[idx]
      sanitized.append(s.isFinite ? min(max(s, -1.0), 1.0) : 0.0)
    }
    self.sampleRate = safeRate
    self.channelCount = safeChannels
    self.samples = sanitized
  }

  /// Generates a deterministic sine-wave `AudioClip` for testing, diagnostics, and audio metering.
  public static func sineWave(
    frequencyHz: Double,
    durationSeconds: Double,
    sampleRate: Int = 44_100,
    channelCount: Int = 1,
    amplitude: Float = 0.8
  ) -> AudioClip {
    let safeRate = min(max(sampleRate, 1), maxSampleRate)
    let safeChannels = min(max(channelCount, 1), maxChannelCount)
    let safeDur = durationSeconds.isFinite ? max(durationSeconds, 0.0) : 0.0
    let maxFrames = maxDecodedSampleCount / safeChannels
    let rawFrames = safeDur * Double(safeRate)
    let clampedFrames =
      rawFrames.isFinite
      ? min(max(rawFrames.rounded(), 0.0), Double(maxFrames))
      : Double(maxFrames)
    let frames = Int(clampedFrames)
    let freq = frequencyHz.isFinite ? max(frequencyHz, 0.0) : 0.0
    let amp = amplitude.isFinite ? min(max(amplitude, 0.0), 1.0) : 0.0
    var output = [Float](repeating: 0.0, count: frames * safeChannels)
    let twoPiOverRate = (2.0 * Double.pi * freq) / Double(safeRate)
    for frame in 0..<frames {
      let val = Float(sin(twoPiOverRate * Double(frame))) * amp
      let base = frame * safeChannels
      for ch in 0..<safeChannels {
        output[base + ch] = val
      }
    }
    return AudioClip(sampleRate: safeRate, channelCount: safeChannels, samples: output)
  }

  /// Decodes a pure-Swift RFC/RIFF WAV buffer (8/16/24/32-bit PCM or 32-bit IEEE Float).
  public static func decodeWAV(_ bytes: [UInt8]) throws(AudioCodecError) -> AudioClip {
    try WAVCodec.decode(bytes)
  }

  /// Decodes a pure-Swift AIFF buffer (`COMM` 80-bit extended sample rate + `SSND` big-endian PCM).
  public static func decodeAIFF(_ bytes: [UInt8]) throws(AudioCodecError) -> AudioClip {
    try AIFFCodec.decode(bytes)
  }

  /// Encodes this clip into a standard RIFF WAV byte buffer.
  public func encodeWAV(bitDepth: AudioBitDepth = .pcm16) -> [UInt8] {
    WAVCodec.encode(self, bitDepth: bitDepth)
  }

  /// Loads an audio file from disk, decoding WAV/AIFF directly in pure Swift and falling back to
  /// `MacMediaBridge.decodeAudioPCM` for compressed formats (MP3/AAC/M4A/FLAC/OGG) on macOS.
  public static func load(fromFile path: String) throws(AudioCodecError) -> AudioClip {
    guard !path.isEmpty else {
      throw .fileReadFailed("Empty path")
    }
    let url = URL(fileURLWithPath: path)
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch {
      throw .fileReadFailed(String(describing: error))
    }
    if data.count >= 12 {
      let prefix = Array(data.prefix(12))
      if AudioBinaryIO.matchesASCII(prefix, at: 0, "RIFF")
        && AudioBinaryIO.matchesASCII(prefix, at: 8, "WAVE")
      {
        return try decodeWAV(Array(data))
      }
      if AudioBinaryIO.matchesASCII(prefix, at: 0, "FORM")
        && AudioBinaryIO.matchesASCII(prefix, at: 8, "AIFF")
      {
        return try decodeAIFF(Array(data))
      }
    }
    guard MacMediaBridge.isAvailable else {
      throw .hardwareDecodeUnavailable
    }
    guard let decoded = MacMediaBridge.decodeAudioPCM(at: path) else {
      throw .fileReadFailed("Platform decoder could not decode '\(path)'")
    }
    return decoded
  }
}
