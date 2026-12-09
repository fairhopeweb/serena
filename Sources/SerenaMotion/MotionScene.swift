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

/// Target state committed by the app/layout layer for one keyed node in `MotionScene`.
@frozen
public struct SceneTargetNode: BitwiseCopyable, Sendable, Equatable {
  public var id: MotionNodeID
  public var rect: LayoutRect
  public var opacity: Double
  public var scale: SIMD2<Double>
  public var rotation: Double
  public var offset: SIMD2<Double>
  /// Per-corner radii `[tl, tr, br, bl]` (negative selects continuous squircle).
  public var cornerRadii: SIMD4<Double>
  public var blur: Double
  public var backdropBlur: Double
  public var fill: Color
  public var borderColor: Color
  public var borderWidth: Double
  public var shadowColor: Color
  public var shadowSigma: Double
  public var shadowOffset: SIMD2<Double>
  public var foregroundColor: Color
  public var contentTransitionGeneration: UInt64
  public var travelMode: MatchedGeometryTravelMode
  public var transition: Transition
  public var animation: MotionAnimationSpec

  @inlinable
  public init(
    id: MotionNodeID,
    rect: LayoutRect,
    opacity: Double = 1.0,
    scale: SIMD2<Double> = SIMD2(1.0, 1.0),
    rotation: Double = 0.0,
    offset: SIMD2<Double> = .zero,
    cornerRadii: SIMD4<Double> = .zero,
    blur: Double = 0.0,
    backdropBlur: Double = 0.0,
    fill: Color = .clear,
    borderColor: Color = .clear,
    borderWidth: Double = 0.0,
    shadowColor: Color = .clear,
    shadowSigma: Double = 0.0,
    shadowOffset: SIMD2<Double> = .zero,
    foregroundColor: Color = .clear,
    contentTransitionGeneration: UInt64 = 0,
    travelMode: MatchedGeometryTravelMode = .local,
    transition: Transition = .fade,
    animation: MotionAnimationSpec = .spring(.snappy)
  ) {
    self.id = id
    self.rect = rect
    self.opacity = opacity.isFinite ? min(max(opacity, 0.0), 1.0) : 1.0
    self.scale = SIMD2(
      scale.x.isFinite ? scale.x : 1.0,
      scale.y.isFinite ? scale.y : 1.0
    )
    self.rotation = rotation.isFinite ? rotation : 0.0
    self.offset = SIMD2(
      offset.x.isFinite ? offset.x : 0.0,
      offset.y.isFinite ? offset.y : 0.0
    )
    self.cornerRadii = SIMD4(
      cornerRadii.x.isFinite ? cornerRadii.x : 0.0,
      cornerRadii.y.isFinite ? cornerRadii.y : 0.0,
      cornerRadii.z.isFinite ? cornerRadii.z : 0.0,
      cornerRadii.w.isFinite ? cornerRadii.w : 0.0
    )
    self.blur = (blur.isFinite && blur > 0.0) ? blur : 0.0
    self.backdropBlur = (backdropBlur.isFinite && backdropBlur > 0.0) ? backdropBlur : 0.0
    self.fill = fill
    self.borderColor = borderColor
    self.borderWidth = (borderWidth.isFinite && borderWidth > 0.0) ? borderWidth : 0.0
    self.shadowColor = shadowColor
    self.shadowSigma = (shadowSigma.isFinite && shadowSigma > 0.0) ? shadowSigma : 0.0
    self.shadowOffset = SIMD2(
      shadowOffset.x.isFinite ? shadowOffset.x : 0.0,
      shadowOffset.y.isFinite ? shadowOffset.y : 0.0
    )
    self.foregroundColor = foregroundColor
    self.contentTransitionGeneration = contentTransitionGeneration
    self.travelMode = travelMode
    self.transition = transition
    self.animation = animation
  }

  /// Convenience uniform-corner-radius initializer.
  @inlinable
  public init(
    id: MotionNodeID,
    rect: LayoutRect,
    opacity: Double = 1.0,
    scale: Double = 1.0,
    rotation: Double = 0.0,
    cornerRadius: Double,
    blur: Double = 0.0,
    fill: Color = .clear,
    transition: Transition = .fade,
    layoutCurve: MotionCurve = .spring(.snappy)
  ) {
    self.init(
      id: id,
      rect: rect,
      opacity: opacity,
      scale: SIMD2(scale, scale),
      rotation: rotation,
      cornerRadii: SIMD4(repeating: cornerRadius),
      blur: blur,
      fill: fill,
      transition: transition,
      animation: MotionAnimationSpec(curve: layoutCurve)
    )
  }

  /// Convenience curve-only initializer.
  @inlinable
  public init(
    id: MotionNodeID,
    rect: LayoutRect,
    opacity: Double = 1.0,
    scale: Double = 1.0,
    rotation: Double = 0.0,
    blur: Double = 0.0,
    fill: Color = .clear,
    transition: Transition = .fade,
    layoutCurve: MotionCurve
  ) {
    self.init(
      id: id,
      rect: rect,
      opacity: opacity,
      scale: SIMD2(scale, scale),
      rotation: rotation,
      cornerRadii: .zero,
      blur: blur,
      fill: fill,
      transition: transition,
      animation: MotionAnimationSpec(curve: layoutCurve)
    )
  }

  @inlinable
  public var cornerRadius: Double {
    abs(cornerRadii.x)
  }

  @inlinable
  public var layoutCurve: MotionCurve {
    get { animation.curve }
    set { animation.curve = newValue }
  }
}

/// Resolved per-frame presentation output ready for rendering or motion tracing.
@frozen
public struct PresentedNode: BitwiseCopyable, Sendable, Equatable {
  public var id: MotionNodeID
  public var rect: LayoutRect
  public var opacity: Double
  public var scale: SIMD2<Double>
  public var rotation: Double
  public var offset: SIMD2<Double>
  /// Signed per-corner radii `[tl, tr, br, bl]` (negative selects continuous squircle).
  public var cornerRadii: SIMD4<Double>
  public var blur: Double
  public var backdropBlur: Double
  public var fill: Color
  public var borderColor: Color
  public var borderWidth: Double
  public var shadowColor: Color
  public var shadowSigma: Double
  public var shadowOffset: SIMD2<Double>
  public var foregroundColor: Color
  public var contentTransitionProgress: Double
  public var transitionOffset: SIMD2<Double>
  public var transitionScaleAnchor: SIMD2<Double>
  public var hasTransitionScaleAnchor: Bool
  public var revealEdge: TransitionRevealEdge
  public var revealProgress: Double
  public var revealFeather: Double
  public var isScreenSpaceTraveling: Bool
  public var phase: PresencePhase

  @inlinable
  public init(
    id: MotionNodeID,
    rect: LayoutRect,
    opacity: Double,
    scale: SIMD2<Double> = SIMD2(1.0, 1.0),
    rotation: Double = 0.0,
    offset: SIMD2<Double> = .zero,
    cornerRadii: SIMD4<Double> = .zero,
    blur: Double = 0.0,
    backdropBlur: Double = 0.0,
    fill: Color = .clear,
    borderColor: Color = .clear,
    borderWidth: Double = 0.0,
    shadowColor: Color = .clear,
    shadowSigma: Double = 0.0,
    shadowOffset: SIMD2<Double> = .zero,
    foregroundColor: Color = .clear,
    contentTransitionProgress: Double = 1.0,
    transitionOffset: SIMD2<Double> = .zero,
    transitionScaleAnchor: SIMD2<Double> = SIMD2(0.5, 0.5),
    hasTransitionScaleAnchor: Bool = false,
    revealEdge: TransitionRevealEdge = .none,
    revealProgress: Double = 1.0,
    revealFeather: Double = 0.0,
    isScreenSpaceTraveling: Bool = false,
    phase: PresencePhase
  ) {
    self.id = id
    self.rect = rect
    self.opacity = opacity
    self.scale = scale
    self.rotation = rotation
    self.offset = offset
    self.cornerRadii = cornerRadii
    self.blur = blur
    self.backdropBlur = backdropBlur
    self.fill = fill
    self.borderColor = borderColor
    self.borderWidth = borderWidth
    self.shadowColor = shadowColor
    self.shadowSigma = shadowSigma
    self.shadowOffset = shadowOffset
    self.foregroundColor = foregroundColor
    self.contentTransitionProgress = contentTransitionProgress
    self.transitionOffset = transitionOffset
    self.transitionScaleAnchor = transitionScaleAnchor
    self.hasTransitionScaleAnchor = hasTransitionScaleAnchor
    self.revealEdge = revealEdge
    self.revealProgress = revealProgress
    self.revealFeather = revealFeather
    self.isScreenSpaceTraveling = isScreenSpaceTraveling
    self.phase = phase
  }

  /// Magnitude of the top-left corner radius.
  @inlinable
  public var cornerRadius: Double {
    abs(cornerRadii.x)
  }
}

@usableFromInline
internal struct SceneTrackSlots: BitwiseCopyable, Sendable {
  var x: Int32 = -1
  var y: Int32 = -1
  var right: Int32 = -1
  var bottom: Int32 = -1
  var opacity: Int32 = -1
  var scale: Int32 = -1
  var rotation: Int32 = -1
  var cornerRadius: Int32 = -1
  var blur: Int32 = -1
  var fillR: Int32 = -1
  var fillG: Int32 = -1
  var fillB: Int32 = -1
  var fillA: Int32 = -1
  var presence: Int32 = -1

  static let unallocated = Self()
}

@usableFromInline
internal struct ExtendedTrackSlots: BitwiseCopyable, Sendable {
  var scaleY: Int32 = -1
  var offsetX: Int32 = -1
  var offsetY: Int32 = -1
  var cornerRadiusTR: Int32 = -1
  var cornerRadiusBR: Int32 = -1
  var cornerRadiusBL: Int32 = -1
  var borderR: Int32 = -1
  var borderG: Int32 = -1
  var borderB: Int32 = -1
  var borderA: Int32 = -1
  var borderWidth: Int32 = -1
  var shadowR: Int32 = -1
  var shadowG: Int32 = -1
  var shadowB: Int32 = -1
  var shadowA: Int32 = -1
  var shadowSigma: Int32 = -1
  var shadowOffsetX: Int32 = -1
  var shadowOffsetY: Int32 = -1
  var backdropBlur: Int32 = -1
  var contentTransition: Int32 = -1
  var foregroundR: Int32 = -1
  var foregroundG: Int32 = -1
  var foregroundB: Int32 = -1
  var foregroundA: Int32 = -1

  static let unallocated = Self()
}

@usableFromInline
internal struct SceneNodeRecord: BitwiseCopyable, Sendable {
  var id: MotionNodeID
  var target: SceneTargetNode
  var tracks: SceneTrackSlots
  var phase: PresencePhase
  var alive: UInt8
  var hasCoreTracks: UInt8
  var hasExtendedTracks: UInt8
  var hasLoops: UInt8
  var useExitEndpoint: UInt8
  var cornerSquircleMask: UInt8
  var seenEpoch: UInt64
}

/// Retained motion scene reconciling target node commits against an owned `AnimationStore`.
///
/// Allocates `AnimationStore` tracks lazily (zero tracks for static nodes), handles asymmetric
/// enter/exit transitions, evaluates render-thread `LoopTrack`s, delivers completion events, and
/// preserves exact C¹ continuity across mid-flight retargets and exit revivals.
public struct MotionScene: ~Copyable, Sendable {
  public internal(set) var store: AnimationStore
  public var reducedMotion: Bool
  public var reducedFadeDuration: Double

  internal var records: UniqueArray<SceneNodeRecord>
  internal var freeRecords: UniqueArray<Int32>
  internal var pendingUnmounts: UniqueArray<Int32>
  internal var exitedBuffer: UniqueArray<MotionNodeID>
  internal var slotByID: [MotionNodeID: Int32] = [:]
  internal var extendedTracks: [MotionNodeID: ExtendedTrackSlots] = [:]
  internal var loopTracks: [MotionNodeID: [LoopTrack]] = [:]
  internal var commitEpoch: UInt64 = 0
  internal var liveCount: Int = 0
  internal var activeExitCount: Int = 0

  public init(
    capacity: Int = 64,
    reducedMotion: Bool = false,
    reducedFadeDuration: Double = 0.18
  ) {
    let cap = max(capacity, 8)
    self.store = AnimationStore(capacity: max(cap, 16))
    self.reducedMotion = reducedMotion
    self.reducedFadeDuration = reducedFadeDuration.isFinite ? max(reducedFadeDuration, 0.01) : 0.18
    self.records = UniqueArray(capacity: cap)
    self.freeRecords = UniqueArray(capacity: 16)
    self.pendingUnmounts = UniqueArray(capacity: 16)
    self.exitedBuffer = UniqueArray(capacity: 16)
  }

  /// Number of currently mounted nodes (including `.exiting` nodes still finishing their exit).
  public var mountedCount: Int { liveCount }

  /// Number of currently presented nodes (matches `mountedCount`).
  public var presentedCount: Int { liveCount }

  /// Number of nodes currently in `.exiting` phase.
  public var exitingCount: Int { activeExitCount }

  /// Whether any render-thread `LoopTrack` is actively modulating mounted nodes.
  public var hasActiveLoops: Bool { !loopTracks.isEmpty && !reducedMotion }

  /// Number of completion events awaiting drain.
  public var completionEventCount: Int { store.completionEventCount }

  /// Reconciles committed target nodes at `time`, animating changes lazily, entering new nodes,
  /// reviving interrupted exits, and transitioning removed nodes into `.exiting`.
  public mutating func commit(
    targets: [SceneTargetNode],
    at time: Double,
    animateInsertions: Bool = true,
    exitAnimation: MotionAnimationSpec? = nil,
    completionTokens: [UInt64] = []
  ) {
    guard time.isFinite else { return }
    let preCompletionCount = store.completionEventCount
    commitEpoch &+= 1
    let epoch = commitEpoch

    for target in targets {
      if let rawSlot = slotByID[target.id] {
        updateExisting(slot: Int(rawSlot), target: target, at: time, epoch: epoch)
      } else {
        mountNew(target: target, at: time, animateInsertion: animateInsertions, epoch: epoch)
      }
    }

    scheduleMissingExits(epoch: epoch, at: time, exitAnimation: exitAnimation)
    reconcileSettledPresence()
    finalizeCommitCompletions(tokens: completionTokens, preCount: preCompletionCount)
  }

  /// Incrementally reconciles only `updatedTargets` and explicitly `removedIDs` at `time`,
  /// skipping untouched mounted subtrees in O(updated + removed) time.
  public mutating func commitDelta(
    updatedTargets: [SceneTargetNode],
    removedIDs: [MotionNodeID],
    at time: Double,
    animateInsertions: Bool = true,
    exitAnimation: MotionAnimationSpec? = nil,
    completionTokens: [UInt64] = []
  ) {
    guard time.isFinite else { return }
    let preCompletionCount = store.completionEventCount
    commitEpoch &+= 1
    let epoch = commitEpoch

    for target in updatedTargets {
      if let rawSlot = slotByID[target.id] {
        updateExisting(slot: Int(rawSlot), target: target, at: time, epoch: epoch)
      } else {
        mountNew(target: target, at: time, animateInsertion: animateInsertions, epoch: epoch)
      }
    }

    scheduleRemovedExits(
      removedIDs: removedIDs, epoch: epoch, at: time, exitAnimation: exitAnimation
    )
    reconcileSettledPresence()
    finalizeCommitCompletions(tokens: completionTokens, preCount: preCompletionCount)
  }

  /// Installs or clears render-thread `LoopSpec`s for a mounted node.
  public mutating func setLoops(
    _ specs: [LoopSpec],
    for id: MotionNodeID,
    at time: Double
  ) {
    guard let rawSlot = slotByID[id] else { return }
    let slot = Int(rawSlot)
    guard records[slot].alive != 0 else { return }
    if specs.isEmpty {
      loopTracks.removeValue(forKey: id)
      records[slot].hasLoops = 0
      return
    }
    let existing = loopTracks[id]
    if let existing, existing.count == specs.count {
      var allSame = true
      for i in specs.indices where existing[i].spec != specs[i] {
        allSame = false
        break
      }
      if allSame { return }
    }
    let start = time.isFinite ? time : store.time
    loopTracks[id] = specs.map { LoopTrack(id: id, spec: $0, startTime: start) }
    records[slot].hasLoops = 1
  }

  /// Advances animations to `time`, transitions settled entrances to `.present`, and unmounts
  /// settled exits. Returns `true` while any animation, exit, or active loop remains active.
  @discardableResult
  public mutating func tick(at time: Double) -> Bool {
    guard time.isFinite else {
      return store.activeTrackCount > 0 || activeExitCount > 0 || hasActiveLoops
    }
    _ = store.tick(at: time)
    reconcileSettledPresence()
    return store.activeTrackCount > 0 || activeExitCount > 0 || hasActiveLoops
  }

  /// Current phase of a mounted node, or `nil` if unmounted.
  public func phase(of id: MotionNodeID) -> PresencePhase? {
    guard let slot = slotByID[id] else { return nil }
    return records[Int(slot)].phase
  }

  /// Resolves the presented state of a single mounted node.
  public func presentedNode(id: MotionNodeID) -> PresentedNode? {
    guard let slot = slotByID[id] else { return nil }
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
    guard !exitedBuffer.isEmpty else { return [] }
    var result: [MotionNodeID] = []
    result.reserveCapacity(exitedBuffer.count)
    for i in 0..<exitedBuffer.count {
      result.append(exitedBuffer[i])
    }
    exitedBuffer.removeAll()
    return result
  }

  /// Drains accumulated `MotionCompletionEvent`s since the last call.
  public mutating func drainCompletionEvents() -> [MotionCompletionEvent] {
    store.drainCompletionEvents()
  }
}
