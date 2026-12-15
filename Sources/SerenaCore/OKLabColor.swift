/// Premultiplied perceptual OKLab color (`L * alpha`, `a * alpha`, `b * alpha`, `alpha`) for
/// smooth, hue-preserving color animation without grey midpoints or black-fringe fades.
@frozen
public struct OKLabColor: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Premultiplied perceptual lightness (`L * alpha`).
  public var l: Double
  /// Premultiplied green-red opponent component (`a * alpha`).
  public var a: Double
  /// Premultiplied blue-yellow opponent component (`b * alpha`).
  public var b: Double
  /// Opacity in `[0, 1]`.
  public var alpha: Double

  @inlinable
  public init(l: Double, a: Double, b: Double, alpha: Double = 1.0) {
    self.l = l.isFinite ? l : 0.0
    self.a = a.isFinite ? a : 0.0
    self.b = b.isFinite ? b : 0.0
    self.alpha = alpha.isFinite ? alpha : 0.0
  }

  /// Converts a premultiplied linear `Color` into premultiplied `OKLab`.
  public init(_ color: Color) {
    guard color.red.isFinite && color.green.isFinite && color.blue.isFinite && color.alpha.isFinite
    else {
      self.l = 0.0
      self.a = 0.0
      self.b = 0.0
      self.alpha = 0.0
      return
    }
    let clampedAlpha = min(max(Double(color.alpha), 0.0), 1.0)
    if clampedAlpha <= 1e-6 {
      self.l = 0.0
      self.a = 0.0
      self.b = 0.0
      self.alpha = 0.0
      return
    }
    let invAlpha = 1.0 / clampedAlpha
    let (capL, okA, okB) = Self.linearToOKLab(
      r: Double(color.red) * invAlpha,
      g: Double(color.green) * invAlpha,
      b: Double(color.blue) * invAlpha
    )
    self.l = capL * clampedAlpha
    self.a = okA * clampedAlpha
    self.b = okB * clampedAlpha
    self.alpha = clampedAlpha
  }

  /// Converts premultiplied `OKLab` back into a premultiplied linear `Color`.
  public func toColor() -> Color {
    guard l.isFinite && a.isFinite && b.isFinite && alpha.isFinite else {
      return .clear
    }
    let clampedAlpha = min(max(alpha, 0.0), 1.0)
    if alpha <= 1e-6 || clampedAlpha <= 1e-6 {
      return .clear
    }
    let invAlpha = 1.0 / alpha
    let (lr, lg, lb) = Self.oklabToLinear(l: l * invAlpha, a: a * invAlpha, b: b * invAlpha)
    guard lr.isFinite && lg.isFinite && lb.isFinite else { return .clear }
    let r = min(max(lr, 0.0), 1.0) * clampedAlpha
    let g = min(max(lg, 0.0), 1.0) * clampedAlpha
    let bChannel = min(max(lb, 0.0), 1.0) * clampedAlpha
    return Color(red: Float(r), green: Float(g), blue: Float(bChannel), alpha: Float(clampedAlpha))
  }

  /// Linearly interpolates two premultiplied `OKLab` colors.
  @inlinable
  package static func lerp(_ from: Self, _ to: Self, t: Double) -> Self {
    let safeT = t.isFinite ? t : 0.0
    return Self(
      l: from.l + (to.l - from.l) * safeT,
      a: from.a + (to.a - from.a) * safeT,
      b: from.b + (to.b - from.b) * safeT,
      alpha: from.alpha + (to.alpha - from.alpha) * safeT
    )
  }

  /// Björn Ottosson's linear sRGB -> OKLab transform.
  package static func linearToOKLab(
    r: Double,
    g: Double,
    b: Double
  ) -> (l: Double, a: Double, b: Double) {
    let lRoot = cubeRoot(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    let mRoot = cubeRoot(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    let sRoot = cubeRoot(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    let capL = 0.2104542553 * lRoot + 0.7936177850 * mRoot - 0.0040720468 * sRoot
    let okA = 1.9779984951 * lRoot - 2.4285922050 * mRoot + 0.4505937099 * sRoot
    let okB = 0.0259040371 * lRoot + 0.7827717662 * mRoot - 0.8086757660 * sRoot
    return (capL, okA, okB)
  }

  package static func cubeRoot(_ x: Double) -> Double {
    if x == 0.0 || !x.isFinite { return x }
    let mag = SerenaMath.pow(abs(x), 1.0 / 3.0)
    return x < 0.0 ? -mag : mag
  }

  /// Björn Ottosson's OKLab -> linear sRGB inverse transform.
  package static func oklabToLinear(
    l: Double,
    a: Double,
    b: Double
  ) -> (r: Double, g: Double, b: Double) {
    let lPrime = l + 0.3963377774 * a + 0.2158037573 * b
    let mPrime = l - 0.1055613458 * a - 0.0638541728 * b
    let sPrime = l - 0.0894841775 * a - 1.2914855480 * b
    let lCubed = lPrime * lPrime * lPrime
    let mCubed = mPrime * mPrime * mPrime
    let sCubed = sPrime * sPrime * sPrime
    let r = 4.0767416621 * lCubed - 3.3077115913 * mCubed + 0.2309699292 * sCubed
    let g = -1.2684380046 * lCubed + 2.6097574011 * mCubed - 0.3413193965 * sCubed
    let bChannel = -0.0041960863 * lCubed - 0.7034186147 * mCubed + 1.7076147010 * sCubed
    return (r, g, bChannel)
  }
}
