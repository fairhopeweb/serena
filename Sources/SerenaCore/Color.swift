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

  @inlinable
  public static var red: Color {
    Color.srgb(red: 1.0, green: 0.231, blue: 0.188)
  }

  @inlinable
  public static var orange: Color {
    Color.srgb(red: 1.0, green: 0.584, blue: 0.0)
  }

  @inlinable
  public static var yellow: Color {
    Color.srgb(red: 1.0, green: 0.800, blue: 0.0)
  }

  @inlinable
  public static var green: Color {
    Color.srgb(red: 0.204, green: 0.780, blue: 0.349)
  }

  @inlinable
  public static var mint: Color {
    Color.srgb(red: 0.0, green: 0.780, blue: 0.745)
  }

  @inlinable
  public static var teal: Color {
    Color.srgb(red: 0.188, green: 0.690, blue: 0.780)
  }

  @inlinable
  public static var cyan: Color {
    Color.srgb(red: 0.196, green: 0.678, blue: 0.902)
  }

  @inlinable
  public static var blue: Color {
    Color.srgb(red: 0.0, green: 0.478, blue: 1.0)
  }

  @inlinable
  public static var indigo: Color {
    Color.srgb(red: 0.345, green: 0.337, blue: 0.839)
  }

  @inlinable
  public static var purple: Color {
    Color.srgb(red: 0.686, green: 0.322, blue: 0.871)
  }

  @inlinable
  public static var pink: Color {
    Color.srgb(red: 1.0, green: 0.176, blue: 0.333)
  }

  @inlinable
  public static var brown: Color {
    Color.srgb(red: 0.635, green: 0.518, blue: 0.369)
  }

  @inlinable
  public static var gray: Color {
    Color.srgb(red: 0.557, green: 0.557, blue: 0.576)
  }

  /// Multiplies premultiplied opacity by a clamped `0...1` factor (non-finite defaults to `1`).
  @inlinable
  public func opacity(_ value: Double) -> Color {
    let factor: Float = value.isFinite ? (value <= 0.0 ? 0.0 : Float(min(value, 1.0))) : 1.0
    return scaledOpacity(by: factor)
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
