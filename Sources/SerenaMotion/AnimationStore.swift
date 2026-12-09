/// Stable identity key for an animated node inside `AnimationStore` and `MotionScene`.
@frozen
public struct MotionNodeID:
  RawRepresentable, ExpressibleByIntegerLiteral, BitwiseCopyable, Sendable, Equatable, Hashable
{
  public let rawValue: UInt64

  @inlinable
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @inlinable
  public init(_ rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @inlinable
  public init(integerLiteral value: UInt64) {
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

  /// Settle thresholds `(position, velocity)` calibrated per property class.
  @inlinable
  public var settleEpsilon: (position: Double, velocity: Double) {
    switch self {
    case .x, .y, .width, .height, .right, .bottom, .offsetX, .offsetY, .cornerRadius, .blur:
      return (1e-3, 1e-2)
    case .scale, .rotation, .presence:
      return (1e-4, 1e-3)
    case .opacity, .fillR, .fillG, .fillB, .fillA:
      return (1.0 / 1024.0, 1e-2)
    }
  }
}

/// Event emitted when a track reaches its resting target and leaves the active set.
@frozen
public struct SettledEvent: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let node: MotionNodeID
  public let property: MotionProperty
  public let value: Double

  @inlinable
  public init(node: MotionNodeID, property: MotionProperty, value: Double) {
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
public struct AnimationStore: ~Copyable, Sendable {
  public private(set) var time: Double = 0.0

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
  internal var nodeNext: UniqueArray<Int32>

  internal var activeIndices: UniqueArray<Int32>
  internal var freeTracks: UniqueArray<Int32>
  internal var settledBuffer: UniqueArray<SettledEvent>

  internal var trackIndex: [TrackKey: Int32] = [:]
  internal var nodeHead: [MotionNodeID: Int32] = [:]
  internal var liveTrackCount: Int = 0

  public init(capacity: Int = 64) {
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
    self.nodeNext = UniqueArray(capacity: cap)
    self.activeIndices = UniqueArray(capacity: cap)
    self.freeTracks = UniqueArray(capacity: 16)
    self.settledBuffer = UniqueArray(capacity: cap)
  }

  /// Number of currently animating (or delay-waiting) tracks.
  public var activeTrackCount: Int {
    activeIndices.count
  }

  /// Number of live tracks currently stored.
  public var trackCount: Int {
    liveTrackCount
  }

  /// Number of settled events accumulated since the last drain.
  public var settledEventCount: Int {
    settledBuffer.count
  }

  /// Zero-allocation indexed read of a settled event accumulated since the last drain.
  public func settledEvent(at index: Int) -> SettledEvent {
    settledBuffer[index]
  }

  /// Immediately snaps `(node, property)` to `value` with zero velocity, canceling any motion.
  public mutating func set(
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
    values[idx] = value
    velocities[idx] = 0.0
    targets[idx] = value
    segments[idx] = .rest
    settleTimes[idx] = -.infinity
    hasPending[idx] = 0
    pending[idx] = .empty
    deactivate(trackIndex: idx)
    return Int32(idx)
  }

  /// Animates `(node, property)` toward `target` with velocity-preserving retargeting.
  public mutating func animate(
    node: MotionNodeID,
    property: MotionProperty,
    to target: Double,
    curve: MotionCurve = .spring(.snappy),
    delay: Double = 0.0,
    initialVelocity: Double? = nil,
    at timestamp: Double? = nil
  ) {
    guard target.isFinite && delay.isFinite else {
      return
    }
    let startAt: Double
    if let timestamp {
      guard timestamp.isFinite else {
        return
      }
      startAt = timestamp
    } else {
      startAt = time
    }
    let safeVelocity = initialVelocity.flatMap { $0.isFinite ? $0 : nil }
    let idx = ensureTrack(node: node, property: property, initialValue: target)

    if delay > 0.0 {
      pending[idx] = PendingAnimation(
        startTime: startAt + delay,
        target: target,
        curve: curve,
        initialVelocity: safeVelocity ?? .nan
      )
      hasPending[idx] = 1
      activate(trackIndex: idx)
      return
    }

    hasPending[idx] = 0
    pending[idx] = .empty
    startSegment(
      trackIndex: idx,
      at: startAt,
      target: target,
      curve: curve,
      explicitVelocity: safeVelocity
    )
  }

  /// Monotonically advances active tracks to `now`, emitting settle events and returning whether
  /// any track remains active. Performs zero heap allocations once buffers reach working capacity.
  @discardableResult
  public mutating func tick(at now: Double) -> Bool {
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

      let segment = segments[idx]
      let target = targets[idx]
      if segment.kind != .rest {
        let sampled = segment.sample(at: clampedNow)
        values[idx] = target + sampled.offset
        velocities[idx] = sampled.velocity
      }

      if hasPending[idx] == 0 && clampedNow >= settleTimes[idx] {
        values[idx] = target
        velocities[idx] = 0.0
        segments[idx] = .rest
        settleTimes[idx] = -.infinity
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
  public func value(node: MotionNodeID, property: MotionProperty) -> Double? {
    guard let idx = trackIndex[TrackKey(node: node, property: property)] else {
      return nil
    }
    return values[Int(idx)]
  }

  /// Current sampled instantaneous velocity for `(node, property)`.
  public func velocity(node: MotionNodeID, property: MotionProperty) -> Double? {
    guard let idx = trackIndex[TrackKey(node: node, property: property)] else {
      return nil
    }
    return velocities[Int(idx)]
  }

  /// Whether `(node, property)` currently has an active or delayed animation.
  public func isActive(node: MotionNodeID, property: MotionProperty) -> Bool {
    guard let idx = trackIndex[TrackKey(node: node, property: property)] else {
      return false
    }
    return activeSlots[Int(idx)] >= 0
  }

  /// Whether any property track on `node` is currently active.
  public func hasActiveTracks(node: MotionNodeID) -> Bool {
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

  /// Drains and returns all accumulated settled events while preserving internal buffer capacity.
  public mutating func drainSettledEvents() -> [SettledEvent] {
    guard !settledBuffer.isEmpty else {
      return []
    }
    var result: [SettledEvent] = []
    result.reserveCapacity(settledBuffer.count)
    for i in 0..<settledBuffer.count {
      result.append(settledBuffer[i])
    }
    settledBuffer.removeAll()
    return result
  }

  /// Zero-allocation settled-event drain.
  public mutating func drainSettledEvents(into body: (SettledEvent) -> Void) {
    let count = settledBuffer.count
    for i in 0..<count {
      body(settledBuffer[i])
    }
    settledBuffer.removeAll()
  }

  /// Clears accumulated settled events while preserving capacity.
  public mutating func clearSettledEvents() {
    settledBuffer.removeAll()
  }

  /// Removes all tracks belonging to `node` and recycles their SoA slots.
  public mutating func remove(node: MotionNodeID) {
    guard var cur = nodeHead.removeValue(forKey: node) else {
      return
    }
    while cur >= 0 {
      let idx = Int(cur)
      let next = nodeNext[idx]
      deactivate(trackIndex: idx)
      trackIndex.removeValue(forKey: TrackKey(node: node, property: properties[idx]))
      hasPending[idx] = 0
      pending[idx] = .empty
      segments[idx] = .rest
      settleTimes[idx] = -.infinity
      nodeNext[idx] = -1
      freeTracks.append(Int32(idx))
      liveTrackCount -= 1
      cur = next
    }
  }
}
