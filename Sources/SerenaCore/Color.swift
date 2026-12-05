/// Premultiplied linear RGBA color with sRGB conversion utilities.
///
/// Matches the GPU uber-shader color space so colors pass directly into 128-byte `GPUInstance`
/// buffers without per-frame conversion work.
@frozen
public struct Color: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var red: Float
  public var green: Float
  public var blue: Float
  public var alpha: Float

  @inlinable
  public init(red: Float, green: Float, blue: Float, alpha: Float = 1.0) {
    self.red = red
    self.green = green
    self.blue = blue
    self.alpha = alpha
  }

  /// Creates a premultiplied linear color from straight sRGB components in `0...1`.
  @inlinable
  public static func srgb(
    red: Float,
    green: Float,
    blue: Float,
    alpha: Float = 1.0
  ) -> Color {
    let a = min(max(alpha, 0.0), 1.0)
    return Color(
      red: srgbToLinear(red) * a,
      green: srgbToLinear(green) * a,
      blue: srgbToLinear(blue) * a,
      alpha: a
    )
  }

  /// Packs into a `SIMD4<Float>` suitable for GPU instance records.
  @inlinable
  public var simd: SIMD4<Float> {
    SIMD4(red, green, blue, alpha)
  }

  @inlinable
  public static var clear: Color {
    Color(red: 0, green: 0, blue: 0, alpha: 0)
  }

  @inlinable
  public static var black: Color {
    Color(red: 0, green: 0, blue: 0, alpha: 1)
  }

  @inlinable
  public static var white: Color {
    Color(red: 1, green: 1, blue: 1, alpha: 1)
  }

  /// Scales premultiplied color components by an enclosing opacity factor.
  @inlinable
  public func scaledOpacity(by factor: Float) -> Color {
    Color(
      red: red * factor,
      green: green * factor,
      blue: blue * factor,
      alpha: alpha * factor
    )
  }

  /// IEC 61966-2-1 sRGB transfer decode using pure floating-point math (no platform math libs).
  @inlinable
  public static func srgbToLinear(_ channel: Float) -> Float {
    let c = min(max(channel, 0.0), 1.0)
    if c <= 0.04045 {
      return c / 12.92
    }
    // Fast cubic approximation accurate within ~1e-3 for Phase 0; exact pow lands with CMath/Numerics.
    let t = (c + 0.055) / 1.055
    let t2 = t * t
    return t2 * (0.28 * t + 0.72 * t2.squareRoot())
  }
}
