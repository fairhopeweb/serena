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

  /// IEC 61966-2-1 sRGB transfer decode for a straight encoded channel.
  public static func srgbToLinear(_ channel: Float) -> Float {
    guard channel.isFinite else { return 0 }
    let c = min(max(channel, 0), 1)
    if c <= 0.04045 { return c / 12.92 }
    return SerenaMath.pow((c + 0.055) / 1.055, 2.4)
  }
}

/// Interpolation space for premultiplied colors.
@frozen
public enum ColorMixingSpace: Sendable, Hashable, BitwiseCopyable {
  case linearSRGB
  case oklab
}

extension Color {
  /// Blends premultiplied values, clamping the fraction to the interval from zero to one.
  public func mix(with other: Color, by fraction: Double, in space: ColorMixingSpace = .oklab)
    -> Color
  {
    let t = fraction.isFinite ? min(1, max(0, fraction)) : 0
    if t == 0 { return bounded }
    if t == 1 { return other.bounded }
    switch space {
    case .oklab:
      return OKLabColor.lerp(OKLabColor(self), OKLabColor(other), t: t).toColor()
    case .linearSRGB:
      let value = bounded.simd * Float(1 - t) + other.bounded.simd * Float(t)
      return Color(red: value.x, green: value.y, blue: value.z, alpha: value.w).bounded
    }
  }

  /// WCAG relative luminance of the unpremultiplied linear sRGB channels.
  public var relativeLuminance: Double {
    let color = bounded
    guard color.alpha > 0 else { return 0 }
    return
      (0.2126 * Double(color.red) + 0.7152 * Double(color.green)
      + 0.0722 * Double(color.blue)) / Double(color.alpha)
  }

  /// WCAG contrast of this foreground composited over the given background. A translucent
  /// background is composited over white first.
  public func contrastRatio(against background: Color) -> Double {
    let base = background.opaque(over: .white)
    let x = opaque(over: base).relativeLuminance
    let y = base.relativeLuminance
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
  }

  package func opaque(over background: Color) -> Color {
    let fg = bounded
    let bg = background.bounded
    let backdrop = bg.simd + SIMD4<Float>(repeating: 1 - bg.alpha)
    let rgb = fg.simd + backdrop * (1 - fg.alpha)
    return Color(red: rgb.x, green: rgb.y, blue: rgb.z)
  }

  private var bounded: Color {
    let alpha = alpha.isFinite ? min(1, max(0, alpha)) : 0
    func clamp(_ v: Float) -> Float { v.isFinite ? min(alpha, max(0, v)) : 0 }
    return Color(red: clamp(red), green: clamp(green), blue: clamp(blue), alpha: alpha)
  }
}
