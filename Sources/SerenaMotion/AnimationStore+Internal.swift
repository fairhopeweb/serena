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
      trackMeta[idx] = .empty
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
      trackMeta.append(.empty)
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
    startSegment(
      trackIndex: idx,
      at: queued.startTime,
      target: queued.target,
      spec: queued.spec,
      reusingCompletion: true
    )
  }

  internal func sampleCurrent(trackIndex idx: Int, at now: Double) -> (
    value: Double, velocity: Double
  ) {
    let segment = segments[idx]
    var val: Double
    var vel: Double
    if segment.kind == .rest {
      val = values[idx]
      vel = 0.0
    } else {
      let sampled = segment.sample(at: now)
      val = targets[idx] + sampled.offset
      vel = sampled.velocity
    }
    if trackMeta[idx].hasAdditive != 0, let stack = additiveStacks[Int32(idx)] {
      let add = stack.sampleReadOnly(at: now)
      if segment.kind == .rest {
        val = targets[idx] + add.offset
        vel = add.velocity
      } else {
        val += add.offset
        vel += add.velocity
      }
    }
    return (val, vel)
  }

  internal mutating func sampleActiveTrack(trackIndex idx: Int, at now: Double) {
    let segment = segments[idx]
    let target = targets[idx]
    var hasPrimary = segment.kind != .rest
    var settledPrimaryNow = false
    var offset = 0.0
    var vel = 0.0
    if hasPrimary {
      if now >= settleTimes[idx] {
        segments[idx] = .rest
        hasPrimary = false
        settledPrimaryNow = true
      } else {
        let sampled = segment.sample(at: now)
        offset = sampled.offset
        vel = sampled.velocity
      }
    }
    if trackMeta[idx].hasAdditive != 0 {
      let key = Int32(idx)
      if var stack = additiveStacks[key] {
        let add = stack.sampleAndPrune(at: now)
        offset += add.offset
        vel += add.velocity
        if stack.count == 0 {
          additiveStacks.removeValue(forKey: key)
          trackMeta[idx].hasAdditive = 0
        } else {
          additiveStacks[key] = stack
        }
      } else {
        trackMeta[idx].hasAdditive = 0
      }
      values[idx] = target + offset
      velocities[idx] = vel
    } else if hasPrimary {
      values[idx] = target + offset
      velocities[idx] = vel
    } else if settledPrimaryNow {
      values[idx] = target
      velocities[idx] = 0.0
    }
  }

  internal mutating func startSegment(
    trackIndex idx: Int,
    at startAt: Double,
    target: Double,
    spec: MotionAnimationSpec,
    reusingCompletion: Bool
  ) {
    let wasActive = activeSlots[idx] >= 0
    if !reusingCompletion {
      if spec.completionToken != 0 {
        attachCompletionToken(
          trackIndex: idx, token: spec.completionToken, criteria: spec.completionCriteria
        )
      } else {
        detachCompletionToken(trackIndex: idx, finished: false)
      }
    }

    if spec.blend == .additive && wasActive && !spec.curve.isInstant
      && spec.remainingRepeatsAfterFirst == 0 && trackMeta[idx].remainingRepeats == 0
    {
      if tryStartAdditiveLayer(trackIndex: idx, at: startAt, target: target, spec: spec) {
        return
      }
    }

    let current = sampleCurrent(trackIndex: idx, at: startAt)
    clearAdditive(trackIndex: idx)
    let v0 = spec.initialVelocity ?? current.velocity
    let effectiveCurve = resolveEffectiveCurve(
      trackIndex: idx,
      wasActive: wasActive,
      currentValue: current.value,
      target: target,
      spec: spec
    )
    let (newTarget, segment) = buildSegment(
      property: properties[idx],
      curve: effectiveCurve,
      startAt: startAt,
      currentValue: current.value,
      target: target,
      velocity: v0
    )

    if segment.kind == .rest {
      let changed = wasActive || current.value != newTarget
      snapTrack(trackIndex: idx, target: newTarget, emitSettle: changed)
      return
    }

    targets[idx] = newTarget
    segments[idx] = segment
    values[idx] = current.value
    velocities[idx] = v0
    settleTimes[idx] = segment.endTime
    trackMeta[idx].origin = current.value
    trackMeta[idx].finalTarget = newTarget
    trackMeta[idx].logicalEndTime = segment.logicalEndTime
    trackMeta[idx].remainingRepeats = spec.remainingRepeatsAfterFirst
    trackMeta[idx].autoreverses = spec.autoreverses ? 1 : 0
    trackMeta[idx].isReversedLeg = 0
    trackMeta[idx].repeatCurve = effectiveCurve
    activate(trackIndex: idx)
  }

  private mutating func tryStartAdditiveLayer(
    trackIndex idx: Int,
    at startAt: Double,
    target: Double,
    spec: MotionAnimationSpec
  ) -> Bool {
    let oldTarget = targets[idx]
    var deltaOffset = oldTarget - target
    var v0 = spec.initialVelocity ?? 0.0
    let eps = properties[idx].settleEpsilon
    let key = Int32(idx)
    var stack = additiveStacks[key] ?? AdditiveStack()
    stack.pruneExpired(at: startAt)
    if stack.count >= Int32(AdditiveStack.maxLayers) {
      let evicted = stack.evictOldest(at: startAt)
      deltaOffset += evicted.offset
      v0 += evicted.velocity
    }
    let layerSeg = buildSegment(
      property: properties[idx],
      curve: spec.curve,
      startAt: startAt,
      currentValue: target + deltaOffset,
      target: target,
      velocity: v0
    ).segment
    if layerSeg.kind == .rest && abs(deltaOffset) > eps.position {
      return false
    }
    targets[idx] = target
    trackMeta[idx].finalTarget = target
    trackMeta[idx].remainingRepeats = 0
    if layerSeg.kind != .rest {
      stack.push(AdditiveLayer(segment: layerSeg, endTime: layerSeg.endTime))
      additiveStacks[key] = stack
      trackMeta[idx].hasAdditive = 1
      trackMeta[idx].logicalEndTime = max(trackMeta[idx].logicalEndTime, layerSeg.logicalEndTime)
      let sampled = sampleCurrent(trackIndex: idx, at: startAt)
      values[idx] = sampled.value
      velocities[idx] = sampled.velocity
      activate(trackIndex: idx)
    } else if stack.count > 0 {
      additiveStacks[key] = stack
      trackMeta[idx].hasAdditive = 1
      let sampled = sampleCurrent(trackIndex: idx, at: startAt)
      values[idx] = sampled.value
      velocities[idx] = sampled.velocity
    } else {
      additiveStacks.removeValue(forKey: key)
      trackMeta[idx].hasAdditive = 0
      if segments[idx].kind == .rest {
        snapTrack(trackIndex: idx, target: target, emitSettle: true)
      }
    }
    return true
  }

  private func resolveEffectiveCurve(
    trackIndex idx: Int,
    wasActive: Bool,
    currentValue: Double,
    target: Double,
    spec: MotionAnimationSpec
  ) -> MotionCurve {
    guard spec.blend == .proportional, wasActive,
      case .tween(let duration, let easing) = spec.curve,
      duration > 0.0
    else {
      return spec.curve
    }
    let origSpan = abs(targets[idx] - trackMeta[idx].origin)
    guard origSpan > 1e-6 else {
      return spec.curve
    }
    let remaining = abs(target - currentValue)
    let fraction = min(max(remaining / origSpan, 0.05), 1.0)
    return .tween(duration: duration * fraction, easing: easing)
  }

  internal func buildSegment(
    property: MotionProperty,
    curve: MotionCurve,
    startAt: Double,
    currentValue: Double,
    target: Double,
    velocity v0: Double
  ) -> (newTarget: Double, segment: TrackSegment) {
    let eps = property.settleEpsilon
    switch curve {
    case .instant:
      return (target, .rest)
    case .spring(let spring):
      let seg = TrackSegment.makeSpring(
        spring,
        startTime: startAt,
        offset: currentValue - target,
        velocity: v0,
        posEps: eps.position,
        velEps: eps.velocity
      )
      return (target, seg)
    case .tween(let duration, let easing):
      let seg = TrackSegment.makeTween(
        duration: duration,
        easing: easing,
        startTime: startAt,
        offset: currentValue - target,
        velocity: v0
      )
      return (target, seg)
    case .decay(let decay):
      let projected = decay.project(from: currentValue, velocity: v0)
      let seg = TrackSegment.makeDecay(
        decay,
        startTime: startAt,
        velocity: v0,
        posEps: eps.position,
        velEps: eps.velocity
      )
      return (projected, seg)
    }
  }
}

extension AnimationStore {
  /// Cancel delays and finish even an infinite autoreverse on the authored endpoint.
  /// Snapping through the normal completion counters preserves grouped and logical completions.
  internal mutating func settleActiveTracks() {
    while !activeIndices.isEmpty {
      let idx = Int(activeIndices[activeIndices.count - 1])
      let endpoint = hasPending[idx] != 0 ? pending[idx].target : trackMeta[idx].finalTarget
      pending[idx] = .empty
      hasPending[idx] = 0
      snapTrack(trackIndex: idx, target: endpoint, emitSettle: true)
    }
  }

  internal mutating func snapTrack(trackIndex idx: Int, target: Double, emitSettle: Bool) {
    clearAdditive(trackIndex: idx)
    targets[idx] = target
    values[idx] = target
    velocities[idx] = 0.0
    segments[idx] = .rest
    settleTimes[idx] = -.infinity
    trackMeta[idx].remainingRepeats = 0
    trackMeta[idx].logicalEndTime = -.infinity
    completeTrackTokenIfPending(trackIndex: idx, finished: true)
    if hasPending[idx] == 0 {
      deactivate(trackIndex: idx)
    }
    if emitSettle {
      settledBuffer.append(SettledEvent(node: nodes[idx], property: properties[idx], value: target))
    }
  }

  internal mutating func attachCompletionToken(
    trackIndex idx: Int,
    token: UInt64,
    criteria: AnimationCompletionCriteria
  ) {
    let existing = trackMeta[idx].completionToken
    if existing == token && trackMeta[idx].logicalEmitted == 0 {
      trackMeta[idx].completionCriteria = criteria
      return
    }
    detachCompletionToken(trackIndex: idx, finished: false)
    trackMeta[idx].completionToken = token
    trackMeta[idx].completionCriteria = criteria
    trackMeta[idx].logicalEmitted = 0
    retainCompletionCount(token)
  }

  /// Hold each transaction open until every lane has registered. An unchanged leading
  /// edge may settle synchronously before the trailing edge even starts animating.
  internal mutating func beginCommit(tokens: [UInt64]) {
    for token in tokens where token != 0 { retainCompletionCount(token) }
  }

  internal mutating func endCommit(tokens: [UInt64]) {
    for token in tokens where token != 0 { releaseCompletionCount(token: token, finished: true) }
  }

  private mutating func retainCompletionCount(_ token: UInt64) {
    var counter = completionCounters[token] ?? CompletionCounter(activeCount: 0, anyInterrupted: 0)
    counter.activeCount &+= 1
    completionCounters[token] = counter
  }

  internal mutating func detachCompletionToken(trackIndex idx: Int, finished: Bool) {
    let token = trackMeta[idx].completionToken
    guard token != 0 else { return }
    let alreadyEmitted = trackMeta[idx].logicalEmitted != 0
    trackMeta[idx].completionToken = 0
    trackMeta[idx].logicalEmitted = 0
    guard !alreadyEmitted else { return }
    releaseCompletionCount(token: token, finished: finished)
  }

  internal mutating func emitLogicalCompletionIfReady(trackIndex idx: Int, at now: Double) {
    let meta = trackMeta[idx]
    guard hasPending[idx] == 0,
      meta.remainingRepeats == 0,
      meta.completionToken != 0,
      meta.logicalEmitted == 0,
      meta.completionCriteria == .logicallyComplete,
      now >= meta.logicalEndTime
    else {
      return
    }
    trackMeta[idx].logicalEmitted = 1
    releaseCompletionCount(token: meta.completionToken, finished: true)
  }

  internal mutating func completeTrackTokenIfPending(trackIndex idx: Int, finished: Bool) {
    let token = trackMeta[idx].completionToken
    guard token != 0 else { return }
    let alreadyEmitted = trackMeta[idx].logicalEmitted != 0
    trackMeta[idx].completionToken = 0
    trackMeta[idx].logicalEmitted = 0
    guard !alreadyEmitted else { return }
    releaseCompletionCount(token: token, finished: finished)
  }

  private mutating func releaseCompletionCount(token: UInt64, finished: Bool) {
    guard var counter = completionCounters[token] else { return }
    if !finished {
      counter.anyInterrupted = 1
    }
    counter.activeCount -= 1
    if counter.activeCount <= 0 {
      completionCounters.removeValue(forKey: token)
      completionBuffer.append(
        MotionCompletionEvent(token: token, finished: counter.anyInterrupted == 0)
      )
    } else {
      completionCounters[token] = counter
    }
  }

  internal mutating func clearAdditive(trackIndex idx: Int) {
    if trackMeta[idx].hasAdditive != 0 {
      additiveStacks.removeValue(forKey: Int32(idx))
      trackMeta[idx].hasAdditive = 0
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
