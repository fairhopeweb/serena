/// Stable identity key for an animated node inside `AnimationStore` and `MotionScene`.
@frozen
package struct MotionNodeID:
  RawRepresentable, ExpressibleByIntegerLiteral, BitwiseCopyable, Sendable, Equatable, Hashable
{
  package let rawValue: UInt64

  @inlinable
  package init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @inlinable
  package init(_ rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @inlinable
  package init(integerLiteral value: UInt64) {
    self.rawValue = value
  }
}

/// Scalar property lane tracked by `AnimationStore`.
@frozen
public enum MotionProperty: UInt16, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case x = 0
  case y = 1
  case width = 2
  case height = 3
  case opacity = 4
  case scale = 5
  case rotation = 6
  case cornerRadius = 7
  case blur = 8
  case fillR = 9
  case fillG = 10
  case fillB = 11
  case fillA = 12
  case offsetX = 13
  case offsetY = 14
  case right = 15
  case bottom = 16
  case presence = 17
  case scaleY = 18
  case cornerRadiusTR = 19
  case cornerRadiusBR = 20
  case cornerRadiusBL = 21
  case borderR = 22
  case borderG = 23
  case borderB = 24
  case borderA = 25
  case borderWidth = 26
  case shadowR = 27
  case shadowG = 28
  case shadowB = 29
  case shadowA = 30
  case shadowSigma = 31
  case shadowOffsetX = 32
  case shadowOffsetY = 33
  case backdropBlur = 34
  case contentTransition = 35
  case foregroundR = 36
  case foregroundG = 37
  case foregroundB = 38
  case foregroundA = 39

  /// Alias for `scale` (horizontal scale factor).
  @inlinable
  public static var scaleX: Self { .scale }

  /// Settle thresholds `(position, velocity)` calibrated per property class.
  @inlinable
  package var settleEpsilon: (position: Double, velocity: Double) {
    switch self {
    case .x, .y, .width, .height, .right, .bottom, .offsetX, .offsetY,
      .cornerRadius, .cornerRadiusTR, .cornerRadiusBR, .cornerRadiusBL,
      .blur, .backdropBlur, .borderWidth, .shadowSigma, .shadowOffsetX, .shadowOffsetY:
      return (1e-3, 1e-2)
    case .scale, .scaleY, .rotation, .presence, .contentTransition:
      return (1e-4, 1e-3)
    case .opacity,
      .fillR, .fillG, .fillB, .fillA,
      .borderR, .borderG, .borderB, .borderA,
      .shadowR, .shadowG, .shadowB, .shadowA,
      .foregroundR, .foregroundG, .foregroundB, .foregroundA:
      return (1.0 / 1024.0, 1e-2)
    }
  }
}

/// Event emitted when a track reaches its resting target and leaves the active set.
@frozen
package struct SettledEvent: BitwiseCopyable, Sendable, Equatable, Hashable {
  package let node: MotionNodeID
  package let property: MotionProperty
  package let value: Double

  @inlinable
  package init(node: MotionNodeID, property: MotionProperty, value: Double) {
    self.node = node
    self.property = property
    self.value = value
  }
}

@usableFromInline
internal struct TrackKey: BitwiseCopyable, Sendable, Equatable, Hashable {
  let node: MotionNodeID
  let property: MotionProperty
}

/// Struct-of-Arrays animation store backed by Swift 6.4 `UniqueArray` columns.
///
/// Hot `tick(at:)` walks only dense active track indices with zero CoW, zero ARC, and zero heap
/// allocations once steady-state capacity is reached.
package struct AnimationStore: ~Copyable, Sendable {
  package private(set) var time: Double = 0.0

  internal var nodes: UniqueArray<MotionNodeID>
  internal var properties: UniqueArray<MotionProperty>
  internal var values: UniqueArray<Double>
  internal var velocities: UniqueArray<Double>
  internal var targets: UniqueArray<Double>
  internal var segments: UniqueArray<TrackSegment>
  internal var settleTimes: UniqueArray<Double>
  internal var activeSlots: UniqueArray<Int32>
  internal var hasPending: UniqueArray<UInt8>
  internal var pending: UniqueArray<PendingAnimation>
  internal var trackMeta: UniqueArray<TrackMeta>
  internal var nodeNext: UniqueArray<Int32>

  internal var activeIndices: UniqueArray<Int32>
  internal var freeTracks: UniqueArray<Int32>
  internal var settledBuffer: UniqueArray<SettledEvent>
  internal var completionBuffer: UniqueArray<MotionCompletionEvent>

  internal var trackIndex: [TrackKey: Int32] = [:]
  internal var nodeHead: [MotionNodeID: Int32] = [:]
  internal var additiveStacks: [Int32: AdditiveStack] = [:]
  internal var completionCounters: [UInt64: CompletionCounter] = [:]
  internal var liveTrackCount: Int = 0

  package init(capacity: Int = 64) {
    let cap = max(capacity, 8)
    self.nodes = UniqueArray(capacity: cap)
    self.properties = UniqueArray(capacity: cap)
    self.values = UniqueArray(capacity: cap)
    self.velocities = UniqueArray(capacity: cap)
    self.targets = UniqueArray(capacity: cap)
    self.segments = UniqueArray(capacity: cap)
    self.settleTimes = UniqueArray(capacity: cap)
    self.activeSlots = UniqueArray(capacity: cap)
    self.hasPending = UniqueArray(capacity: cap)
    self.pending = UniqueArray(capacity: cap)
    self.trackMeta = UniqueArray(capacity: cap)
    self.nodeNext = UniqueArray(capacity: cap)
    self.activeIndices = UniqueArray(capacity: cap)
    self.freeTracks = UniqueArray(capacity: 16)
    self.settledBuffer = UniqueArray(capacity: cap)
    self.completionBuffer = UniqueArray(capacity: 16)
  }

  /// Number of currently animating (or delay-waiting) tracks.
  package var activeTrackCount: Int { activeIndices.count }

  /// Number of live tracks currently stored.
  package var trackCount: Int { liveTrackCount }

  /// Number of settled events accumulated since the last drain.
  package var settledEventCount: Int { settledBuffer.count }

  /// Number of completion events accumulated since the last drain.
  package var completionEventCount: Int { completionBuffer.count }

  /// Zero-allocation indexed read of a settled event accumulated since the last drain.
  package func settledEvent(at index: Int) -> SettledEvent {
    settledBuffer[index]
  }

  /// Zero-allocation indexed read of a completion event accumulated since the last drain.
  package func completionEvent(at index: Int) -> MotionCompletionEvent {
    completionBuffer[index]
  }

  /// Immediately snaps `(node, property)` to `value` with zero velocity, canceling any motion.
  package mutating func set(
    node: MotionNodeID,
    property: MotionProperty,
    value: Double,
    at timestamp: Double? = nil
  ) {
    _ = setReturningTrackIndex(node: node, property: property, value: value, at: timestamp)
  }

  internal mutating func setReturningTrackIndex(
    node: MotionNodeID,
    property: MotionProperty,
    value: Double,
    at timestamp: Double? = nil
  ) -> Int32 {
    guard value.isFinite else {
      return trackIndex[TrackKey(node: node, property: property)] ?? -1
    }
    if let timestamp, timestamp.isFinite {
      time = max(time, timestamp)
    }
    let idx = ensureTrack(node: node, property: property, initialValue: value)
    detachCompletionToken(trackIndex: idx, finished: false)
    clearAdditive(trackIndex: idx)
    values[idx] = value
    velocities[idx] = 0.0
    targets[idx] = value
    segments[idx] = .rest
    settleTimes[idx] = -.infinity
    hasPending[idx] = 0
    pending[idx] = .empty
    trackMeta[idx] = .empty
    deactivate(trackIndex: idx)
    return Int32(idx)
  }

  /// Animates `(node, property)` toward `target` with velocity-preserving retargeting.
  package mutating func animate(
    node: MotionNodeID,
    property: MotionProperty,
    to target: Double,
    curve: MotionCurve = .spring(.snappy),
    delay: Double = 0.0,
    initialVelocity: Double? = nil,
    at timestamp: Double? = nil
  ) {
    let spec = MotionAnimationSpec(
      curve: curve,
      delay: delay,
      initialVelocity: initialVelocity
    )
    animate(node: node, property: property, to: target, spec: spec, at: timestamp)
  }

  /// Animates `(node, property)` toward `target` using full timing, repeat, blend, and completion
  /// options in `spec`.
  @discardableResult
  package mutating func animate(
    node: MotionNodeID,
    property: MotionProperty,
    to target: Double,
    spec: MotionAnimationSpec,
    at timestamp: Double? = nil
  ) -> Int32 {
    guard target.isFinite && spec.delay.isFinite else {
      return trackIndex[TrackKey(node: node, property: property)] ?? -1
    }
    let startAt: Double
    if let timestamp {
      guard timestamp.isFinite else {
        return trackIndex[TrackKey(node: node, property: property)] ?? -1
      }
      startAt = timestamp
    } else {
      startAt = time
    }
    let idx = ensureTrack(node: node, property: property, initialValue: target)

    if spec.delay > 0.0 {
      if spec.completionToken != 0 {
        attachCompletionToken(
          trackIndex: idx, token: spec.completionToken, criteria: spec.completionCriteria
        )
      } else {
        detachCompletionToken(trackIndex: idx, finished: false)
      }
      pending[idx] = PendingAnimation(startTime: startAt + spec.delay, target: target, spec: spec)
      hasPending[idx] = 1
      activate(trackIndex: idx)
      return Int32(idx)
    }

    hasPending[idx] = 0
    pending[idx] = .empty
    startSegment(
      trackIndex: idx,
      at: startAt,
      target: target,
      spec: spec,
      reusingCompletion: false
    )
    return Int32(idx)
  }

  /// Monotonically advances active tracks to `now`, emitting settle and completion events and
  /// returning whether any track remains active. Performs zero heap allocations once steady.
  @discardableResult
  package mutating func tick(at now: Double) -> Bool {
    guard now.isFinite else {
      return !activeIndices.isEmpty
    }
    let clampedNow = max(time, now)
    time = clampedNow
    var slot = 0
    while slot < activeIndices.count {
      let idx = Int(activeIndices[slot])
      if hasPending[idx] != 0 && pending[idx].startTime <= clampedNow {
        firePending(trackIndex: idx)
        if activeSlots[idx] < 0 {
          continue
        }
      }

      if advanceRepeatIfNeeded(trackIndex: idx, at: clampedNow) {
        if activeSlots[idx] < 0 {
          continue
        }
      }

      sampleActiveTrack(trackIndex: idx, at: clampedNow)
      emitLogicalCompletionIfReady(trackIndex: idx, at: clampedNow)

      let meta = trackMeta[idx]
      let primarySettled = clampedNow >= settleTimes[idx]
      if hasPending[idx] == 0 && primarySettled && meta.remainingRepeats == 0
        && meta.hasAdditive == 0
      {
        let target = targets[idx]
        values[idx] = target
        velocities[idx] = 0.0
        segments[idx] = .rest
        settleTimes[idx] = -.infinity
        completeTrackTokenIfPending(trackIndex: idx, finished: true)
        trackMeta[idx].logicalEndTime = -.infinity
        settledBuffer.append(
          SettledEvent(node: nodes[idx], property: properties[idx], value: target)
        )
        deactivateSlot(slot)
        continue
      }
      slot += 1
    }
    return !activeIndices.isEmpty
  }

  /// Current sampled scalar value for `(node, property)`.
  package func value(node: MotionNodeID, property: MotionProperty) -> Double? {
    guard let idx = trackIndex[TrackKey(node: node, property: property)] else {
      return nil
    }
    return values[Int(idx)]
  }

  /// Current sampled instantaneous velocity for `(node, property)`.
  package func velocity(node: MotionNodeID, property: MotionProperty) -> Double? {
    guard let idx = trackIndex[TrackKey(node: node, property: property)] else {
      return nil
    }
    return velocities[Int(idx)]
  }

  /// Whether `(node, property)` currently has an active or delayed animation.
  package func isActive(node: MotionNodeID, property: MotionProperty) -> Bool {
    guard let idx = trackIndex[TrackKey(node: node, property: property)] else {
      return false
    }
    return activeSlots[Int(idx)] >= 0
  }

  /// Whether any property track on `node` is currently active.
  package func hasActiveTracks(node: MotionNodeID) -> Bool {
    var cur = nodeHead[node] ?? -1
    while cur >= 0 {
      let idx = Int(cur)
      if activeSlots[idx] >= 0 {
        return true
      }
      cur = nodeNext[idx]
    }
    return false
  }

  /// Whether any active track is currently registered against `token`.
  internal func hasActiveCompletion(token: UInt64) -> Bool {
    guard token != 0 else { return false }
    return (completionCounters[token]?.activeCount ?? 0) > 0
  }

  /// Drains and returns all accumulated settled events while preserving internal buffer capacity.
  package mutating func drainSettledEvents() -> [SettledEvent] {
    guard !settledBuffer.isEmpty else { return [] }
    var result: [SettledEvent] = []
    result.reserveCapacity(settledBuffer.count)
    for i in 0..<settledBuffer.count {
      result.append(settledBuffer[i])
    }
    settledBuffer.removeAll()
    return result
  }

  /// Zero-allocation settled-event drain.
  package mutating func drainSettledEvents(into body: (SettledEvent) -> Void) {
    let count = settledBuffer.count
    for i in 0..<count {
      body(settledBuffer[i])
    }
    settledBuffer.removeAll()
  }

  /// Clears accumulated settled events while preserving capacity.
  package mutating func clearSettledEvents() {
    settledBuffer.removeAll()
  }

  /// Drains and returns all accumulated completion events while preserving internal capacity.
  package mutating func drainCompletionEvents() -> [MotionCompletionEvent] {
    guard !completionBuffer.isEmpty else { return [] }
    var result: [MotionCompletionEvent] = []
    result.reserveCapacity(completionBuffer.count)
    for i in 0..<completionBuffer.count {
      result.append(completionBuffer[i])
    }
    completionBuffer.removeAll()
    return result
  }

  /// Clears accumulated completion events while preserving capacity.
  package mutating func clearCompletionEvents() {
    completionBuffer.removeAll()
  }

  /// Appends an immediate completion event directly (used for zero-track transactions).
  internal mutating func appendCompletionEvent(_ event: MotionCompletionEvent) {
    completionBuffer.append(event)
  }

  /// Removes all tracks belonging to `node` and recycles their SoA slots.
  package mutating func remove(node: MotionNodeID) {
    guard var cur = nodeHead.removeValue(forKey: node) else {
      return
    }
    while cur >= 0 {
      let idx = Int(cur)
      let next = nodeNext[idx]
      let wasActive = activeSlots[idx] >= 0
      detachCompletionToken(trackIndex: idx, finished: !wasActive)
      clearAdditive(trackIndex: idx)
      deactivate(trackIndex: idx)
      trackIndex.removeValue(forKey: TrackKey(node: node, property: properties[idx]))
      hasPending[idx] = 0
      pending[idx] = .empty
      trackMeta[idx] = .empty
      segments[idx] = .rest
      settleTimes[idx] = -.infinity
      nodeNext[idx] = -1
      freeTracks.append(Int32(idx))
      liveTrackCount -= 1
      cur = next
    }
  }
}
