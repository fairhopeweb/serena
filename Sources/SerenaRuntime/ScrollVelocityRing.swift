import SerenaCore
import SerenaMotion

/// Timestamped incremental scroll delta retained inside `ScrollVelocityRing`.
internal struct ScrollGestureSample: BitwiseCopyable, Sendable, Equatable {
  var delta: SIMD2<Double>
  var timestamp: Double
}

/// Fixed-capacity 8-sample ring buffer tracking trackpad release velocity without heap allocation.
internal struct ScrollVelocityRing: BitwiseCopyable, Sendable, Equatable {
  static let sampleCapacity = 8
  static let sampleRetentionWindow = 0.100
  static let velocitySampleWindow = 0.085
  static let pauseReleaseCutoff = 0.055
  static let minMultiSampleSpan = 0.008
  static let minSingleSampleSpan = 0.016
  static let minLaunchSpeed = 45.0
  static let maxLaunchSpeed = 9_000.0
  static let maxOSMomentumSpeed = 10_000.0
  static let minOSMomentumDT = 0.004
  static let maxOSMomentumDT = 0.050
  static let defaultFirstMomentumDT = 0.008
  static let osMomentumEMAAlpha = 0.45
  static let decelerationStopRatio = 0.25
  static let decelerationStopSpeed = 120.0

  var samples: InlineArray<8, ScrollGestureSample>
  var head: Int = 0
  var count: Int = 0
  var hasDeltaSample: Bool = false
  var lastDeltaTimestamp: Double = 0.0

  init() {
    self.samples = InlineArray(repeating: ScrollGestureSample(delta: .zero, timestamp: 0.0))
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.count == rhs.count,
      lhs.hasDeltaSample == rhs.hasDeltaSample,
      lhs.lastDeltaTimestamp == rhs.lastDeltaTimestamp
    else {
      return false
    }
    for i in 0..<lhs.count {
      let l = lhs.samples[(lhs.head + i) % Self.sampleCapacity]
      let r = rhs.samples[(rhs.head + i) % Self.sampleCapacity]
      if l != r { return false }
    }
    return true
  }

  mutating func reset() {
    head = 0
    count = 0
    hasDeltaSample = false
    lastDeltaTimestamp = 0.0
  }

  mutating func recordSample(delta: SIMD2<Double>, timestamp: Double) {
    evictExpired(relativeTo: timestamp)
    if count == Self.sampleCapacity {
      head = (head + 1) % Self.sampleCapacity
      count -= 1
    }
    let writeIndex = (head + count) % Self.sampleCapacity
    samples[writeIndex] = ScrollGestureSample(delta: delta, timestamp: timestamp)
    count += 1
    hasDeltaSample = true
    lastDeltaTimestamp = timestamp
  }

  static func blendOSMomentumVelocity(
    delta: SIMD2<Double>,
    momentumPhase: ScrollGestureMomentumPhase,
    timestamp: Double,
    lastEventTimestamp: Double,
    previousVelocity: SIMD2<Double>,
    hasPreviousVelocity: Bool
  ) -> (velocity: SIMD2<Double>, hasVelocity: Bool) {
    guard delta != .zero else {
      return (previousVelocity, hasPreviousVelocity)
    }
    let rawDT = timestamp - lastEventTimestamp
    let dt: Double
    if momentumPhase == .began && (!hasPreviousVelocity || rawDT < Self.minOSMomentumDT) {
      dt =
        (rawDT >= Self.minOSMomentumDT && rawDT <= Self.maxOSMomentumDT)
        ? rawDT : Self.defaultFirstMomentumDT
    } else if rawDT > 0.0 {
      dt = min(max(rawDT, Self.minOSMomentumDT), Self.maxOSMomentumDT)
    } else {
      dt = Self.defaultFirstMomentumDT
    }
    let instant = SIMD2(
      Self.clampOSMomentumAxis(delta.x / dt),
      Self.clampOSMomentumAxis(delta.y / dt)
    )
    if !hasPreviousVelocity || momentumPhase == .began {
      return (instant, true)
    }
    let a = Self.osMomentumEMAAlpha
    let blended = previousVelocity * (1.0 - a) + instant * a
    return (
      SIMD2(Self.clampOSMomentumAxis(blended.x), Self.clampOSMomentumAxis(blended.y)),
      true
    )
  }

  func computeReleaseVelocity(
    at timestamp: Double,
    offset: SIMD2<Double>,
    maxOffset: SIMD2<Double>,
    isOverscrolled: Bool,
    cancelled: Bool,
    isInactivityFallback: Bool,
    now: Double
  ) -> SIMD2<Double> {
    if cancelled || !hasDeltaSample { return .zero }
    if !isInactivityFallback && (timestamp - lastDeltaTimestamp) > Self.pauseReleaseCutoff {
      return .zero
    }
    let window = collectRecentSamples(upTo: timestamp)
    guard window.count > 0 else { return .zero }
    if window.count >= 2
      && window.lastSpeed < Self.decelerationStopRatio * window.peakSpeed
      && window.lastSpeed < Self.decelerationStopSpeed
    {
      return .zero
    }
    var rawVelocity: SIMD2<Double>
    if window.count == 1 {
      let refTS = isInactivityFallback ? now : timestamp
      let span = max(refTS - window.firstTS, Self.minSingleSampleSpan)
      rawVelocity = window.firstDelta / span
    } else {
      let span = max(window.lastTS - window.firstTS, Self.minMultiSampleSpan)
      rawVelocity = window.intervalDeltaSum / span
    }
    rawVelocity = SIMD2(
      Self.clampAxisVelocity(rawVelocity.x),
      Self.clampAxisVelocity(rawVelocity.y)
    )
    if isOverscrolled {
      rawVelocity = Self.suppressOutwardOverscrollVelocity(
        rawVelocity, offset: offset, maxOffset: maxOffset
      )
    }
    return rawVelocity
  }

  private mutating func evictExpired(relativeTo timestamp: Double) {
    while count > 0 {
      let oldest = samples[head]
      if timestamp - oldest.timestamp > Self.sampleRetentionWindow || oldest.timestamp > timestamp {
        head = (head + 1) % Self.sampleCapacity
        count -= 1
      } else {
        break
      }
    }
  }

  private func collectRecentSamples(
    upTo timestamp: Double
  ) -> (
    firstDelta: SIMD2<Double>,
    intervalDeltaSum: SIMD2<Double>,
    count: Int,
    firstTS: Double,
    lastTS: Double,
    peakSpeed: Double,
    lastSpeed: Double
  ) {
    var firstDelta = SIMD2<Double>.zero
    var intervalDeltaSum = SIMD2<Double>.zero
    var windowCount = 0
    var firstTS = 0.0
    var lastTS = 0.0
    var peakSpeed = 0.0
    var lastSpeed = 0.0
    let cutoff = timestamp - Self.velocitySampleWindow
    for i in 0..<count {
      let sample = samples[(head + i) % Self.sampleCapacity]
      if sample.timestamp >= cutoff && sample.timestamp <= timestamp {
        if windowCount == 0 {
          firstTS = sample.timestamp
          firstDelta = sample.delta
        } else {
          intervalDeltaSum += sample.delta
          let dt = max(sample.timestamp - lastTS, Self.minOSMomentumDT)
          let speed = Self.vectorMagnitude(sample.delta) / dt
          if windowCount == 1 {
            peakSpeed = max(peakSpeed, Self.vectorMagnitude(firstDelta) / dt)
          }
          peakSpeed = max(peakSpeed, speed)
          lastSpeed = speed
        }
        lastTS = sample.timestamp
        windowCount += 1
      }
    }
    return (firstDelta, intervalDeltaSum, windowCount, firstTS, lastTS, peakSpeed, lastSpeed)
  }

  private static func vectorMagnitude(_ v: SIMD2<Double>) -> Double {
    (v.x * v.x + v.y * v.y).squareRoot()
  }

  private static func clampOSMomentumAxis(_ velocity: Double) -> Double {
    guard velocity.isFinite else { return 0.0 }
    return min(max(velocity, -Self.maxOSMomentumSpeed), Self.maxOSMomentumSpeed)
  }

  private static func clampAxisVelocity(_ velocity: Double) -> Double {
    guard velocity.isFinite, abs(velocity) >= Self.minLaunchSpeed else { return 0.0 }
    return min(max(velocity, -Self.maxLaunchSpeed), Self.maxLaunchSpeed)
  }

  private static func suppressOutwardOverscrollVelocity(
    _ velocity: SIMD2<Double>,
    offset: SIMD2<Double>,
    maxOffset: SIMD2<Double>
  ) -> SIMD2<Double> {
    var result = velocity
    if (offset.x < 0.0 && result.x < 0.0) || (offset.x > maxOffset.x && result.x > 0.0) {
      result.x = 0.0
    }
    if (offset.y < 0.0 && result.y < 0.0) || (offset.y > maxOffset.y && result.y > 0.0) {
      result.y = 0.0
    }
    return result
  }
}
