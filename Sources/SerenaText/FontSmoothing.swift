package import SerenaRender

/// Optical font smoothing strength replicating macOS CoreGraphics stem darkening
/// (`AppleFontSmoothing`).
@frozen
package enum FontSmoothingMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  /// Raw analytical Windfoil coverage with zero stem dilation.
  case none = 0
  /// Subtle horizontal stem weight boost matching macOS `AppleFontSmoothing = 1`.
  case light = 1
  /// Balanced horizontal stem weight boost matching macOS `AppleFontSmoothing = 2`.
  case medium = 2
  /// Pronounced horizontal stem weight boost matching macOS `AppleFontSmoothing = 3`.
  case strong = 3
  /// Platform default: resolves to `.light` on macOS and `.none` on Linux/Windows.
  case platformDefault = 4

  /// Resolves `.platformDefault` to a concrete smoothing strength for the active OS.
  @inlinable
  package var resolved: FontSmoothingMode {
    guard self == .platformDefault else { return self }
    #if os(macOS)
      return .light
    #else
      return .none
    #endif
  }
}

/// Physical horizontal LCD subpixel stripe ordering for `LCDSubpixelFilter`.
@frozen
package enum SubpixelLayout: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case rgb = 0
  case bgr = 1
}

/// CoreGraphics-matched horizontal stem darkening and luminance-aware alpha dilation filter.
///
/// Replicates macOS `AppleFontSmoothing` optical stem weight at 1x and 2x without vertical edge
/// blurring and strictly preserves zero-alpha exterior pixels.
package enum FontSmoothingFilter {
  /// Returns the normalized stem-darkening gain for `(mode, isLightOnDark)`.
  ///
  /// Dark text on light backgrounds receives full CoreGraphics stem darkening to counteract sRGB
  /// irradiation; light text on dark backgrounds receives a softer optical gain to avoid halation
  /// while preserving strict `.strong > .medium > .light > .none` monotonicity.
  @inlinable
  package static func stemDarkeningStrength(
    for mode: FontSmoothingMode,
    isLightOnDark: Bool
  ) -> Float {
    switch mode.resolved {
    case .none, .platformDefault:
      return 0.0
    case .light:
      return isLightOnDark ? 0.14 : 0.28
    case .medium:
      return isLightOnDark ? 0.28 : 0.52
    case .strong:
      return isLightOnDark ? 0.44 : 0.78
    }
  }

  /// Applies luminance-aware horizontal stem darkening to an R8 alpha coverage buffer.
  ///
  /// Strictly 1D horizontal along each scanline (never blurring vertical edges) and strictly
  /// zero-preserving on exterior `0`-alpha pixels.
  package static func apply(
    alpha: [UInt8],
    width: Int,
    height: Int,
    mode: FontSmoothingMode,
    isLightOnDark: Bool = false
  ) -> [UInt8] {
    let strength = stemDarkeningStrength(for: mode, isLightOnDark: isLightOnDark)
    guard strength > 0.0, width > 0 && height > 0 else { return alpha }
    let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
    guard !overflow && pixelCount <= alpha.count else { return alpha }

    var output = alpha
    let inv255: Float = 1.0 / 255.0
    for row in 0..<height {
      let rowOffset = row * width
      for col in 0..<width {
        let idx = rowOffset + col
        let raw = alpha[idx]
        if raw == 0 || raw == 255 {
          output[idx] = raw
          continue
        }
        let center = Float(raw) * inv255
        let left = col > 0 ? Float(alpha[idx - 1]) * inv255 : 0.0
        let right = col + 1 < width ? Float(alpha[idx + 1]) * inv255 : 0.0
        // Pull vertical-stem anti-aliased edges horizontally toward adjacent stem mass while
        // leaving uniform horizontal stroke edges unaffected.
        let horizPeak = max(left, right)
        let edgePull = max(horizPeak - center, 0.0)
        let oneMinusC = 1.0 - center
        let delta = strength * (0.55 * edgePull * oneMinusC + 0.45 * center * oneMinusC)
        let boosted = min(max(center + delta, 0.0), 1.0)
        output[idx] = UInt8((boosted * 255.0).rounded(.toNearestOrEven))
      }
    }
    return output
  }
}

/// ClearType/FreeType-matched 3× horizontal RGB subpixel coverage filter using a color-fringe-free
/// symmetric 5-tap FIR kernel (`[1/16, 4/16, 6/16, 4/16, 1/16]`).
package enum LCDSubpixelFilter {
  /// Normalized 5-tap symmetric FIR weights (`sum == 1.0`, exact energy conservation).
  package static let firWeights: [Float] = [
    1.0 / 16.0,
    4.0 / 16.0,
    6.0 / 16.0,
    4.0 / 16.0,
    1.0 / 16.0,
  ]

  /// Applies the 5-tap symmetric FIR filter across a 3× horizontally oversampled coverage buffer
  /// (`width * 3 * height` bytes) and outputs packed RGB/BGR triplets (`width * height * 3`).
  package static func filter(
    oversampledAlpha: [UInt8],
    width: Int,
    height: Int,
    layout: SubpixelLayout = .rgb
  ) -> [UInt8] {
    guard width > 0 && height > 0 else { return [] }
    let (subWidth, ov1) = width.multipliedReportingOverflow(by: 3)
    guard !ov1 else { return [] }
    let (totalBytes, ov2) = subWidth.multipliedReportingOverflow(by: height)
    guard !ov2 && totalBytes <= oversampledAlpha.count else { return [] }

    var output = [UInt8](repeating: 0, count: totalBytes)
    for row in 0..<height {
      let rowBase = row * subWidth
      for s in 0..<subWidth {
        let sM2 = s >= 2 ? Int(oversampledAlpha[rowBase + s - 2]) : 0
        let sM1 = s >= 1 ? Int(oversampledAlpha[rowBase + s - 1]) : 0
        let s0 = Int(oversampledAlpha[rowBase + s])
        let sP1 = s + 1 < subWidth ? Int(oversampledAlpha[rowBase + s + 1]) : 0
        let sP2 = s + 2 < subWidth ? Int(oversampledAlpha[rowBase + s + 2]) : 0
        // Exact integer arithmetic with half-up rounding: (1*a + 4*b + 6*c + 4*d + 1*e + 8) >> 4
        let weighted = sM2 + 4 * sM1 + 6 * s0 + 4 * sP1 + sP2
        let filtered = UInt8(min((weighted + 8) >> 4, 255))
        output[rowBase + s] = filtered
      }
      if layout == .bgr {
        for col in 0..<width {
          let base = rowBase + col * 3
          let tmp = output[base]
          output[base] = output[base + 2]
          output[base + 2] = tmp
        }
      }
    }
    return output
  }

  /// Evaluates 3× horizontal Windfoil outline coverage and runs the 5-tap FIR filter to produce
  /// color-fringe-free packed RGB/BGR subpixel masks (`width * height * 3` bytes).
  package static func rasterizeSubpixelMask(
    outlineStore: WindfoilOutlineStore,
    recordIndex: Int,
    scale: Float,
    minPxX: Int,
    maxPxY: Int,
    subpixelX: Float,
    width: Int,
    height: Int,
    layout: SubpixelLayout = .rgb
  ) -> [UInt8] {
    guard width > 0 && height > 0 && scale.isFinite && scale > 0.0 else { return [] }
    let (subWidth, ov1) = width.multipliedReportingOverflow(by: 3)
    guard !ov1 else { return [] }
    let (totalBytes, ov2) = subWidth.multipliedReportingOverflow(by: height)
    guard !ov2 else { return [] }

    var oversampled = [UInt8](repeating: 0, count: totalBytes)
    let third: Float = 1.0 / 3.0
    let sixth: Float = 1.0 / 6.0
    for row in 0..<height {
      let localY = Float(maxPxY) - Float(row) - 0.5
      let rowOffset = row * subWidth
      for s in 0..<subWidth {
        let localX = Float(minPxX) + Float(s) * third + sixth - subpixelX
        let cov = outlineStore.coverage(
          recordIndex: recordIndex,
          local: SIMD2(localX, localY),
          scale: scale,
          hw: 0.5,
          hx: sixth
        )
        if cov > 0.0 {
          let quantized = min(max((cov * 255.0).rounded(.toNearestOrEven), 0.0), 255.0)
          oversampled[rowOffset + s] = UInt8(quantized)
        }
      }
    }
    return filter(oversampledAlpha: oversampled, width: width, height: height, layout: layout)
  }
}
