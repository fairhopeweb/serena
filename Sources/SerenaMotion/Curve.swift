private import SerenaCore

/// Unit CSS `cubic-bezier(x1, y1, x2, y2)` easing curve solved with safeguarded Newton-Raphson
/// iteration and bisection fallback.
@frozen
public struct CubicBezier: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let x1: Double
  public let y1: Double
  public let x2: Double
  public let y2: Double

  public static let linear = Self(x1: 0.0, y1: 0.0, x2: 1.0, y2: 1.0)
  public static let ease = Self(x1: 0.25, y1: 0.1, x2: 0.25, y2: 1.0)
  public static let easeIn = Self(x1: 0.42, y1: 0.0, x2: 1.0, y2: 1.0)
  public static let easeOut = Self(x1: 0.0, y1: 0.0, x2: 0.58, y2: 1.0)
  public static let easeInOut = Self(x1: 0.42, y1: 0.0, x2: 0.58, y2: 1.0)

  /// Creates a unit cubic Bézier curve, clamping `x1` and `x2` to `[0, 1]` per CSS Easing.
  @inlinable
  public init(x1: Double, y1: Double, x2: Double, y2: Double) {
    self.x1 = x1.isFinite ? min(max(x1, 0.0), 1.0) : 0.0
    self.y1 = y1.isFinite ? y1 : 0.0
    self.x2 = x2.isFinite ? min(max(x2, 0.0), 1.0) : 1.0
    self.y2 = y2.isFinite ? y2 : 1.0
  }

  /// Evaluates eased progress `y` at normalized time `x` in `[0, 1]`.
  @inlinable
  public func evaluate(_ x: Double) -> Double {
    evaluateWithSlope(x).value
  }

  /// Evaluates `(y, dy/dx)` at normalized time `x` in `[0, 1]`.
  ///
  /// Boundary slopes at `x <= 0` and `x >= 1` use exact higher-order derivative limits.
  public func evaluateWithSlope(_ x: Double) -> (value: Double, slope: Double) {
    if x.isNaN {
      return (0.0, boundarySlopeAtZero())
    }
    if x1 == y1 && x2 == y2 {
      return (min(max(x, 0.0), 1.0), 1.0)
    }
    if x <= 0.0 {
      return (0.0, boundarySlopeAtZero())
    }
    if x >= 1.0 {
      return (1.0, boundarySlopeAtOne())
    }
    let t = solveParameter(forX: x)
    let (ay, by, cy) = Self.coefficients(y1, y2)
    let y = ((ay * t + by) * t + cy) * t
    return (y, interiorSlope(at: t))
  }

  @inline(__always)
  private static func coefficients(_ p1: Double, _ p2: Double) -> (Double, Double, Double) {
    let c = 3.0 * p1
    let b = 3.0 * (p2 - p1) - c
    let a = 1.0 - c - b
    return (a, b, c)
  }

  private static func clampedSlope(dy: Double, dx: Double) -> Double {
    if abs(dx) < 1e-15 || abs(dy) > 1e3 * abs(dx) {
      if dy == 0.0 {
        return 0.0
      }
      return dy > 0.0 ? 1e3 : -1e3
    }
    return dy / dx
  }

  private func boundarySlopeAtZero() -> Double {
    if x1 != 0.0 || y1 != 0.0 {
      return Self.clampedSlope(dy: y1, dx: x1)
    }
    if x2 != 0.0 || y2 != 0.0 {
      return Self.clampedSlope(dy: y2, dx: x2)
    }
    return 1.0
  }

  private func boundarySlopeAtOne() -> Double {
    let dx1 = 1.0 - x2
    let dy1 = 1.0 - y2
    if dx1 != 0.0 || dy1 != 0.0 {
      return Self.clampedSlope(dy: dy1, dx: dx1)
    }
    let dx2 = 1.0 - x1
    let dy2 = 1.0 - y1
    if dx2 != 0.0 || dy2 != 0.0 {
      return Self.clampedSlope(dy: dy2, dx: dx2)
    }
    return 1.0
  }

  private func interiorSlope(at t: Double) -> Double {
    let (ax, bx, cx) = Self.coefficients(x1, x2)
    let (ay, by, cy) = Self.coefficients(y1, y2)
    let dx = (3.0 * ax * t + 2.0 * bx) * t + cx
    let dy = (3.0 * ay * t + 2.0 * by) * t + cy
    return Self.clampedSlope(dy: dy, dx: dx)
  }

  private func solveParameter(forX x: Double) -> Double {
    let eps = 1e-12
    let (ax, bx, cx) = Self.coefficients(x1, x2)
    var lo = 0.0
    var hi = 1.0
    var t = x

    for _ in 0..<10 {
      let sampleX = ((ax * t + bx) * t + cx) * t
      let err = sampleX - x
      if abs(err) < eps {
        return t
      }
      if err < 0.0 {
        lo = t
      } else {
        hi = t
      }
      let dx = (3.0 * ax * t + 2.0 * bx) * t + cx
      if abs(dx) < 1e-12 {
        break
      }
      let next = t - err / dx
      t = (next <= lo || next >= hi) ? 0.5 * (lo + hi) : next
    }

    for _ in 0..<60 {
      t = 0.5 * (lo + hi)
      let err = (((ax * t + bx) * t + cx) * t) - x
      if abs(err) < eps {
        return t
      }
      if err < 0.0 {
        lo = t
      } else {
        hi = t
      }
    }
    return 0.5 * (lo + hi)
  }
}

/// Exponential velocity decay (`v(t) = v0 * e^(-rate * t)`) for inertial scroll and fling motion,
/// with exact projection and rubber-band overscroll clamping.
@frozen
public struct DecayCurve: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Exponential decay rate constant `k` in `1 / seconds`.
  public let rate: Double

  /// Standard iOS-like scroll deceleration (`0.998` per ms, `k ≈ 2.002 / s`).
  public static let normal = Self(rate: 2.0020026706730793)
  /// Fast scroll deceleration (`0.99` per ms, `k ≈ 10.050 / s`).
  public static let fast = Self(rate: 10.05033585350144)

  /// Creates a decay curve from an explicit exponential rate `k` in `1 / seconds`.
  @inlinable
  public init(rate: Double) {
    self.rate = rate.isFinite ? max(rate, 1e-4) : Self.normal.rate
  }

  /// Creates a decay curve from a per-millisecond deceleration factor `r` in `(0, 1)`.
  public init(decelerationRate: Double) {
    guard decelerationRate.isFinite else {
      self.rate = Self.normal.rate
      return
    }
    let clamped = min(max(decelerationRate, 1e-6), 1.0 - 1e-6)
    self.rate = max(-1000.0 * SerenaMath.log(clamped), 1e-4)
  }

  /// Evaluates `(value, velocity)` at elapsed time `t >= 0` starting from `(from, velocity)`.
  package func sample(
    from: Double,
    initialVelocity velocity: Double,
    elapsed t: Double
  ) -> Spring.Sample {
    let safeFrom = from.isFinite ? from : 0.0
    let safeVel = velocity.isFinite ? velocity : 0.0
    if t.isNaN || t <= 0.0 {
      return Spring.Sample(value: safeFrom, velocity: safeVel)
    }
    if !t.isFinite || rate * t > 700.0 {
      return Spring.Sample(value: safeFrom + safeVel / rate, velocity: 0.0)
    }
    let decayFactor = SerenaMath.exp(-rate * t)
    let displacement = (safeVel / rate) * (1.0 - decayFactor)
    return Spring.Sample(value: safeFrom + displacement, velocity: safeVel * decayFactor)
  }

  /// Exact projected resting value as `t -> infinity`: `from + velocity / rate`.
  @inlinable
  package func project(from: Double, velocity: Double) -> Double {
    let safeFrom = from.isFinite ? from : 0.0
    let safeVel = velocity.isFinite ? velocity : 0.0
    return safeFrom + safeVel / rate
  }

  /// Exact time in seconds until `|v(t)| <= velocityEpsilon` and remaining offset is within
  /// `positionEpsilon`.
  package func settlingTime(
    initialVelocity velocity: Double,
    positionEpsilon: Double = 1e-3,
    velocityEpsilon: Double = 1e-2
  ) -> Double {
    guard velocity.isFinite else {
      return 0.0
    }
    let speed = abs(velocity)
    if speed == 0.0 {
      return 0.0
    }
    let pEps = positionEpsilon.isFinite ? max(positionEpsilon, 1e-9) : 1e-3
    let vEps = velocityEpsilon.isFinite ? max(velocityEpsilon, 1e-9) : 1e-2
    let distance = speed / rate
    let tPos = distance > pEps ? SerenaMath.log(distance / pEps) / rate : 0.0
    let tVel = speed > vEps ? SerenaMath.log(speed / vEps) / rate : 0.0
    let t = max(tPos, tVel)
    return t.isFinite ? min(max(t, 0.0), 120.0) : 120.0
  }

  /// Odd, sublinear rubber-band mapping (`f(x) = (1 - 1 / (|x| * c / d + 1)) * d`).
  @inlinable
  package static func rubberBand(
    overshoot: Double,
    dimension: Double,
    coefficient: Double = 0.55
  ) -> Double {
    guard overshoot.isFinite && dimension.isFinite && coefficient.isFinite else {
      return 0.0
    }
    if dimension <= 0.0 || overshoot == 0.0 {
      return 0.0
    }
    let c = max(coefficient, 0.0)
    let x = abs(overshoot)
    let magnitude = (1.0 - 1.0 / (x * c / dimension + 1.0)) * dimension
    return overshoot < 0.0 ? -magnitude : magnitude
  }

  /// Exact inverse of `rubberBand(overshoot:dimension:coefficient:)`.
  @inlinable
  package static func inverseRubberBand(
    offset: Double,
    dimension: Double,
    coefficient: Double = 0.55
  ) -> Double {
    guard offset.isFinite && dimension.isFinite && coefficient.isFinite else {
      return 0.0
    }
    if dimension <= 0.0 || offset == 0.0 {
      return 0.0
    }
    if coefficient <= 1e-9 {
      return offset
    }
    let clampedMag = min(abs(offset), dimension * 0.9999)
    let raw = (clampedMag * dimension) / (coefficient * (dimension - clampedMag))
    return offset < 0.0 ? -raw : raw
  }

  /// Clamps `value` to `[lowerBound, upperBound]`, applying rubber-band resistance outside bounds.
  @inlinable
  package static func rubberBandClamp(
    _ value: Double,
    min lowerBound: Double,
    max upperBound: Double,
    dimension: Double,
    coefficient: Double = 0.55
  ) -> Double {
    guard value.isFinite else {
      return lowerBound.isFinite ? lowerBound : 0.0
    }
    if value < lowerBound {
      return lowerBound
        + rubberBand(overshoot: value - lowerBound, dimension: dimension, coefficient: coefficient)
    }
    if value > upperBound {
      return upperBound
        + rubberBand(overshoot: value - upperBound, dimension: dimension, coefficient: coefficient)
    }
    return value
  }

  /// Maps a rubber-banded `offset` back to raw drag coordinates outside `[lowerBound, upperBound]`.
  @inlinable
  package static func inverseRubberBandClamp(
    _ offset: Double,
    min lowerBound: Double,
    max upperBound: Double,
    dimension: Double,
    coefficient: Double = 0.55
  ) -> Double {
    guard offset.isFinite else {
      return lowerBound.isFinite ? lowerBound : 0.0
    }
    if offset < lowerBound {
      return lowerBound
        + inverseRubberBand(
          offset: offset - lowerBound,
          dimension: dimension,
          coefficient: coefficient
        )
    }
    if offset > upperBound {
      return upperBound
        + inverseRubberBand(
          offset: offset - upperBound,
          dimension: dimension,
          coefficient: coefficient
        )
    }
    return offset
  }
}

/// Unified animation curve specification for `AnimationStore` and `MotionScene`.
@frozen
public enum MotionCurve: BitwiseCopyable, Sendable, Equatable, Hashable {
  case spring(Spring)
  case tween(duration: Double, easing: CubicBezier)
  case decay(DecayCurve)
  case instant

  @inlinable
  public static func linear(duration: Double) -> Self {
    .tween(duration: duration, easing: .linear)
  }

  @inlinable
  public static func easeOut(duration: Double) -> Self {
    .tween(duration: duration, easing: .easeOut)
  }

  @inlinable
  public static func easeInOut(duration: Double) -> Self {
    .tween(duration: duration, easing: .easeInOut)
  }

  /// Perceptual completion duration in seconds.
  @inlinable
  public var logicalDuration: Double {
    switch self {
    case .spring(let spring):
      return spring.duration
    case .tween(let duration, _):
      return duration.isFinite ? max(duration, 0.0) : 0.0
    case .decay(let decay):
      return 1.0 / decay.rate
    case .instant:
      return 0.0
    }
  }

  /// Whether this curve snaps immediately with no animated duration.
  @inlinable
  public var isInstant: Bool {
    switch self {
    case .instant:
      return true
    case .tween(let duration, _):
      return !duration.isFinite || duration <= 0.0
    case .spring, .decay:
      return false
    }
  }
}
