extension AnimationStore {
  internal mutating func ensureTrack(
    node: MotionNodeID,
    property: MotionProperty,
    initialValue: Double
  ) -> Int {
    let key = TrackKey(node: node, property: property)
    if let existing = trackIndex[key] {
      return Int(existing)
    }

    let prevHead = nodeHead[node] ?? -1
    let idx: Int
    if let reused = freeTracks.popLast() {
      idx = Int(reused)
      nodes[idx] = node
      properties[idx] = property
      values[idx] = initialValue
      velocities[idx] = 0.0
      targets[idx] = initialValue
      segments[idx] = .rest
      settleTimes[idx] = -.infinity
      activeSlots[idx] = -1
      hasPending[idx] = 0
      pending[idx] = .empty
      nodeNext[idx] = prevHead
    } else {
      idx = nodes.count
      nodes.append(node)
      properties.append(property)
      values.append(initialValue)
      velocities.append(0.0)
      targets.append(initialValue)
      segments.append(.rest)
      settleTimes.append(-.infinity)
      activeSlots.append(-1)
      hasPending.append(0)
      pending.append(.empty)
      nodeNext.append(prevHead)
    }

    trackIndex[key] = Int32(idx)
    nodeHead[node] = Int32(idx)
    liveTrackCount += 1
    return idx
  }

  internal mutating func firePending(trackIndex idx: Int) {
    let queued = pending[idx]
    hasPending[idx] = 0
    pending[idx] = .empty
    let explicitVel = queued.initialVelocity.isNaN ? nil : queued.initialVelocity
    startSegment(
      trackIndex: idx,
      at: queued.startTime,
      target: queued.target,
      curve: queued.curve,
      explicitVelocity: explicitVel
    )
  }

  internal func sampleCurrent(trackIndex idx: Int, at now: Double) -> (
    value: Double, velocity: Double
  ) {
    let segment = segments[idx]
    if segment.kind == .rest {
      return (values[idx], 0.0)
    }
    let sampled = segment.sample(at: now)
    return (targets[idx] + sampled.offset, sampled.velocity)
  }

  internal mutating func startSegment(
    trackIndex idx: Int,
    at startAt: Double,
    target: Double,
    curve: MotionCurve,
    explicitVelocity: Double?
  ) {
    let current = sampleCurrent(trackIndex: idx, at: startAt)
    let v0 = explicitVelocity ?? current.velocity
    let eps = properties[idx].settleEpsilon
    let wasActive = activeSlots[idx] >= 0

    let newTarget: Double
    let segment: TrackSegment

    switch curve {
    case .instant:
      let changed = wasActive || current.value != target
      snapTrack(trackIndex: idx, target: target, emitSettle: changed)
      return

    case .spring(let spring):
      newTarget = target
      segment = .makeSpring(
        spring,
        startTime: startAt,
        offset: current.value - target,
        velocity: v0,
        posEps: eps.position,
        velEps: eps.velocity
      )

    case .tween(let duration, let easing):
      newTarget = target
      segment = .makeTween(
        duration: duration,
        easing: easing,
        startTime: startAt,
        offset: current.value - target,
        velocity: v0
      )

    case .decay(let decay):
      newTarget = decay.project(from: current.value, velocity: v0)
      segment = .makeDecay(
        decay,
        startTime: startAt,
        velocity: v0,
        posEps: eps.position,
        velEps: eps.velocity
      )
    }

    if segment.kind == .rest {
      let changed = wasActive || current.value != newTarget
      snapTrack(trackIndex: idx, target: newTarget, emitSettle: changed)
    } else {
      targets[idx] = newTarget
      segments[idx] = segment
      values[idx] = current.value
      velocities[idx] = v0
      settleTimes[idx] = segment.endTime
      activate(trackIndex: idx)
    }
  }

  internal mutating func snapTrack(trackIndex idx: Int, target: Double, emitSettle: Bool) {
    targets[idx] = target
    values[idx] = target
    velocities[idx] = 0.0
    segments[idx] = .rest
    settleTimes[idx] = -.infinity
    if hasPending[idx] == 0 {
      deactivate(trackIndex: idx)
    }
    if emitSettle {
      settledBuffer.append(SettledEvent(node: nodes[idx], property: properties[idx], value: target))
    }
  }

  internal mutating func activate(trackIndex idx: Int) {
    if activeSlots[idx] < 0 {
      activeSlots[idx] = Int32(activeIndices.count)
      activeIndices.append(Int32(idx))
    }
  }

  internal mutating func deactivate(trackIndex idx: Int) {
    let slot = Int(activeSlots[idx])
    if slot >= 0 {
      deactivateSlot(slot)
    }
  }

  internal mutating func deactivateSlot(_ slot: Int) {
    let removed = Int(activeIndices[slot])
    let lastSlot = activeIndices.count - 1
    if slot < lastSlot {
      let moved = activeIndices[lastSlot]
      activeIndices[slot] = moved
      activeSlots[Int(moved)] = Int32(slot)
    }
    _ = activeIndices.removeLast()
    activeSlots[removed] = -1
  }
}
