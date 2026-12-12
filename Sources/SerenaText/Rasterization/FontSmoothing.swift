/// Stem darkening applied to grayscale R8 glyph masks.
@frozen
package enum FontSmoothingMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  /// Raw Windfoil coverage.
  case none = 0
  case light = 1
  case medium = 2
  case strong = 3
  /// Use `.light` on macOS and `.none` elsewhere.
  case platformDefault = 4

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

/// Boosts partial coverage within each scanline, preserving empty and fully covered pixels.
package enum FontSmoothingFilter {
  /// Bright foregrounds receive a smaller gain. The atlas does not sample the background.
  private static func stemDarkeningStrength(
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
        if raw == 0 || raw == 255 { continue }
        let center = Float(raw) * inv255
        let left = col > 0 ? Float(alpha[idx - 1]) * inv255 : 0.0
        let right = col + 1 < width ? Float(alpha[idx + 1]) * inv255 : 0.0
        // In addition to a local boost, pull partial edges toward denser horizontal neighbors.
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
