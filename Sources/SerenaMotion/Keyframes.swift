public import SerenaCore

/// Value that can be decomposed into scalar `Double` lanes for keyframe track interpolation.
public protocol KeyframeAnimatable: Sendable {
  static var keyframeLaneCount: Int { get }
  func encodeKeyframeLanes() -> [Double]
  static func decodeKeyframeLanes(_ lanes: [Double]) -> Self
}

extension Double: KeyframeAnimatable {
  public static var keyframeLaneCount: Int { 1 }
  public func encodeKeyframeLanes() -> [Double] { [isFinite ? self : 0.0] }
  public static func decodeKeyframeLanes(_ lanes: [Double]) -> Double {
    lanes.first ?? 0.0
  }
}

extension Float: KeyframeAnimatable {
  public static var keyframeLaneCount: Int { 1 }
  public func encodeKeyframeLanes() -> [Double] { [isFinite ? Double(self) : 0.0] }
  public static func decodeKeyframeLanes(_ lanes: [Double]) -> Float {
    Float(lanes.first ?? 0.0)
  }
}

extension SIMD2: KeyframeAnimatable where Scalar: BinaryFloatingPoint {
  public static var keyframeLaneCount: Int { 2 }
  public func encodeKeyframeLanes() -> [Double] {
    let dx = Double(x)
    let dy = Double(y)
    return [dx.isFinite ? dx : 0.0, dy.isFinite ? dy : 0.0]
  }
  public static func decodeKeyframeLanes(_ lanes: [Double]) -> SIMD2<Scalar> {
    SIMD2(
      Scalar(lanes.count > 0 ? lanes[0] : 0.0),
      Scalar(lanes.count > 1 ? lanes[1] : 0.0)
    )
  }
}

extension SIMD4: KeyframeAnimatable where Scalar: BinaryFloatingPoint {
  public static var keyframeLaneCount: Int { 4 }
  public func encodeKeyframeLanes() -> [Double] {
    let dx = Double(x)
    let dy = Double(y)
    let dz = Double(z)
    let dw = Double(w)
    return [
      dx.isFinite ? dx : 0.0,
      dy.isFinite ? dy : 0.0,
      dz.isFinite ? dz : 0.0,
      dw.isFinite ? dw : 0.0,
    ]
  }
  public static func decodeKeyframeLanes(_ lanes: [Double]) -> SIMD4<Scalar> {
    SIMD4(
      Scalar(lanes.count > 0 ? lanes[0] : 0.0),
      Scalar(lanes.count > 1 ? lanes[1] : 0.0),
      Scalar(lanes.count > 2 ? lanes[2] : 0.0),
      Scalar(lanes.count > 3 ? lanes[3] : 0.0)
    )
  }
}

extension Color: KeyframeAnimatable {
  public static var keyframeLaneCount: Int { 4 }
  public func encodeKeyframeLanes() -> [Double] {
    let lab = OKLabColor(self)
    return [lab.l, lab.a, lab.b, lab.alpha]
  }
  public static func decodeKeyframeLanes(_ lanes: [Double]) -> Color {
    OKLabColor(
      l: lanes.count > 0 ? lanes[0] : 0.0,
      a: lanes.count > 1 ? lanes[1] : 0.0,
      b: lanes.count > 2 ? lanes[2] : 0.0,
      alpha: lanes.count > 3 ? lanes[3] : 0.0
    ).toColor()
  }
}

/// Interpolation mode for one keyframe segment.
@frozen
public enum KeyframeSegmentKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case linear = 0
  case spring = 1
  case cubic = 2
  case move = 3
}

/// Single scalar keyframe entry inside `ScalarKeyframeTrack`.
@frozen
package struct ScalarKeyframe: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var target: Double
  package var duration: Double
  package var kind: KeyframeSegmentKind
  package var spring: Spring
  package var hasStartVelocity: Bool
  package var startVelocityValue: Double

  @inlinable
  package init(
    target: Double,
    duration: Double,
    kind: KeyframeSegmentKind,
    spring: Spring = .snappy,
    startVelocity: Double? = nil
  ) {
    self.target = target.isFinite ? target : 0.0
    self.duration = duration.isFinite ? max(duration, 0.0) : 0.0
    self.kind = kind
    self.spring = spring
    if let v = startVelocity, v.isFinite {
      self.hasStartVelocity = true
      self.startVelocityValue = v
    } else {
      self.hasStartVelocity = false
      self.startVelocityValue = 0.0
    }
  }

  @inlinable
  package var startVelocity: Double? {
    hasStartVelocity ? startVelocityValue : nil
  }

  @inlinable
  package static func linear(_ target: Double, duration: Double) -> Self {
    Self(target: target, duration: duration, kind: .linear)
  }

  @inlinable
  package static func spring(
    _ target: Double,
    duration: Double? = nil,
    spring: Spring = .snappy,
    startVelocity: Double? = nil
  ) -> Self {
    Self(
      target: target,
      duration: duration ?? spring.duration,
      kind: .spring,
      spring: spring,
      startVelocity: startVelocity
    )
  }

  @inlinable
  package static func cubic(
    _ target: Double,
    duration: Double,
    startVelocity: Double? = nil
  ) -> Self {
    Self(target: target, duration: duration, kind: .cubic, startVelocity: startVelocity)
  }

  @inlinable
  package static func move(_ target: Double) -> Self {
    Self(target: target, duration: 0.0, kind: .move)
  }
}

/// Evaluates a sequence of scalar keyframes with linear, spring, Catmull-Rom C¹ cubic spline, and
/// instantaneous move segments.
package struct ScalarKeyframeTrack: Sendable, Equatable {
  package let initialValue: Double
  package let keyframes: [ScalarKeyframe]
  package let totalDuration: Double
  private let knotValues: [Double]

  package init(initialValue: Double, keyframes: [ScalarKeyframe]) {
    let safeInit = initialValue.isFinite ? initialValue : 0.0
    self.initialValue = safeInit
    self.keyframes = keyframes
    var total = 0.0
    var knots: [Double] = [safeInit]
    knots.reserveCapacity(keyframes.count + 1)
    for kf in keyframes {
      knots.append(kf.target)
      if kf.kind != .move && kf.duration >= 1e-9 {
        let nextTotal = total + kf.duration
        if nextTotal.isFinite {
          total = nextTotal
        }
      }
    }
    self.knotValues = knots
    self.totalDuration = total
  }

  /// Samples `(value, velocity)` at elapsed time `elapsed` (seconds).
  package func sample(at elapsed: Double) -> (value: Double, velocity: Double) {
    guard !keyframes.isEmpty else {
      return (initialValue, 0.0)
    }
    let safeTime: Double
    if elapsed.isNaN || elapsed <= 0.0 {
      safeTime = 0.0
    } else if !elapsed.isFinite {
      safeTime = totalDuration
    } else {
      safeTime = elapsed
    }
    var cursorTime = 0.0
    var prevValue = initialValue
    var prevVelocity = 0.0

    for i in keyframes.indices {
      let kf = keyframes[i]
      if kf.kind == .move || kf.duration < 1e-9 {
        prevValue = kf.target
        prevVelocity = 0.0
        if i == keyframes.count - 1 || safeTime < cursorTime {
          return (prevValue, 0.0)
        }
        continue
      }
      let dt = kf.duration
      let segEnd = cursorTime + dt
      let isLast = i == keyframes.count - 1
      if safeTime < segEnd || (isLast && safeTime <= segEnd) {
        let localT = min(max(safeTime - cursorTime, 0.0), dt)
        return sampleSegment(
          index: i,
          kf: kf,
          startValue: prevValue,
          startVelocity: prevVelocity,
          localTime: localT
        )
      }
      let endSample = sampleSegment(
        index: i,
        kf: kf,
        startValue: prevValue,
        startVelocity: prevVelocity,
        localTime: dt
      )
      prevValue = endSample.value
      prevVelocity = endSample.velocity
      cursorTime = segEnd
    }
    return (keyframes.last?.target ?? initialValue, 0.0)
  }

  private func sampleSegment(
    index i: Int,
    kf: ScalarKeyframe,
    startValue: Double,
    startVelocity: Double,
    localTime: Double
  ) -> (value: Double, velocity: Double) {
    let dt = max(kf.duration, 1e-9)
    switch kf.kind {
    case .move:
      return (kf.target, 0.0)
    case .linear:
      let u = min(max(localTime / dt, 0.0), 1.0)
      let val = startValue + (kf.target - startValue) * u
      let rawVel = (kf.target - startValue) / dt
      return (val.isFinite ? val : kf.target, rawVel.isFinite ? rawVel : 0.0)
    case .spring:
      let v0 = kf.startVelocity ?? startVelocity
      let sample = kf.spring.sample(
        from: startValue,
        to: kf.target,
        initialVelocity: v0,
        elapsed: localTime
      )
      return (
        sample.value.isFinite ? sample.value : kf.target,
        sample.velocity.isFinite ? sample.velocity : 0.0
      )
    case .cubic:
      let m0 = cubicStartSlope(index: i, kf: kf, inheritedVelocity: startVelocity)
      let m1 = cubicEndSlope(index: i, dt: dt)
      return evaluateHermite(
        p0: startValue, p1: kf.target, m0: m0, m1: m1, dt: dt, localTime: localTime
      )
    }
  }

  private func cubicStartSlope(
    index i: Int,
    kf: ScalarKeyframe,
    inheritedVelocity: Double
  ) -> Double {
    if let explicit = kf.startVelocity {
      return explicit
    }
    if i > 0 && keyframes[i - 1].kind == .cubic && keyframes[i - 1].duration >= 1e-9 {
      let span = keyframes[i - 1].duration + kf.duration
      if span >= 1e-9 {
        let slope = (knotValues[i + 1] - knotValues[i - 1]) / span
        if slope.isFinite { return slope }
      }
    }
    return i > 0 && inheritedVelocity.isFinite ? inheritedVelocity : 0.0
  }

  private func cubicEndSlope(index i: Int, dt: Double) -> Double {
    let nextIdx = i + 1
    guard nextIdx < keyframes.count,
      keyframes[nextIdx].kind == .cubic,
      keyframes[nextIdx].duration >= 1e-9
    else {
      return 0.0
    }
    if let explicit = keyframes[nextIdx].startVelocity {
      return explicit
    }
    let span = dt + keyframes[nextIdx].duration
    guard span >= 1e-9 else { return 0.0 }
    let slope = (knotValues[nextIdx + 1] - knotValues[i]) / span
    return slope.isFinite ? slope : 0.0
  }

  private func evaluateHermite(
    p0: Double,
    p1: Double,
    m0: Double,
    m1: Double,
    dt: Double,
    localTime: Double
  ) -> (value: Double, velocity: Double) {
    let safeDt = max(dt, 1e-9)
    let u = min(max(localTime / safeDt, 0.0), 1.0)
    let u2 = u * u
    let u3 = u2 * u
    let h00 = 2.0 * u3 - 3.0 * u2 + 1.0
    let h10 = u3 - 2.0 * u2 + u
    let h01 = -2.0 * u3 + 3.0 * u2
    let h11 = u3 - u2
    let value = h00 * p0 + h10 * (safeDt * m0) + h01 * p1 + h11 * (safeDt * m1)

    let dh00 = 6.0 * u2 - 6.0 * u
    let dh10 = 3.0 * u2 - 4.0 * u + 1.0
    let dh01 = -6.0 * u2 + 6.0 * u
    let dh11 = 3.0 * u2 - 2.0 * u
    let velocity = (dh00 * p0 + dh10 * (safeDt * m0) + dh01 * p1 + dh11 * (safeDt * m1)) / safeDt
    return (value.isFinite ? value : p1, velocity.isFinite ? velocity : 0.0)
  }
}
