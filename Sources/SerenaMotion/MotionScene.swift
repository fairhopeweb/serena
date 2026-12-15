package import SerenaCore
package import SerenaLayout

/// Presence lifecycle phase of a mounted node in `MotionScene`.
@frozen
package enum PresencePhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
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
package struct SceneTargetNode: BitwiseCopyable, Sendable, Equatable {
  package var id: MotionNodeID
  package var rect: LayoutRect
  package var opacity: Double
  package var scale: SIMD2<Double>
  package var rotation: Double
  package var offset: SIMD2<Double>
  /// Per-corner radii `[tl, tr, br, bl]` (negative selects continuous squircle).
  package var cornerRadii: SIMD4<Double>
  package var blur: Double
  package var backdropBlur: Double
  package var fill: Color
  package var borderColor: Color
  package var borderWidth: Double
  package var shadowColor: Color
  package var shadowSigma: Double
  package var shadowOffset: SIMD2<Double>
  package var foregroundColor: Color
  package var contentTransitionGeneration: UInt64
  package var isShapeTransition: Bool
  package var travelMode: MatchedGeometryTravelMode
  package var transition: Transition
  package var animation: MotionAnimationSpec

  @inlinable
  package init(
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
    isShapeTransition: Bool = false,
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
    self.isShapeTransition = isShapeTransition
    self.travelMode = travelMode
    self.transition = transition
    self.animation = animation
  }

  /// Convenience uniform-corner-radius initializer.
  @inlinable
  package init(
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
  package init(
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
  package var cornerRadius: Double {
    abs(cornerRadii.x)
  }

  @inlinable
  package var layoutCurve: MotionCurve {
    get { animation.curve }
    set { animation.curve = newValue }
  }
}

/// Resolved per-frame presentation output ready for rendering or motion tracing.
@frozen
package struct PresentedNode: BitwiseCopyable, Sendable, Equatable {
  package var lineDashPhase: Double = 0
  package var id: MotionNodeID
  package var rect: LayoutRect
  package var opacity: Double
  package var scale: SIMD2<Double>
  package var rotation: Double
  package var offset: SIMD2<Double>
  /// Signed per-corner radii `[tl, tr, br, bl]` (negative selects continuous squircle).
  package var cornerRadii: SIMD4<Double>
  package var blur: Double
  package var backdropBlur: Double
  package var fill: Color
  package var borderColor: Color
  package var borderWidth: Double
  package var shadowColor: Color
  package var shadowSigma: Double
  package var shadowOffset: SIMD2<Double>
  package var foregroundColor: Color
  package var contentTransitionProgress: Double
  package var transitionOffset: SIMD2<Double>
  package var transitionScaleAnchor: SIMD2<Double>
  package var hasTransitionScaleAnchor: Bool
  package var revealEdge: TransitionRevealEdge
  package var revealProgress: Double
  package var revealFeather: Double
  package var isScreenSpaceTraveling: Bool
  package var phase: PresencePhase

  @inlinable
  package init(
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
  package var cornerRadius: Double {
    abs(cornerRadii.x)
  }
}

@usableFromInline
internal struct SceneTrackSlots: BitwiseCopyable, Sendable {
  var rect: SIMD4<Int32> = SIMD4(repeating: -1)
  var fill: SIMD4<Int32> = SIMD4(repeating: -1)
  var scalars: InlineArray<5, Int32> = InlineArray(repeating: -1)
  var presence: Int32 = -1

  @inline(__always)
  subscript(_ lane: CoreScalarLane) -> Int32 {
    get { scalars[lane.rawValue] }
    set { scalars[lane.rawValue] = newValue }
  }

  static let unallocated = Self()
}

@usableFromInline
internal struct ExtendedTrackSlots: BitwiseCopyable, Sendable {
  var scalars: InlineArray<11, Int32> = InlineArray(repeating: -1)
  var colors: InlineArray<3, SIMD4<Int32>> = InlineArray(repeating: SIMD4(repeating: -1))
  var contentTransition: Int32 = -1

  @inline(__always)
  subscript(_ lane: ExtendedScalarLane) -> Int32 {
    get { scalars[lane.rawValue] }
    set { scalars[lane.rawValue] = newValue }
  }

  @inline(__always)
  subscript(_ lane: ExtendedColorLane) -> SIMD4<Int32> {
    get { colors[lane.rawValue] }
    set { colors[lane.rawValue] = newValue }
  }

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
package struct MotionScene: ~Copyable, Sendable {
  package internal(set) var store: AnimationStore
  package var reducedMotion: Bool {
    didSet {
      if reducedMotion && !oldValue {
        store.settleActiveTracks()
        reconcileSettledPresence()
      }
    }
  }
  package var reducedFadeDuration: Double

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

  package init(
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
  package var mountedCount: Int { liveCount }

  /// Number of currently presented nodes (matches `mountedCount`).
  package var presentedCount: Int { liveCount }

  /// Number of nodes currently in `.exiting` phase.
  package var exitingCount: Int { activeExitCount }

  /// Whether any render-thread `LoopTrack` is actively modulating mounted nodes.
  package var hasActiveLoops: Bool { !loopTracks.isEmpty && !reducedMotion }

  /// Number of completion events awaiting drain.
  package var completionEventCount: Int { store.completionEventCount }

  /// Reconciles committed target nodes at `time`, animating changes lazily, entering new nodes,
  /// reviving interrupted exits, and transitioning removed nodes into `.exiting`.
  package mutating func commit(
    targets: [SceneTargetNode],
    at time: Double,
    animateInsertions: Bool = true,
    exitAnimation: MotionAnimationSpec? = nil,
    completionTokens: [UInt64] = []
  ) {
    guard time.isFinite else { return }
    store.beginCommit(tokens: completionTokens)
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
    store.endCommit(tokens: completionTokens)
  }

  /// Incrementally reconciles only `updatedTargets` and explicitly `removedIDs` at `time`,
  /// skipping untouched mounted subtrees in O(updated + removed) time.
  package mutating func commitDelta(
    updatedTargets: [SceneTargetNode],
    removedIDs: [MotionNodeID],
    at time: Double,
    animateInsertions: Bool = true,
    exitAnimation: MotionAnimationSpec? = nil,
    completionTokens: [UInt64] = []
  ) {
    guard time.isFinite else { return }
    store.beginCommit(tokens: completionTokens)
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
    store.endCommit(tokens: completionTokens)
  }

  /// Installs or clears render-thread `LoopSpec`s for a mounted node.
  package mutating func setLoops(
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
  package mutating func tick(at time: Double) -> Bool {
    guard time.isFinite else {
      return store.activeTrackCount > 0 || activeExitCount > 0 || hasActiveLoops
    }
    _ = store.tick(at: time)
    reconcileSettledPresence()
    return store.activeTrackCount > 0 || activeExitCount > 0 || hasActiveLoops
  }

  /// Current phase of a mounted node, or `nil` if unmounted.
  package func phase(of id: MotionNodeID) -> PresencePhase? {
    guard let slot = slotByID[id] else { return nil }
    return records[Int(slot)].phase
  }

  /// Resolves the presented state of a single mounted node.
  package func presentedNode(id: MotionNodeID) -> PresentedNode? {
    guard let slot = slotByID[id] else { return nil }
    return resolvePresented(slot: Int(slot))
  }

  /// Zero-allocation visitor iterating every mounted `PresentedNode`.
  package func forEachPresentedNode(_ body: (PresentedNode) -> Void) {
    var i = 0
    while i < records.count {
      if records[i].alive != 0 {
        body(resolvePresented(slot: i))
      }
      i &+= 1
    }
  }

  /// Resolves all mounted nodes (including `.entering` and still-mounted `.exiting` nodes).
  package func presentedNodes() -> [PresentedNode] {
    var result: [PresentedNode] = []
    result.reserveCapacity(liveCount)
    forEachPresentedNode { node in
      result.append(node)
    }
    return result
  }

  /// Drains node IDs that finished exiting and were unmounted since the last call.
  package mutating func drainExitedNodes() -> [MotionNodeID] {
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
  package mutating func drainCompletionEvents() -> [MotionCompletionEvent] {
    store.drainCompletionEvents()
  }
}
