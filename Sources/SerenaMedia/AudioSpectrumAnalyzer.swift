public import SerenaCore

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

/// Instantaneous audio metering snapshot containing RMS level, peak level, and 16 logarithmic
/// frequency-band magnitudes normalized to `[0, 1]`.
@frozen
public struct AudioMeterSnapshot: Sendable, Equatable {
  public var rms: Float
  public var peak: Float
  public var bands: InlineArray<16, Float>

  public init(
    rms: Float = 0.0,
    peak: Float = 0.0,
    bands: InlineArray<16, Float> = InlineArray(repeating: 0.0)
  ) {
    self.rms = rms.isFinite ? min(max(rms, 0.0), 1.0) : 0.0
    self.peak = peak.isFinite ? min(max(peak, 0.0), 1.0) : 0.0
    var sanitized = InlineArray<16, Float>(repeating: 0.0)
    for idx in 0..<16 {
      let val = bands[idx]
      sanitized[idx] = val.isFinite ? min(max(val, 0.0), 1.0) : 0.0
    }
    self.bands = sanitized
  }

  public static let silent = Self()

  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.rms == rhs.rms && lhs.peak == rhs.peak else { return false }
    for idx in 0..<16 where lhs.bands[idx] != rhs.bands[idx] {
      return false
    }
    return true
  }
}

/// Real-time 16-band logarithmic FFT spectrum and RMS/peak analyzer designed for zero heap
/// allocations on the 120 Hz analysis hot path, feeding `SerenaCore.LiveBars` directly.
public struct AudioSpectrumAnalyzer: Sendable {
  public static let fftSize = 512
  public static let bandCount = 16

  /// Inclusive positive-frequency FFT bin ranges (`1...255`) partitioned logarithmically across
  /// 16 contiguous bands with zero frequency gaps.
  private static let bandBinRanges: InlineArray<16, SIMD2<Int>> = [
    SIMD2(1, 1),
    SIMD2(2, 2),
    SIMD2(3, 3),
    SIMD2(4, 5),
    SIMD2(6, 7),
    SIMD2(8, 10),
    SIMD2(11, 14),
    SIMD2(15, 20),
    SIMD2(21, 28),
    SIMD2(29, 39),
    SIMD2(40, 54),
    SIMD2(55, 75),
    SIMD2(76, 104),
    SIMD2(105, 144),
    SIMD2(145, 198),
    SIMD2(199, 255),
  ]

  public let sampleRate: Int
  public let smoothing: Float

  private var fftReal: InlineArray<512, Float>
  private var fftImag: InlineArray<512, Float>
  private var hannWindow: InlineArray<512, Float>
  private var twiddleCos: InlineArray<256, Float>
  private var twiddleSin: InlineArray<256, Float>
  private var previousBands: InlineArray<16, Float>

  public init(sampleRate: Int = 44_100, smoothing: Float = 0.0) {
    self.sampleRate = min(max(sampleRate, 8_000), AudioClip.maxSampleRate)
    self.smoothing = smoothing.isFinite ? min(max(smoothing, 0.0), 0.95) : 0.0
    self.fftReal = InlineArray(repeating: 0.0)
    self.fftImag = InlineArray(repeating: 0.0)
    var window = InlineArray<512, Float>(repeating: 0.0)
    let denom = Double(Self.fftSize - 1)
    for idx in 0..<Self.fftSize {
      window[idx] = Float(0.5 * (1.0 - cos((2.0 * Double.pi * Double(idx)) / denom)))
    }
    self.hannWindow = window
    var cosTable = InlineArray<256, Float>(repeating: 0.0)
    var sinTable = InlineArray<256, Float>(repeating: 0.0)
    for k in 0..<(Self.fftSize / 2) {
      let angle = -2.0 * Double.pi * Double(k) / Double(Self.fftSize)
      cosTable[k] = Float(cos(angle))
      sinTable[k] = Float(sin(angle))
    }
    self.twiddleCos = cosTable
    self.twiddleSin = sinTable
    self.previousBands = InlineArray(repeating: 0.0)
  }

  /// Resets temporal band smoothing state to silence.
  public mutating func reset() {
    previousBands = InlineArray(repeating: 0.0)
  }

  /// Analyzes interleaved PCM samples in a contiguous `Span<Float>` with zero heap allocations and
  /// optionally pushes the 16 band magnitudes straight into `liveBars`.
  @discardableResult
  public mutating func analyze(
    samples: Span<Float>,
    channelCount: Int = 1,
    gain: Float = 1.0,
    into liveBars: LiveBars? = nil
  ) -> AudioMeterSnapshot {
    let channels = max(channelCount, 1)
    let safeGain = gain.isFinite ? max(gain, 0.0) : 0.0
    let totalFrames = samples.count / channels
    if totalFrames == 0 || safeGain == 0.0 {
      var decayed = InlineArray<16, Float>(repeating: 0.0)
      if smoothing > 0.0 {
        for idx in 0..<16 {
          let next = previousBands[idx] * smoothing
          decayed[idx] = next < 0.001 ? 0.0 : next
        }
      }
      previousBands = decayed
      liveBars?.set(decayed)
      return AudioMeterSnapshot(rms: 0.0, peak: 0.0, bands: decayed)
    }

    let (rms, peak) = loadWindowedMono(samples: samples, channels: channels, gain: safeGain)
    executeRadix2FFT()
    let bands = extractLogBands()
    liveBars?.set(bands)
    return AudioMeterSnapshot(rms: rms, peak: peak, bands: bands)
  }

  /// Convenience overload analyzing an interleaved `[Float]` buffer with zero intermediate copies.
  @discardableResult
  public mutating func analyze(
    samples: [Float],
    channelCount: Int = 1,
    gain: Float = 1.0,
    into liveBars: LiveBars? = nil
  ) -> AudioMeterSnapshot {
    analyze(samples: samples.span, channelCount: channelCount, gain: gain, into: liveBars)
  }

  /// Analyzes a frame window inside `clip` starting at `frameOffset` with zero intermediate copy.
  @discardableResult
  public mutating func analyze(
    clip: AudioClip,
    atFrameOffset frameOffset: Int,
    frameCount: Int = 512,
    gain: Float = 1.0,
    into liveBars: LiveBars? = nil
  ) -> AudioMeterSnapshot {
    let ch = clip.channelCount
    let clampedStart = min(max(frameOffset, 0), clip.frameCount)
    let clampedCount = min(max(frameCount, 0), clip.frameCount - clampedStart)
    let startIdx = clampedStart * ch
    let endIdx = (clampedStart + clampedCount) * ch
    let slice = clip.samples.span.extracting(startIdx..<endIdx)
    return analyze(samples: slice, channelCount: ch, gain: gain, into: liveBars)
  }

  private mutating func loadWindowedMono(
    samples: Span<Float>,
    channels: Int,
    gain: Float
  ) -> (rms: Float, peak: Float) {
    let totalFrames = samples.count / channels
    let usedFrames = min(totalFrames, Self.fftSize)
    let invChannels = 1.0 / Float(channels)
    var sumSquares: Double = 0.0
    var peak: Float = 0.0

    let safeGain = Double(gain)
    for frame in 0..<usedFrames {
      let base = frame * channels
      var mono: Float = 0.0
      for ch in 0..<channels {
        let raw = samples[base + ch]
        let rawDouble = raw.isFinite ? Double(raw) : 0.0
        let scaled = rawDouble * safeGain
        let clamped: Double
        if scaled.isFinite {
          clamped = min(max(scaled, -1_000_000.0), 1_000_000.0)
        } else {
          clamped = scaled.sign == .minus ? -1_000_000.0 : 1_000_000.0
        }
        let s = Float(clamped)
        let mag = abs(s)
        if mag > peak {
          peak = mag
        }
        sumSquares += clamped * clamped
        mono += s
      }
      fftReal[frame] = (mono * invChannels) * hannWindow[frame]
      fftImag[frame] = 0.0
    }
    if usedFrames < Self.fftSize {
      for frame in usedFrames..<Self.fftSize {
        fftReal[frame] = 0.0
        fftImag[frame] = 0.0
      }
    }
    let sampleTotal = Double(usedFrames * channels)
    let rawRMS = sampleTotal > 0.0 ? sqrt(sumSquares / sampleTotal) : 0.0
    let rms: Float = rawRMS.isFinite ? Float(min(max(rawRMS, 0.0), 1.0)) : 1.0
    let safePeak: Float = peak.isFinite ? min(max(peak, 0.0), 1.0) : 1.0
    return (rms, safePeak)
  }

  private mutating func executeRadix2FFT() {
    let n = Self.fftSize
    var j = 0
    for i in 1..<n {
      var bit = n >> 1
      while (j & bit) != 0 {
        j ^= bit
        bit >>= 1
      }
      j ^= bit
      if i < j {
        let tmpR = fftReal[i]
        fftReal[i] = fftReal[j]
        fftReal[j] = tmpR
        let tmpI = fftImag[i]
        fftImag[i] = fftImag[j]
        fftImag[j] = tmpI
      }
    }

    var len = 2
    while len <= n {
      let half = len >> 1
      let step = n / len
      var start = 0
      while start < n {
        var twIndex = 0
        for k in 0..<half {
          let wr = twiddleCos[twIndex]
          let wi = twiddleSin[twIndex]
          let idx1 = start + k
          let idx2 = idx1 + half
          let tr = wr * fftReal[idx2] - wi * fftImag[idx2]
          let ti = wr * fftImag[idx2] + wi * fftReal[idx2]
          fftReal[idx2] = fftReal[idx1] - tr
          fftImag[idx2] = fftImag[idx1] - ti
          fftReal[idx1] += tr
          fftImag[idx1] += ti
          twIndex += step
        }
        start += len
      }
      len <<= 1
    }
  }

  private mutating func extractLogBands() -> InlineArray<16, Float> {
    // Coherent gain of the 512-point Hann window is N / 4 = 128 for a unit-amplitude sinusoid.
    let normScale: Double = 1.0 / (Double(Self.fftSize) * 0.25)
    var out = InlineArray<16, Float>(repeating: 0.0)
    let alpha = 1.0 - smoothing
    for band in 0..<Self.bandCount {
      let range = Self.bandBinRanges[band]
      var peakMag: Float = 0.0
      for bin in range.x...range.y {
        let re = Double(fftReal[bin])
        let im = Double(fftImag[bin])
        let rawMag = sqrt(re * re + im * im) * normScale
        let mag: Float = rawMag.isFinite ? Float(min(max(rawMag, 0.0), 1.0)) : 1.0
        if mag > peakMag {
          peakMag = mag
        }
      }
      // Mild perceptual compression mapping silence -> 0 and full-scale tones -> 1.
      let clamped = min(max(peakMag, 0.0), 1.0)
      let perceptual = clamped > 0.0 ? min(sqrt(clamped), 1.0) : 0.0
      let smoothed =
        smoothing > 0.0
        ? (previousBands[band] * smoothing + perceptual * alpha)
        : perceptual
      let finalLevel = smoothed < 0.001 ? 0.0 : min(max(smoothed, 0.0), 1.0)
      previousBands[band] = finalLevel
      out[band] = finalLevel
    }
    return out
  }
}
