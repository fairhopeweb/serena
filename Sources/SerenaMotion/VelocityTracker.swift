/// Single timestamped 2D pointer sample stored inside `VelocityTracker`.
@frozen
package struct VelocitySample: BitwiseCopyable, Sendable, Equatable {
  package var time: Double
  package var position: SIMD2<Double>

  @inlinable
  package init(time: Double, position: SIMD2<Double>) {
    self.time = time
    self.position = position
  }
}

/// 20-sample least-squares linear regression velocity tracker with a 100 ms sliding window and
/// 40 ms stop-gap reset for smooth, noise-resistant gesture-to-spring velocity handoff.
package struct VelocityTracker: Sendable {
  package static let capacity: Int = 20
  package static let windowDuration: Double = 0.100
  package static let stopGapDuration: Double = 0.040
  package static let maxVelocityMagnitude: Double = 100_000.0

  private var samples: InlineArray<20, VelocitySample>
  private var head: Int = 0
  package private(set) var sampleCount: Int = 0

  package init() {
    self.samples = InlineArray(repeating: VelocitySample(time: 0.0, position: .zero))
  }

  /// Clears all recorded samples.
  package mutating func reset() {
    head = 0
    sampleCount = 0
  }

  /// Appends a pointer position sample in points at `timestamp` (seconds).
  ///
  /// Resets the buffer automatically when timestamps move backwards or a pause of at least 40 ms
  /// elapses between consecutive samples.
  package mutating func addSample(position: SIMD2<Double>, at timestamp: Double) {
    guard position.x.isFinite && position.y.isFinite && timestamp.isFinite else {
      return
    }
    if sampleCount > 0 {
      let lastIndex = (head + Self.capacity - 1) % Self.capacity
      let last = samples[lastIndex]
      let dt = timestamp - last.time
      if dt < 0.0 || dt >= Self.stopGapDuration {
        reset()
      } else if dt <= 1e-12 {
        samples[lastIndex] = VelocitySample(time: timestamp, position: position)
        return
      }
    }
    samples[head] = VelocitySample(time: timestamp, position: position)
    head = (head + 1) % Self.capacity
    if sampleCount < Self.capacity {
      sampleCount += 1
    }
  }

  /// Computes least-squares linear velocity in points per second over the recent 100 ms window.
  ///
  /// When `referenceTime` is provided and at least 40 ms have elapsed since the most recent sample,
  /// returns `.zero`.
  package func velocity(at referenceTime: Double? = nil) -> SIMD2<Double> {
    guard sampleCount >= 2 else {
      return .zero
    }
    let newestIdx = (head + Self.capacity - 1) % Self.capacity
    let newest = samples[newestIdx]
    if let ref = referenceTime {
      guard ref.isFinite, ref - newest.time < Self.stopGapDuration else {
        return .zero
      }
    }
    let cutoff = newest.time - Self.windowDuration
    let t0 = newest.time

    var count = 0
    var sumT = 0.0
    var sumX = 0.0
    var sumY = 0.0
    var prevTime = newest.time
    var windowLimit = 0

    for back in 0..<sampleCount {
      let idx = (newestIdx + Self.capacity - back) % Self.capacity
      let sample = samples[idx]
      if sample.time < cutoff {
        break
      }
      if back > 0 && (prevTime - sample.time) >= Self.stopGapDuration {
        break
      }
      let dt = sample.time - t0
      sumT += dt
      sumX += sample.position.x
      sumY += sample.position.y
      prevTime = sample.time
      count += 1
      windowLimit = back + 1
    }

    guard count >= 2 else {
      return .zero
    }
    let invN = 1.0 / Double(count)
    let meanT = sumT * invN
    let meanX = sumX * invN
    let meanY = sumY * invN

    var sTT = 0.0
    var sTX = 0.0
    var sTY = 0.0
    for back in 0..<windowLimit {
      let idx = (newestIdx + Self.capacity - back) % Self.capacity
      let sample = samples[idx]
      let dt = (sample.time - t0) - meanT
      sTT += dt * dt
      sTX += dt * (sample.position.x - meanX)
      sTY += dt * (sample.position.y - meanY)
    }

    guard sTT > 1e-12 else {
      return .zero
    }
    let vx = Self.clampVelocity(sTX / sTT)
    let vy = Self.clampVelocity(sTY / sTT)
    return SIMD2(vx, vy)
  }

  @inline(__always)
  private static func clampVelocity(_ value: Double) -> Double {
    guard value.isFinite else { return 0.0 }
    return min(max(value, -maxVelocityMagnitude), maxVelocityMagnitude)
  }
}
