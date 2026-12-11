private import SerenaCore

@usableFromInline
internal enum SegmentKind: UInt8, BitwiseCopyable, Sendable, Equatable {
  case rest = 0
  case springUnderdamped = 1
  case springCritical = 2
  case springOverdamped = 3
  case tween = 4
  case decay = 5
}

/// Precomputed closed-form analytic motion segment stored directly inside `AnimationStore`'s SoA
/// `UniqueArray<TrackSegment>` column.
@usableFromInline
internal struct TrackSegment: BitwiseCopyable, Sendable, Equatable {
  var kind: SegmentKind
  var startTime: Double
  var endTime: Double
  var logicalEndTime: Double
  var c0: Double
  var c1: Double
  var c2: Double
  var c3: Double
  var c4: Double
  var c5: Double
  var easing: CubicBezier

  static let maxSettleSeconds = 120.0

  static let rest = Self(
    kind: .rest,
    startTime: 0.0,
    endTime: -.infinity,
    logicalEndTime: -.infinity,
    c0: 0.0,
    c1: 0.0,
    c2: 0.0,
    c3: 0.0,
    c4: 0.0,
    c5: 0.0,
    easing: .linear
  )

  static func makeSpring(
    _ spring: Spring,
    startTime: Double,
    offset a: Double,
    velocity v0: Double,
    posEps: Double,
    velEps: Double
  ) -> Self {
    guard startTime.isFinite && a.isFinite && v0.isFinite else {
      return .rest
    }
    if abs(a) <= posEps && abs(v0) <= velEps {
      return .rest
    }
    let w = spring.omega
    let z = spring.zeta
    if abs(z - 1.0) < 1e-4 {
      return makeCriticalSpring(
        omega: w,
        startTime: startTime,
        offset: a,
        velocity: v0,
        posEps: posEps,
        velEps: velEps
      )
    }
    if z < 1.0 {
      return makeUnderdampedSpring(
        omega: w,
        zeta: z,
        startTime: startTime,
        offset: a,
        velocity: v0,
        posEps: posEps,
        velEps: velEps
      )
    }
    return makeOverdampedSpring(
      omega: w,
      zeta: z,
      startTime: startTime,
      offset: a,
      velocity: v0,
      posEps: posEps,
      velEps: velEps
    )
  }

  static func makeTween(
    duration: Double,
    easing: CubicBezier,
    startTime: Double,
    offset a: Double,
    velocity v0: Double
  ) -> Self {
    guard startTime.isFinite && a.isFinite && v0.isFinite && duration.isFinite else {
      return .rest
    }
    if duration <= 0.0 || (a == 0.0 && v0 == 0.0) {
      return .rest
    }
    let invDuration = 1.0 / duration
    if !invDuration.isFinite {
      return .rest
    }
    let carry: Double
    if v0 == 0.0 {
      carry = 0.0
    } else {
      let slope0 = easing.evaluateWithSlope(0.0).slope
      carry = abs(slope0) < 1e3 ? v0 + a * slope0 * invDuration : v0
    }
    return Self(
      kind: .tween,
      startTime: startTime,
      endTime: startTime + duration,
      logicalEndTime: startTime + duration,
      c0: a,
      c1: duration,
      c2: invDuration,
      c3: carry,
      c4: 0.0,
      c5: 0.0,
      easing: easing
    )
  }

  static func makeDecay(
    _ decay: DecayCurve,
    startTime: Double,
    velocity v0: Double,
    posEps: Double,
    velEps: Double
  ) -> Self {
    guard startTime.isFinite && v0.isFinite else {
      return .rest
    }
    if abs(v0) <= velEps && abs(v0 / decay.rate) <= posEps {
      return .rest
    }
    let a = -v0 / decay.rate
    let settle = decay.settlingTime(
      initialVelocity: v0,
      positionEpsilon: posEps,
      velocityEpsilon: velEps
    )
    return Self(
      kind: .decay,
      startTime: startTime,
      endTime: startTime + settle,
      logicalEndTime: startTime + settle,
      c0: a,
      c1: decay.rate,
      c2: 0.0,
      c3: 0.0,
      c4: 0.0,
      c5: 0.0,
      easing: .linear
    )
  }

  @inline(__always)
  func sample(at now: Double) -> (offset: Double, velocity: Double) {
    if kind == .rest || !now.isFinite || now >= endTime {
      return (0.0, 0.0)
    }
    let tau = max(0.0, now - startTime)
    switch kind {
    case .springUnderdamped:
      if c4 * tau > 700.0 {
        return (0.0, 0.0)
      }
      let decay = SerenaMath.exp(-c4 * tau)
      let angle = c5 * tau
      let c = SerenaMath.cos(angle)
      let s = SerenaMath.sin(angle)
      return (decay * (c0 * c + c1 * s), decay * (c2 * c + c3 * s))
    case .springCritical:
      if c4 * tau > 700.0 {
        return (0.0, 0.0)
      }
      let decay = SerenaMath.exp(-c4 * tau)
      return ((c0 + c1 * tau) * decay, (c2 + c3 * tau) * decay)
    case .springOverdamped:
      if -c2 * tau > 700.0 {
        return (0.0, 0.0)
      }
      let e1 = SerenaMath.exp(c2 * tau)
      let e2 = (-c3 * tau > 700.0) ? 0.0 : SerenaMath.exp(c3 * tau)
      return (c0 * e1 + c1 * e2, c0 * c2 * e1 + c1 * c3 * e2)
    case .decay:
      if c1 * tau > 700.0 {
        return (0.0, 0.0)
      }
      let decay = SerenaMath.exp(-c1 * tau)
      return (c0 * decay, -c1 * c0 * decay)
    case .tween:
      let clampedTau = min(tau, c1)
      let u = min(clampedTau * c2, 1.0)
      let (y, dy) = easing.evaluateWithSlope(u)
      let w = 1.0 - u
      let g = clampedTau * w * w
      let dg = w * (1.0 - 3.0 * u)
      return (c0 * (1.0 - y) + c3 * g, -c0 * dy * c2 + c3 * dg)
    case .rest:
      return (0.0, 0.0)
    }
  }
}

extension TrackSegment {
  private static func makeCriticalSpring(
    omega w: Double,
    startTime: Double,
    offset a: Double,
    velocity v0: Double,
    posEps: Double,
    velEps: Double
  ) -> Self {
    let b = v0 + w * a
    let c2 = b - w * a
    let c3 = -w * b
    let settle = settleCritical(
      a: a, b: b, c2: c2, c3: c3, omega: w, posEps: posEps, velEps: velEps)
    let logPos = max(posEps * 25.0, abs(a) * 0.015)
    let logVel = max(velEps * 25.0, abs(a) * 0.15)
    let logSettle = min(
      settle,
      settleCritical(a: a, b: b, c2: c2, c3: c3, omega: w, posEps: logPos, velEps: logVel)
    )
    return Self(
      kind: .springCritical,
      startTime: startTime,
      endTime: startTime + settle,
      logicalEndTime: startTime + logSettle,
      c0: a,
      c1: b,
      c2: c2,
      c3: c3,
      c4: w,
      c5: 0.0,
      easing: .linear
    )
  }

  private static func makeUnderdampedSpring(
    omega w: Double,
    zeta z: Double,
    startTime: Double,
    offset a: Double,
    velocity v0: Double,
    posEps: Double,
    velEps: Double
  ) -> Self {
    let sigma = z * w
    let wd = w * (1.0 - z * z).squareRoot()
    let b = (v0 + sigma * a) / wd
    let c2 = b * wd - sigma * a
    let c3 = -(a * wd + sigma * b)
    let ampPos = hypot2(a, b)
    let ampVel = hypot2(c2, c3)
    let tp = ampPos > posEps ? SerenaMath.log(ampPos / posEps) / sigma : 0.0
    let tv = ampVel > velEps ? SerenaMath.log(ampVel / velEps) / sigma : 0.0
    let rawSettle = max(tp, tv)
    let settle = rawSettle.isFinite ? min(max(rawSettle, 0.0), maxSettleSeconds) : maxSettleSeconds
    let logPos = max(posEps * 25.0, abs(a) * 0.015)
    let logVel = max(velEps * 25.0, abs(a) * 0.15)
    let ltp = ampPos > logPos ? SerenaMath.log(ampPos / logPos) / sigma : 0.0
    let ltv = ampVel > logVel ? SerenaMath.log(ampVel / logVel) / sigma : 0.0
    let rawLog = max(ltp, ltv)
    let logSettle = rawLog.isFinite ? min(max(rawLog, 0.0), settle) : settle
    return Self(
      kind: .springUnderdamped,
      startTime: startTime,
      endTime: startTime + settle,
      logicalEndTime: startTime + logSettle,
      c0: a,
      c1: b,
      c2: c2,
      c3: c3,
      c4: sigma,
      c5: wd,
      easing: .linear
    )
  }

  private static func makeOverdampedSpring(
    omega w: Double,
    zeta z: Double,
    startTime: Double,
    offset a: Double,
    velocity v0: Double,
    posEps: Double,
    velEps: Double
  ) -> Self {
    let root = (z * z - 1.0).squareRoot()
    let r1 = -w / (z + root)
    let r2 = -w * (z + root)
    let c1 = (v0 - r2 * a) / (r1 - r2)
    let c2 = a - c1
    let settle = settleOverdamped(c1: c1, c2: c2, r1: r1, r2: r2, posEps: posEps, velEps: velEps)
    let logPos = max(posEps * 25.0, abs(a) * 0.015)
    let logVel = max(velEps * 25.0, abs(a) * 0.15)
    let logSettle = min(
      settle,
      settleOverdamped(c1: c1, c2: c2, r1: r1, r2: r2, posEps: logPos, velEps: logVel)
    )
    return Self(
      kind: .springOverdamped,
      startTime: startTime,
      endTime: startTime + settle,
      logicalEndTime: startTime + logSettle,
      c0: c1,
      c1: c2,
      c2: r1,
      c3: r2,
      c4: 0.0,
      c5: 0.0,
      easing: .linear
    )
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
      let atT = (omega * t > 700.0) ? 0.0 : abs((p + q * t) * SerenaMath.exp(-omega * t))
      if q == 0.0 {
        return atT
      }
      let extremum = 1.0 / omega - p / q
      if extremum > t && omega * extremum <= 700.0 {
        return max(atT, abs((p + q * extremum) * SerenaMath.exp(-omega * extremum)))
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
      let e1 = (-r1 * t > 700.0) ? 0.0 : SerenaMath.exp(r1 * t)
      let e2 = (-r2 * t > 700.0) ? 0.0 : SerenaMath.exp(r2 * t)
      return (absC1 * e1 + absC2 * e2) <= posEps && (absV1 * e1 + absV2 * e2) <= velEps
    }
  }

  internal static func hypot2(_ x: Double, _ y: Double) -> Double {
    let ax = abs(x)
    let ay = abs(y)
    if ax.isInfinite || ay.isInfinite { return .infinity }
    if ax.isNaN || ay.isNaN { return .nan }
    let hi = max(ax, ay)
    if hi == 0.0 { return 0.0 }
    let lo = min(ax, ay) / hi
    return hi * (1.0 + lo * lo).squareRoot()
  }

  private static func bisectSettle(scale: Double, _ settled: (Double) -> Bool) -> Double {
    if settled(0.0) {
      return 0.0
    }
    var hi = max(scale, 1e-3)
    while !settled(hi) {
      hi *= 2.0
      if hi >= maxSettleSeconds {
        return maxSettleSeconds
      }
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

@usableFromInline
internal struct TrackMeta: BitwiseCopyable, Sendable {
  var origin: Double
  var finalTarget: Double
  var logicalEndTime: Double
  var completionToken: UInt64
  var completionCriteria: AnimationCompletionCriteria
  var logicalEmitted: UInt8
  var remainingRepeats: Int32
  var autoreverses: UInt8
  var isReversedLeg: UInt8
  var hasAdditive: UInt8
  var repeatCurve: MotionCurve

  static let empty = Self(
    origin: 0.0,
    finalTarget: 0.0,
    logicalEndTime: -.infinity,
    completionToken: 0,
    completionCriteria: .logicallyComplete,
    logicalEmitted: 0,
    remainingRepeats: 0,
    autoreverses: 0,
    isReversedLeg: 0,
    hasAdditive: 0,
    repeatCurve: .instant
  )
}

@usableFromInline
internal struct CompletionCounter: BitwiseCopyable, Sendable {
  var activeCount: Int32
  var anyInterrupted: UInt8
}
