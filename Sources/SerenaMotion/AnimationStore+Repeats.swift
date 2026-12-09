@usableFromInline
internal struct PendingAnimation: BitwiseCopyable, Sendable {
  var startTime: Double
  var target: Double
  var spec: MotionAnimationSpec

  static let empty = Self(startTime: .infinity, target: 0.0, spec: .instant)
}

@usableFromInline
internal struct AdditiveLayer: BitwiseCopyable, Sendable {
  var segment: TrackSegment
  var endTime: Double

  static let empty = Self(segment: .rest, endTime: -.infinity)
}

@usableFromInline
internal struct AdditiveStack: BitwiseCopyable, Sendable {
  static let maxLayers = 8
  var layers: InlineArray<8, AdditiveLayer>
  var count: Int32

  init() {
    self.layers = InlineArray(repeating: .empty)
    self.count = 0
  }

  mutating func pruneExpired(at now: Double) {
    var write = 0
    var read = 0
    let currentCount = Int(count)
    while read < currentCount {
      let layer = layers[read]
      read &+= 1
      if layer.segment.kind == .rest || now >= layer.endTime { continue }
      if write != read - 1 { layers[write] = layer }
      write &+= 1
    }
    count = Int32(write)
  }

  mutating func evictOldest(at now: Double) -> (offset: Double, velocity: Double) {
    guard count > 0 else { return (0.0, 0.0) }
    let evicted = layers[0].segment.sample(at: now)
    let limit = Int(count)
    for i in 1..<limit { layers[i - 1] = layers[i] }
    count -= 1
    layers[Int(count)] = .empty
    return evicted
  }

  mutating func push(_ layer: AdditiveLayer) {
    if count < Int32(Self.maxLayers) {
      layers[Int(count)] = layer
      count += 1
    } else {
      for i in 1..<Self.maxLayers { layers[i - 1] = layers[i] }
      layers[Self.maxLayers - 1] = layer
    }
  }

  mutating func sampleAndPrune(at now: Double) -> (offset: Double, velocity: Double) {
    var totalOffset = 0.0
    var totalVelocity = 0.0
    var write = 0
    var read = 0
    let currentCount = Int(count)
    while read < currentCount {
      let layer = layers[read]
      read &+= 1
      if layer.segment.kind == .rest || now >= layer.endTime { continue }
      let s = layer.segment.sample(at: now)
      totalOffset += s.offset
      totalVelocity += s.velocity
      if write != read - 1 { layers[write] = layer }
      write &+= 1
    }
    count = Int32(write)
    return (totalOffset, totalVelocity)
  }

  func sampleReadOnly(at now: Double) -> (offset: Double, velocity: Double) {
    var totalOffset = 0.0
    var totalVelocity = 0.0
    var read = 0
    let currentCount = Int(count)
    while read < currentCount {
      let layer = layers[read]
      read &+= 1
      if layer.segment.kind != .rest && now < layer.endTime {
        let s = layer.segment.sample(at: now)
        totalOffset += s.offset
        totalVelocity += s.velocity
      }
    }
    return (totalOffset, totalVelocity)
  }
}

extension AnimationStore {
  internal mutating func advanceRepeatIfNeeded(trackIndex idx: Int, at now: Double) -> Bool {
    guard hasPending[idx] == 0,
      trackMeta[idx].remainingRepeats != 0,
      trackMeta[idx].hasAdditive == 0,
      now >= settleTimes[idx]
    else {
      return false
    }
    let meta = trackMeta[idx]
    if meta.remainingRepeats < 0 {
      return advanceInfiniteRepeat(trackIndex: idx, at: now)
    }
    return advanceFiniteRepeat(trackIndex: idx, at: now)
  }

  private mutating func advanceFiniteRepeat(trackIndex idx: Int, at now: Double) -> Bool {
    let meta = trackMeta[idx]
    let remaining = meta.remainingRepeats
    let legDuration = max(settleTimes[idx] - segments[idx].startTime, 1e-4)
    let overshoot = max(0.0, now - settleTimes[idx])
    let maxOvershoot = Double(remaining) * legDuration
    var reversed = meta.isReversedLeg

    if !legDuration.isFinite || !overshoot.isFinite || !maxOvershoot.isFinite
      || overshoot >= maxOvershoot
    {
      if meta.autoreverses != 0 && (remaining & 1) == 1 { reversed ^= 1 }
      let finalVal = reversed != 0 ? meta.origin : meta.finalTarget
      finishRepeatLeg(trackIndex: idx, value: finalVal, reversed: reversed, at: now)
      return true
    }

    let rawFullLegs = (overshoot / legDuration).rounded(.down)
    let fullLegs = Int32(min(max(rawFullLegs, 0.0), Double(remaining - 1)))
    var consumed = fullLegs + 1
    var newRemaining = remaining - consumed
    if meta.autoreverses != 0 && (consumed & 1) == 1 { reversed ^= 1 }
    let localElapsed = overshoot - Double(fullLegs) * legDuration
    var newStart = now - max(0.0, localElapsed)
    if !newStart.isFinite { newStart = now }
    var fromVal = reversed != 0 ? meta.finalTarget : meta.origin
    var toVal = reversed != 0 ? meta.origin : meta.finalTarget
    var built = buildSegment(
      property: properties[idx], curve: meta.repeatCurve, startAt: newStart,
      currentValue: fromVal, target: toVal, velocity: 0.0
    )
    if built.segment.kind != .rest && built.segment.endTime <= now {
      if newRemaining == 0 {
        finishRepeatLeg(trackIndex: idx, value: toVal, reversed: reversed, at: now)
        return true
      }
      consumed += 1
      newRemaining -= 1
      if meta.autoreverses != 0 { reversed ^= 1 }
      fromVal = reversed != 0 ? meta.finalTarget : meta.origin
      toVal = reversed != 0 ? meta.origin : meta.finalTarget
      built = buildSegment(
        property: properties[idx], curve: meta.repeatCurve, startAt: now,
        currentValue: fromVal, target: toVal, velocity: 0.0
      )
    }
    if built.segment.kind == .rest {
      finishRepeatLeg(trackIndex: idx, value: toVal, reversed: reversed, at: now)
      return true
    }
    targets[idx] = built.newTarget
    segments[idx] = built.segment
    settleTimes[idx] = max(built.segment.endTime, now.nextUp)
    trackMeta[idx].logicalEndTime = built.segment.logicalEndTime
    trackMeta[idx].remainingRepeats = newRemaining
    trackMeta[idx].isReversedLeg = reversed
    return true
  }

  private mutating func finishRepeatLeg(
    trackIndex idx: Int,
    value: Double,
    reversed: UInt8,
    at now: Double
  ) {
    trackMeta[idx].remainingRepeats = 0
    trackMeta[idx].isReversedLeg = reversed
    targets[idx] = value
    values[idx] = value
    velocities[idx] = 0.0
    segments[idx] = .rest
    settleTimes[idx] = now
    trackMeta[idx].logicalEndTime = now
  }

  private mutating func advanceInfiniteRepeat(trackIndex idx: Int, at now: Double) -> Bool {
    let meta = trackMeta[idx]
    let seg = segments[idx]
    let legDuration = max(settleTimes[idx] - seg.startTime, 1e-4)
    let overshoot = max(0.0, now - settleTimes[idx])
    let cycleDuration = meta.autoreverses != 0 ? (2.0 * legDuration) : legDuration
    guard legDuration.isFinite && cycleDuration.isFinite && cycleDuration > 0.0 else {
      trackMeta[idx].remainingRepeats = 0
      return true
    }
    let phaseInCycle =
      overshoot.isFinite ? overshoot.truncatingRemainder(dividingBy: cycleDuration) : 0.0
    var reversed = meta.isReversedLeg
    let localElapsed: Double
    if meta.autoreverses != 0 {
      if phaseInCycle < legDuration {
        reversed ^= 1
        localElapsed = phaseInCycle
      } else {
        localElapsed = phaseInCycle - legDuration
      }
    } else {
      localElapsed = phaseInCycle
    }
    let newStart = (now - localElapsed).isFinite ? (now - localElapsed) : now
    let fromVal = reversed != 0 ? meta.finalTarget : meta.origin
    let toVal = reversed != 0 ? meta.origin : meta.finalTarget
    let built = buildSegment(
      property: properties[idx],
      curve: meta.repeatCurve,
      startAt: newStart,
      currentValue: fromVal,
      target: toVal,
      velocity: 0.0
    )
    if built.segment.kind == .rest {
      trackMeta[idx].remainingRepeats = 0
      return true
    }
    targets[idx] = built.newTarget
    segments[idx] = built.segment
    settleTimes[idx] = built.segment.endTime > now ? built.segment.endTime : now.nextUp
    trackMeta[idx].logicalEndTime = built.segment.logicalEndTime
    trackMeta[idx].isReversedLeg = reversed
    return true
  }
}
