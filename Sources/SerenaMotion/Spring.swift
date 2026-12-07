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

  public static let snappy = Self(duration: 0.30, bounce: 0.0)
  public static let smooth = Self(duration: 0.40, bounce: 0.0)
  public static let bouncy = Self(duration: 0.45, bounce: 0.30)
  /// Critically damped scroll boundary bounce-back spring matching macOS `NSScrollView`.
  public static let scrollBounce = Self(duration: 0.42, bounce: 0.0)

  public init(duration: Double, bounce: Double = 0.0) {
    let safeDuration = duration.isFinite ? max(duration, 1e-4) : 0.30
    let safeBounce = bounce.isFinite ? min(max(bounce, -0.99), 0.99) : 0.0
    self.duration = safeDuration
    self.bounce = safeBounce
    self.omega = (2.0 * Double.pi) / safeDuration
    if safeBounce >= 0.0 {
      self.zeta = 1.0 - safeBounce
    } else {
      self.zeta = 1.0 / (1.0 + safeBounce)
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
    guard from.isFinite && target.isFinite else {
      let safeTarget = target.isFinite ? target : (from.isFinite ? from : 0.0)
      return Sample(value: safeTarget, velocity: 0.0)
    }
    let v0 = velocity.isFinite ? velocity : 0.0
    if t.isNaN || t <= 0.0 {
      return Sample(value: from, velocity: v0)
    }
    if !t.isFinite {
      return Sample(value: target, velocity: 0.0)
    }
    let a = from - target
    if a == 0.0 && v0 == 0.0 {
      return Sample(value: target, velocity: 0.0)
    }

    let w = omega
    let z = zeta

    if abs(z - 1.0) < 1e-4 {
      if w * t > 700.0 {
        return Sample(value: target, velocity: 0.0)
      }
      let b = v0 + w * a
      let decay = exp(-w * t)
      let displacement = (a + b * t) * decay
      let vel = (b - w * (a + b * t)) * decay
      return Sample(value: target + displacement, velocity: vel)
    } else if z < 1.0 {
      let sigma = z * w
      if sigma * t > 700.0 {
        return Sample(value: target, velocity: 0.0)
      }
      let wd = w * (1.0 - z * z).squareRoot()
      let b = (v0 + sigma * a) / wd
      let decay = exp(-sigma * t)
      let c = cos(wd * t)
      let s = sin(wd * t)
      let displacement = decay * (a * c + b * s)
      let vel = decay * ((b * wd - sigma * a) * c - (a * wd + sigma * b) * s)
      return Sample(value: target + displacement, velocity: vel)
    } else {
      let root = (z * z - 1.0).squareRoot()
      let r1 = -w / (z + root)
      let r2 = -w * (z + root)
      if -r1 * t > 700.0 {
        return Sample(value: target, velocity: 0.0)
      }
      let c1 = (v0 - r2 * a) / (r1 - r2)
      let c2 = a - c1
      let e1 = exp(r1 * t)
      let e2 = (-r2 * t > 700.0) ? 0.0 : exp(r2 * t)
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
    let safeValue = value.isFinite ? value : 0.0
    self.spring = spring
    self.startTime = time.isFinite ? time : 0.0
    self.from = safeValue
    self.target = safeValue
    self.initialVelocity = 0.0
    self.epsilon = epsilon.isFinite ? max(epsilon, 1e-9) : 1e-3
  }

  public func sample(at time: Double) -> Spring.Sample {
    let elapsed = time.isFinite ? max(0.0, time - startTime) : (time > 0.0 ? .infinity : 0.0)
    return spring.sample(
      from: from,
      to: target,
      initialVelocity: initialVelocity,
      elapsed: elapsed
    )
  }

  /// Retargets to `newTarget` at `time`, preserving exact instantaneous `(value, velocity)`.
  public mutating func retarget(
    to newTarget: Double,
    at time: Double,
    spring newSpring: Spring? = nil
  ) {
    guard newTarget.isFinite && time.isFinite else {
      return
    }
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
