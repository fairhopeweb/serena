#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(WinSDK)
  private import WinSDK
#endif

/// Closed-form analytic spring parameterized by perceptual `(duration, bounce)`, matching SwiftUI
/// and Rune's `Spring::new(duration, bounce)`.
///
/// Supports underdamped (`bounce > 0`), critically damped (`bounce == 0`), and overdamped
/// (`bounce < 0`) regimes with exact velocity-preserving retargeting at any presentation timestamp.
@frozen
public struct Spring: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Perceptual response time in seconds.
  public let duration: Double
  /// Bounciness in `[-1, 1]`: `0` is critically damped, `> 0` underdamped, `< 0` overdamped.
  public let bounce: Double

  /// Natural angular frequency `omega = 2*pi / duration`.
  public let omega: Double
  /// Damping ratio `zeta`: `1 - bounce` when `bounce >= 0`, `1 / (1 + bounce)` when `bounce < 0`.
  public let zeta: Double

  public static let snappy = Spring(duration: 0.30, bounce: 0.0)
  public static let smooth = Spring(duration: 0.40, bounce: 0.0)
  public static let bouncy = Spring(duration: 0.45, bounce: 0.30)

  public init(duration: Double, bounce: Double = 0.0) {
    let clampedDuration = max(duration, 1e-4)
    let clampedBounce = min(max(bounce, -0.99), 0.99)
    self.duration = clampedDuration
    self.bounce = clampedBounce
    self.omega = (2.0 * Double.pi) / clampedDuration
    if clampedBounce >= 0.0 {
      self.zeta = 1.0 - clampedBounce
    } else {
      self.zeta = 1.0 / (1.0 + clampedBounce)
    }
  }

  /// Evaluated spring sample containing both position and instantaneous velocity.
  @frozen
  public struct Sample: BitwiseCopyable, Sendable, Equatable {
    public let value: Double
    public let velocity: Double

    @inlinable
    public init(value: Double, velocity: Double) {
      self.value = value
      self.velocity = velocity
    }
  }

  /// Evaluates the closed-form solution at elapsed time `t >= 0` starting from `(from, velocity)`
  /// toward `target`.
  public func sample(
    from: Double,
    to target: Double,
    initialVelocity velocity: Double = 0.0,
    elapsed t: Double
  ) -> Sample {
    if t <= 0.0 {
      return Sample(value: from, velocity: velocity)
    }
    let a = from - target
    if a == 0.0 && velocity == 0.0 {
      return Sample(value: target, velocity: 0.0)
    }

    let w = omega
    let z = zeta

    if abs(z - 1.0) < 1e-4 {
      // Critically damped: x(t) = target + (a + b*t) * e^(-w*t)
      let b = velocity + w * a
      let decay = exp(-w * t)
      let displacement = (a + b * t) * decay
      let vel = (b - w * (a + b * t)) * decay
      return Sample(value: target + displacement, velocity: vel)
    } else if z < 1.0 {
      // Underdamped: x(t) = target + e^(-sigma*t) * (a*cos(wd*t) + b*sin(wd*t))
      let sigma = z * w
      let wd = w * (1.0 - z * z).squareRoot()
      let b = (velocity + sigma * a) / wd
      let decay = exp(-sigma * t)
      let c = cos(wd * t)
      let s = sin(wd * t)
      let displacement = decay * (a * c + b * s)
      let vel = decay * ((b * wd - sigma * a) * c - (a * wd + sigma * b) * s)
      return Sample(value: target + displacement, velocity: vel)
    } else {
      // Overdamped: x(t) = target + c1*e^(r1*t) + c2*e^(r2*t)
      let root = (z * z - 1.0).squareRoot()
      let r1 = -w * (z - root)
      let r2 = -w * (z + root)
      let c1 = (velocity - r2 * a) / (r1 - r2)
      let c2 = a - c1
      let e1 = exp(r1 * t)
      let e2 = exp(r2 * t)
      let displacement = c1 * e1 + c2 * e2
      let vel = c1 * r1 * e1 + c2 * r2 * e2
      return Sample(value: target + displacement, velocity: vel)
    }
  }
}

/// Retained scalar spring track supporting zero-pop velocity-preserving retargeting.
@frozen
public struct ScalarTrack: BitwiseCopyable, Sendable, Equatable {
  public var spring: Spring
  public var startTime: Double
  public var from: Double
  public var target: Double
  public var initialVelocity: Double
  public var epsilon: Double

  public init(
    spring: Spring = .snappy,
    value: Double,
    at time: Double = 0.0,
    epsilon: Double = 1e-3
  ) {
    self.spring = spring
    self.startTime = time
    self.from = value
    self.target = value
    self.initialVelocity = 0.0
    self.epsilon = epsilon
  }

  public func sample(at time: Double) -> Spring.Sample {
    spring.sample(
      from: from,
      to: target,
      initialVelocity: initialVelocity,
      elapsed: max(0.0, time - startTime)
    )
  }

  /// Retargets to `newTarget` at `time`, preserving exact instantaneous `(value, velocity)`.
  public mutating func retarget(
    to newTarget: Double, at time: Double, spring newSpring: Spring? = nil
  ) {
    let current = sample(at: time)
    self.from = current.value
    self.initialVelocity = current.velocity
    self.target = newTarget
    self.startTime = time
    if let newSpring {
      self.spring = newSpring
    }
  }

  public func isSettled(at time: Double) -> Bool {
    let s = sample(at: time)
    return abs(s.value - target) <= epsilon && abs(s.velocity) <= epsilon * 10.0
  }
}
