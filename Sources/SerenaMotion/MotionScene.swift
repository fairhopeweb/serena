public import SerenaCore
public import SerenaLayout

/// Presence lifecycle phase of a mounted node in `MotionScene`.
@frozen
public enum PresencePhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case entering = 0
  case present = 1
  case exiting = 2

  internal var traceLabel: String {
    switch self {
    case .entering:
      return "entering"
    case .present:
      return "present"
    case .exiting:
      return "exiting"
    }
  }
}

/// Composable enter/exit transition describing the absent (`presence == 0`) appearance of a node.
///
/// Presence progress `p` in `[0, 1]` blends each channel toward identity (`opacity: 1`, `scale: 1`,
/// `offset: .zero`, `blur: 0`). Under reduced motion, only `opacity` fades.
@frozen
public struct Transition: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var opacity: Double
  public var scale: Double
  public var offset: SIMD2<Double>
  public var blur: Double
  public var enterCurve: MotionCurve
  public var exitCurve: MotionCurve

  public static let identity = Self(opacity: 1.0, scale: 1.0, offset: .zero, blur: 0.0)
  public static let fade = Self(opacity: 0.0)

  @inlinable
  public init(
    opacity: Double = 0.0,
    scale: Double = 1.0,
    offset: SIMD2<Double> = .zero,
    blur: Double = 0.0,
    enterCurve: MotionCurve = .spring(.snappy),
    exitCurve: MotionCurve = .spring(.snappy)
  ) {
    self.opacity = opacity.isFinite ? min(max(opacity, 0.0), 1.0) : 0.0
    self.scale = scale.isFinite ? scale : 1.0
    self.offset = SIMD2(offset.x.isFinite ? offset.x : 0.0, offset.y.isFinite ? offset.y : 0.0)
    self.blur = blur.isFinite ? max(blur, 0.0) : 0.0
    self.enterCurve = enterCurve
    self.exitCurve = exitCurve
  }

  @inlinable
  public static func scale(_ scale: Double, opacity: Double = 0.0) -> Self {
    Self(opacity: opacity, scale: scale)
  }

  @inlinable
  public static func offset(_ offset: SIMD2<Double>, opacity: Double = 0.0) -> Self {
    Self(opacity: opacity, offset: offset)
  }

  @inlinable
  public static func blur(_ radius: Double, opacity: Double = 0.0) -> Self {
    Self(opacity: opacity, blur: radius)
  }

  @inlinable
  public func combined(with other: Self) -> Self {
    Self(
      opacity: opacity * other.opacity,
      scale: scale * other.scale,
      offset: offset + other.offset,
      blur: blur + other.blur,
      enterCurve: other.enterCurve,
      exitCurve: other.exitCurve
    )
  }

  @inlinable
  internal var isVisualIdentity: Bool {
    opacity == 1.0 && scale == 1.0 && offset == .zero && blur == 0.0
  }
}

/// Target state committed by the app/layout layer for one keyed node in `MotionScene`.
@frozen
public struct SceneTargetNode: BitwiseCopyable, Sendable, Equatable {
  public var id: MotionNodeID
  public var rect: LayoutRect
  public var opacity: Double
  public var scale: Double
  public var rotation: Double
  public var cornerRadius: Double
  public var blur: Double
  public var fill: Color
  public var transition: Transition
  public var layoutCurve: MotionCurve

  @inlinable
  public init(
    id: MotionNodeID,
    rect: LayoutRect,
    opacity: Double = 1.0,
    scale: Double = 1.0,
    rotation: Double = 0.0,
    cornerRadius: Double = 0.0,
    blur: Double = 0.0,
    fill: Color = .clear,
    transition: Transition = .fade,
    layoutCurve: MotionCurve = .spring(.snappy)
  ) {
    self.id = id
    self.rect = rect
    self.opacity = opacity
    self.scale = scale
    self.rotation = rotation
    self.cornerRadius = cornerRadius
    self.blur = blur
    self.fill = fill
    self.transition = transition
    self.layoutCurve = layoutCurve
  }
}

/// Resolved per-frame presentation output ready for rendering or motion tracing.
@frozen
public struct PresentedNode: BitwiseCopyable, Sendable, Equatable {
  public var id: MotionNodeID
  public var rect: LayoutRect
  public var opacity: Double
  public var scale: Double
  public var rotation: Double
  public var cornerRadius: Double
  public var blur: Double
  public var fill: Color
  public var phase: PresencePhase

  @inlinable
  public init(
    id: MotionNodeID,
    rect: LayoutRect,
    opacity: Double,
    scale: Double,
    rotation: Double,
    cornerRadius: Double = 0.0,
    blur: Double,
    fill: Color = .clear,
    phase: PresencePhase
  ) {
    self.id = id
    self.rect = rect
    self.opacity = opacity
    self.scale = scale
    self.rotation = rotation
    self.cornerRadius = cornerRadius
    self.blur = blur
    self.fill = fill
    self.phase = phase
  }
}

@usableFromInline
internal struct SceneTrackSlots: BitwiseCopyable, Sendable {
  var x: Int32
  var y: Int32
  var right: Int32
  var bottom: Int32
  var opacity: Int32
  var scale: Int32
  var rotation: Int32
  var cornerRadius: Int32
  var blur: Int32
  var fillR: Int32
  var fillG: Int32
  var fillB: Int32
  var fillA: Int32
  var presence: Int32
}

@usableFromInline
internal struct SceneNodeRecord: BitwiseCopyable, Sendable {
  var id: MotionNodeID
  var target: SceneTargetNode
  var tracks: SceneTrackSlots
  var phase: PresencePhase
  var alive: UInt8
  var seenEpoch: UInt64
}

/// Retained motion scene reconciling target node commits against an owned `AnimationStore`.
///
/// Handles presence lifecycles (keeping exiting nodes mounted until their exit settles, reviving
/// interrupted exits with exact velocity continuity), layout-by-edge animation, and reduced-motion
/// fade fallback.
public struct MotionScene: ~Copyable, Sendable {
  public internal(set) var store: AnimationStore
  public var reducedMotion: Bool
  public var reducedFadeDuration: Double

  internal var records: UniqueArray<SceneNodeRecord>
  internal var freeRecords: UniqueArray<Int32>
  internal var pendingUnmounts: UniqueArray<Int32>
  internal var exitedBuffer: UniqueArray<MotionNodeID>
  internal var slotByID: [MotionNodeID: Int32] = [:]
  internal var commitEpoch: UInt64 = 0
  internal var liveCount: Int = 0
  internal var activeExitCount: Int = 0

  public init(
    capacity: Int = 64,
    reducedMotion: Bool = false,
    reducedFadeDuration: Double = 0.18
  ) {
    let cap = max(capacity, 8)
    self.store = AnimationStore(capacity: cap * 8)
    self.reducedMotion = reducedMotion
    self.reducedFadeDuration = reducedFadeDuration.isFinite ? max(reducedFadeDuration, 0.01) : 0.18
    self.records = UniqueArray(capacity: cap)
    self.freeRecords = UniqueArray(capacity: 16)
    self.pendingUnmounts = UniqueArray(capacity: 16)
    self.exitedBuffer = UniqueArray(capacity: 16)
  }

  /// Number of currently mounted nodes (including `.exiting` nodes still finishing their exit).
  public var mountedCount: Int {
    liveCount
  }

  /// Number of currently presented nodes (matches `mountedCount`).
  public var presentedCount: Int {
    liveCount
  }

  /// Number of nodes currently in `.exiting` phase.
  public var exitingCount: Int {
    activeExitCount
  }

  /// Reconciles committed target nodes at `time`, animating layout-by-edge changes, entering new
  /// nodes, reviving interrupted exits, and transitioning removed nodes into `.exiting`.
  public mutating func commit(
    targets: [SceneTargetNode],
    at time: Double,
    animateInsertions: Bool = true
  ) {
    guard time.isFinite else {
      return
    }
    commitEpoch &+= 1
    let epoch = commitEpoch

    for target in targets {
      if let rawSlot = slotByID[target.id] {
        updateExisting(slot: Int(rawSlot), target: target, at: time, epoch: epoch)
      } else {
        mountNew(target: target, at: time, animateInsertion: animateInsertions, epoch: epoch)
      }
    }

    scheduleMissingExits(epoch: epoch, at: time)
    reconcileSettledPresence()
  }

  /// Incrementally reconciles only `updatedTargets` and explicitly `removedIDs` at `time`,
  /// skipping untouched mounted subtrees in O(updated + removed) time.
  public mutating func commitDelta(
    updatedTargets: [SceneTargetNode],
    removedIDs: [MotionNodeID],
    at time: Double,
    animateInsertions: Bool = true
  ) {
    guard time.isFinite else {
      return
    }
    commitEpoch &+= 1
    let epoch = commitEpoch

    for target in updatedTargets {
      if let rawSlot = slotByID[target.id] {
        updateExisting(slot: Int(rawSlot), target: target, at: time, epoch: epoch)
      } else {
        mountNew(target: target, at: time, animateInsertion: animateInsertions, epoch: epoch)
      }
    }

    scheduleRemovedExits(removedIDs: removedIDs, epoch: epoch, at: time)
    reconcileSettledPresence()
  }

  /// Advances animations to `time`, transitions settled entrances to `.present`, and unmounts
  /// settled exits. Returns `true` while any animation or exit remains active.
  @discardableResult
  public mutating func tick(at time: Double) -> Bool {
    guard time.isFinite else {
      return store.activeTrackCount > 0 || activeExitCount > 0
    }
    _ = store.tick(at: time)
    reconcileSettledPresence()
    return store.activeTrackCount > 0 || activeExitCount > 0
  }

  /// Current phase of a mounted node, or `nil` if unmounted.
  public func phase(of id: MotionNodeID) -> PresencePhase? {
    guard let slot = slotByID[id] else {
      return nil
    }
    return records[Int(slot)].phase
  }

  /// Resolves the presented state of a single mounted node.
  public func presentedNode(id: MotionNodeID) -> PresentedNode? {
    guard let slot = slotByID[id] else {
      return nil
    }
    return resolvePresented(slot: Int(slot))
  }

  /// Zero-allocation visitor iterating every mounted `PresentedNode`.
  public func forEachPresentedNode(_ body: (PresentedNode) -> Void) {
    var i = 0
    while i < records.count {
      if records[i].alive != 0 {
        body(resolvePresented(slot: i))
      }
      i &+= 1
    }
  }

  /// Resolves all mounted nodes (including `.entering` and still-mounted `.exiting` nodes).
  public func presentedNodes() -> [PresentedNode] {
    var result: [PresentedNode] = []
    result.reserveCapacity(liveCount)
    forEachPresentedNode { node in
      result.append(node)
    }
    return result
  }

  /// Drains node IDs that finished exiting and were unmounted since the last call.
  public mutating func drainExitedNodes() -> [MotionNodeID] {
    guard !exitedBuffer.isEmpty else {
      return []
    }
    var result: [MotionNodeID] = []
    result.reserveCapacity(exitedBuffer.count)
    for i in 0..<exitedBuffer.count {
      result.append(exitedBuffer[i])
    }
    exitedBuffer.removeAll()
    return result
  }
}
