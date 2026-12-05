public import SerenaMotion
public import SerenaRender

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

/// Strictly 48-byte GPU spring track matching `struct SpringTrack` in `springs.wgsl`.
///
/// Closed-form coefficients are precomputed once at retarget across all three damping regimes
/// (`kind`: `0` rest/constant, `1` underdamped, `2` critically damped, `3` overdamped).
@frozen
public struct GPUSpringTrack: BitwiseCopyable, Sendable, Equatable {
  /// Closed-form regime coefficients matching `SpringTrack.abcd` (offset 0, 16 bytes).
  public var abcd: SIMD4<Float>
  /// Decay/frequency rates `[sigma, wd]` or `[omega, 0]` (offset 16, 8 bytes).
  public var rates: SIMD2<Float>
  /// Target value `goal` (offset 24, 4 bytes).
  public var target: Float
  /// Regime tag: `0` rest, `1` underdamped, `2` critical, `3` overdamped (offset 28, 4 bytes).
  public var kind: UInt32
  /// Split start timestamp `[floor(t0), frac(t0)]` (offset 32, 8 bytes).
  public var start: SIMD2<Float>
  /// Tail-settled duration in seconds (offset 40, 4 bytes).
  public var duration: Float
  /// Explicit ABI tail padding (offset 44, 4 bytes).
  public var pad: Float

  private static let maxSettleSeconds: Double = 120.0

  /// Splits a `Double` presentation timestamp in `[0, 2^24)` into `[floor(t), frac(t)]` so GPU
  /// vertex shaders preserve sub-frame precision after days of uptime.
  @inlinable
  public static func splitTime(_ time: Double) -> SIMD2<Float> {
    precondition(
      time.isFinite && time >= 0.0 && time < 16_777_216.0,
      "GPU spring timestamp must be finite and in [0, 16_777_216)"
    )
    let hi = time.rounded(.down)
    return SIMD2(Float(hi), Float(time - hi))
  }

  /// Creates a constant (already-settled) GPU spring track at `value`.
  public static func constant(_ value: Float) -> Self {
    precondition(value.isFinite, "GPUSpringTrack value must be finite")
    return Self(
      abcd: .zero,
      rates: .zero,
      target: value,
      kind: 0,
      start: .zero,
      duration: 0.0,
      pad: 0.0
    )
  }

  @inlinable
  public init(
    abcd: SIMD4<Float>,
    rates: SIMD2<Float>,
    target: Float,
    kind: UInt32,
    start: SIMD2<Float>,
    duration: Float,
    pad: Float = 0.0
  ) {
    self.abcd = abcd
    self.rates = rates
    self.target = target
    self.kind = kind
    self.start = start
    self.duration = duration
    self.pad = pad
  }

  /// Compiles a closed-form `GPUSpringTrack` from a `SerenaMotion.Spring` retarget.
  public init(
    spring: Spring,
    startTime: Double,
    from: Float,
    target: Float,
    initialVelocity velocity: Float = 0.0,
    epsilon: Float = 0.001
  ) {
    precondition(
      from.isFinite && target.isFinite && velocity.isFinite && epsilon.isFinite && epsilon > 0.0,
      "GPUSpringTrack inputs must be finite with positive epsilon"
    )
    let a = Double(from) - Double(target)
    let v0 = Double(velocity)
    let posEps = Double(epsilon)
    let velEps = posEps * 10.0
    let w = spring.omega
    let z = spring.zeta
    let split = Self.splitTime(startTime)

    if a == 0.0 && v0 == 0.0 {
      self.init(
        abcd: .zero, rates: .zero, target: target, kind: 0, start: split, duration: 0.0, pad: 0.0)
      return
    }

    if abs(z - 1.0) < 1e-4 {
      let b = v0 + w * a
      let c2 = b - w * a
      let c3 = -w * b
      let settle = Self.settleCritical(
        a: a, b: b, c2: c2, c3: c3, omega: w, posEps: posEps, velEps: velEps
      )
      self.init(
        abcd: SIMD4(Float(a), Float(b), Float(c2), Float(c3)),
        rates: SIMD2(Float(w), 0.0),
        target: target,
        kind: 2,
        start: split,
        duration: Float(settle)
      )
    } else if z < 1.0 {
      let sigma = z * w
      let wd = w * (1.0 - z * z).squareRoot()
      let b = (v0 + sigma * a) / wd
      let c2 = b * wd - sigma * a
      let c3 = -(a * wd + sigma * b)
      let ampPos = hypot(a, b)
      let ampVel = hypot(c2, c3)
      let tp = ampPos > posEps ? log(ampPos / posEps) / sigma : 0.0
      let tv = ampVel > velEps ? log(ampVel / velEps) / sigma : 0.0
      let rawSettle = max(tp, tv)
      let settle =
        rawSettle.isFinite ? min(max(rawSettle, 0.0), Self.maxSettleSeconds) : Self.maxSettleSeconds
      self.init(
        abcd: SIMD4(Float(a), Float(b), Float(c2), Float(c3)),
        rates: SIMD2(Float(sigma), Float(wd)),
        target: target,
        kind: 1,
        start: split,
        duration: Float(settle)
      )
    } else {
      let root = (z * z - 1.0).squareRoot()
      let r1 = -w / (z + root)
      let r2 = -w * (z + root)
      let c1 = (v0 - r2 * a) / (r1 - r2)
      let c2 = a - c1
      let settle = Self.settleOverdamped(
        c1: c1, c2: c2, r1: r1, r2: r2, posEps: posEps, velEps: velEps
      )
      self.init(
        abcd: SIMD4(Float(c1), Float(c2), Float(r1), Float(r2)),
        rates: .zero,
        target: target,
        kind: 3,
        start: split,
        duration: Float(settle)
      )
    }
  }

  /// Presentation timestamp when this track reaches its settled tail bound.
  @inlinable
  public var settleAt: Double {
    Double(start.x) + Double(start.y) + Double(duration)
  }

  /// Returns `true` for rest/constant tracks that require no ongoing animation.
  @inlinable
  public var isRest: Bool {
    kind == 0 || !duration.isFinite || duration <= 0.0
  }

  /// Returns `true` when this track is actively animating at `time`.
  @inlinable
  public func isAnimating(at time: Double) -> Bool {
    !isRest && time.isFinite && time < settleAt
  }

  /// Exact port of `spring_exp` in `springs.wgsl` matching GPU overdamped exponential accuracy.
  @inlinable
  public static func springExp(_ x: Float) -> Float {
    if x.isNaN || x < -87.0 { return 0.0 }
    let xc = min(max(x, -87.0), 88.0)
    let k = (xc * 1.4426950408889634).rounded(.toNearestOrEven)
    let r0 = xc.addingProduct(-k, 0.69314575)
    let r = r0.addingProduct(-k, 0.0000014286068)
    let r2 = r * r
    let a: Float = 1.0 + r
    let b = Float(0.5).addingProduct(r, 1.0 / 6.0)
    let c = Float(1.0 / 24.0).addingProduct(r, 1.0 / 120.0)
    let p2 = c.addingProduct(r2, 1.0 / 720.0)
    let p1 = b.addingProduct(r2, p2)
    let p = a.addingProduct(r2, p1)
    let exponentBits = UInt32(Int32(k) + 127) << 23
    return p * Float(bitPattern: exponentBits)
  }

  /// Evaluates `(value, velocity)` using the exact `Float` vertex-shader arithmetic of `spring_sample`.
  public func sampleSIMD(at time: SIMD2<Float>) -> SIMD2<Float> {
    guard target.isFinite else { return .zero }
    if isRest { return SIMD2(target, 0.0) }
    guard start.x.isFinite && start.y.isFinite else { return SIMD2(target, 0.0) }
    if time.x.isNaN || time.y.isNaN {
      return SIMD2(target, 0.0)
    }
    if time.x == -.infinity || time.y == -.infinity {
      return evaluateAtElapsed(0.0)
    }
    if !time.x.isFinite || !time.y.isFinite {
      return SIMD2(target, 0.0)
    }
    let whole: Float
    if abs(time.x) < 16_777_216.0 && abs(start.x) < 16_777_216.0 {
      whole = Float(Int32(time.x) - Int32(start.x))
    } else {
      whole = time.x - start.x
    }
    let t = max(whole + (time.y - start.y), 0.0)
    if !t.isFinite || t >= duration {
      return SIMD2(target, 0.0)
    }
    return evaluateAtElapsed(t)
  }

  /// Evaluates `(value, velocity)` at `time` in seconds, matching `springs.wgsl` vertex evaluation.
  public func sample(at time: Double) -> Spring.Sample {
    let safeTarget = target.isFinite ? Double(target) : 0.0
    if isRest || time.isNaN || !start.x.isFinite || !start.y.isFinite {
      return Spring.Sample(value: safeTarget, velocity: 0.0)
    }
    let startSeconds = Double(start.x) + Double(start.y)
    if time >= settleAt {
      return Spring.Sample(value: safeTarget, velocity: 0.0)
    }
    if time <= startSeconds {
      let eval0 = evaluateAtElapsed(0.0)
      return Spring.Sample(value: Double(eval0.x), velocity: Double(eval0.y))
    }
    if time >= 0.0 && time < 16_777_216.0 {
      let evaluated = sampleSIMD(at: Self.splitTime(time))
      return Spring.Sample(value: Double(evaluated.x), velocity: Double(evaluated.y))
    }
    let elapsed = Float(max(time - startSeconds, 0.0))
    let evaluated = elapsed >= duration ? SIMD2(target, 0.0) : evaluateAtElapsed(elapsed)
    return Spring.Sample(value: Double(evaluated.x), velocity: Double(evaluated.y))
  }

  private func evaluateAtElapsed(_ t: Float) -> SIMD2<Float> {
    let c = abcd
    if kind == 1 {
      let e = expf(-rates.x * t)
      let co = cosf(rates.y * t)
      let si = sinf(rates.y * t)
      return SIMD2(target + e * (c.x * co + c.y * si), e * (c.z * co + c.w * si))
    }
    if kind == 2 {
      let e = expf(-rates.x * t)
      return SIMD2(target + (c.x + c.y * t) * e, (c.z + c.w * t) * e)
    }
    let e1 = Self.springExp(c.z * t)
    let e2 = Self.springExp(c.w * t)
    return SIMD2(target + (c.x * e1 + c.y * e2), c.x * c.z * e1 + c.y * c.w * e2)
  }

  private static func settleCritical(
    a: Double,
    b: Double,
    c2: Double,
    c3: Double,
    omega: Double,
    posEps: Double,
    velEps: Double
  ) -> Double {
    func tail(_ p: Double, _ q: Double, _ t: Double) -> Double {
      let atT = (omega * t > 700.0) ? 0.0 : abs((p + q * t) * exp(-omega * t))
      if q == 0.0 { return atT }
      let extremum = 1.0 / omega - p / q
      if extremum > t && omega * extremum <= 700.0 {
        return max(atT, abs((p + q * extremum) * exp(-omega * extremum)))
      }
      return atT
    }
    return bisectSettle(scale: 1.0 / omega) { t in
      tail(a, b, t) <= posEps && tail(c2, c3, t) <= velEps
    }
  }

  private static func settleOverdamped(
    c1: Double,
    c2: Double,
    r1: Double,
    r2: Double,
    posEps: Double,
    velEps: Double
  ) -> Double {
    let absC1 = abs(c1)
    let absC2 = abs(c2)
    let absV1 = abs(c1 * r1)
    let absV2 = abs(c2 * r2)
    return bisectSettle(scale: -1.0 / r1) { t in
      let e1 = (-r1 * t > 700.0) ? 0.0 : exp(r1 * t)
      let e2 = (-r2 * t > 700.0) ? 0.0 : exp(r2 * t)
      return (absC1 * e1 + absC2 * e2) <= posEps && (absV1 * e1 + absV2 * e2) <= velEps
    }
  }

  private static func bisectSettle(scale: Double, _ settled: (Double) -> Bool) -> Double {
    if settled(0.0) { return 0.0 }
    var hi = max(scale, 1e-3)
    while !settled(hi) {
      hi *= 2.0
      if hi >= maxSettleSeconds { return maxSettleSeconds }
    }
    var lo = 0.0
    for _ in 0..<40 {
      let mid = 0.5 * (lo + hi)
      if settled(mid) {
        hi = mid
      } else {
        lo = mid
      }
    }
    return hi
  }
}

/// Strictly 144-byte GPU spring node (`x`, `y`, `opacity`) matching `struct SpringNode` in
/// `springs.wgsl`.
@frozen
public struct GPUSpringNode: BitwiseCopyable, Sendable, Equatable {
  public var x: GPUSpringTrack
  public var y: GPUSpringTrack
  public var opacity: GPUSpringTrack

  @inlinable
  public init(
    x: GPUSpringTrack = .constant(0.0),
    y: GPUSpringTrack = .constant(0.0),
    opacity: GPUSpringTrack = .constant(1.0)
  ) {
    self.x = x
    self.y = y
    self.opacity = opacity
  }

  /// Identity node with zero translation and unit opacity.
  public static let identity = Self()

  /// Maximum settling deadline across `x`, `y`, and `opacity` tracks.
  @inlinable
  public var settleAt: Double {
    max(max(x.settleAt, y.settleAt), opacity.settleAt)
  }

  /// Returns `true` while any non-rest track is still active before its settling deadline.
  @inlinable
  public func isAnimating(at time: Double) -> Bool {
    x.isAnimating(at: time) || y.isAnimating(at: time) || opacity.isAnimating(at: time)
  }

  /// CPU mirror of `vs_springs` in `springs.wgsl`: translates screen-space geometry and scales
  /// only color-bearing fields for `instance`'s `PrimitiveKind`.
  public func apply(to instance: inout GPUInstance, at time: Double) {
    let dx = Float(x.sample(at: time).value)
    let dy = Float(y.sample(at: time).value)
    let alpha = min(max(Float(opacity.sample(at: time).value), 0.0), 1.0)
    let kind = instance.params.y

    instance.rect.x += dx
    instance.rect.y += dy

    let isLayerEnd = kind > 8.5 && kind < 9.5
    let isEffect = kind > 11.5 && kind < 12.5
    if !isLayerEnd && !isEffect {
      instance.fill *= alpha
    }
    if kind < 0.5 {
      instance.border *= alpha
      instance.params.w *= alpha
    } else if kind > 3.5 && kind < 4.5 {
      instance.border *= alpha
      instance.uv *= alpha
      instance.params.w *= alpha
    } else if kind > 9.5 && kind < 11.5 {
      instance.border *= alpha
    }
    if kind > 1.5 && kind < 2.5 && instance.radii.w > 0.0 {
      instance.radii.x += dx
      instance.radii.y += dy
    }
    if kind > 4.5 && kind < 6.5 {
      instance.radii += SIMD4(dx, dy, dx, dy)
      if kind > 5.5 {
        instance.uv.x += dx
        instance.uv.y += dy
      }
    }
    if kind > 6.5 && kind < 7.5 && instance.params.w > 1.5 {
      instance.border.x += dx
      instance.border.y += dy
    }
  }
}
