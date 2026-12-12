import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

/// Per-container scroll physics, interaction state machine, scrollbar fade machine, and virtual
/// scroll window tracking owned by `ScrollCoordinator`.
internal struct ScrollContainerEntry: BitwiseCopyable, Sendable {
  var physics: ScrollPhysics
  var interaction = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
  var bar = StateMachineRunner<ScrollBarFadeMachine>(initialState: .init())
  var showsIndicators: Bool
  var isVirtualScroll: Bool
  var virtualBaseOffset: Double
  var lastSyncedVirtualOffset: Double
  var editingHead: LayoutRect?
}

/// `@RenderActor`-owned collaborator managing all mounted scroll containers, spring/momentum
/// physics, gesture state machines, virtual-scroll sync, sticky header pinning, and overlay
/// scrollbars.
@RenderActor
internal final class ScrollCoordinator {
  private static let externalJumpThreshold = 1.0
  private static let scrollableAxisThreshold = 0.5
  private static let positionEpsilon = ScrollInteractionMachine.positionEpsilon
  private static let velocityEpsilon = ScrollInteractionMachine.velocityEpsilon

  internal var containers: [NodeID: ScrollContainerEntry] = [:]

  internal var isEmpty: Bool { containers.isEmpty }

  internal func contains(_ nodeID: NodeID) -> Bool {
    containers[nodeID] != nil
  }

  internal var containerIDs: Dictionary<NodeID, ScrollContainerEntry>.Keys {
    containers.keys
  }

  internal func scrollOffset(for nodeID: NodeID) -> SIMD2<Double>? {
    containers[nodeID]?.physics.offset
  }

  internal func childScrollOffset(for nodeID: NodeID) -> SIMD2<Float> {
    guard let entry = containers[nodeID] else { return .zero }
    return SIMD2(
      Float(entry.physics.offset.x),
      Float(entry.physics.offset.y - entry.virtualBaseOffset)
    )
  }

  internal func scrollBarOverlayState(for nodeID: NodeID) -> ScrollBarOverlayState? {
    containers[nodeID]?.bar.state.overlayState
  }

  internal var hasActiveAnimations: Bool {
    for entry in containers.values {
      let st = entry.interaction.state
      if st.springTarget != nil || entry.bar.state.needsAnimationTick
        || st.needsGestureFrameTick(isPhysicsDragging: entry.physics.isCurrentlyDragging)
        || entry.physics.isAnimating
      {
        return true
      }
    }
    return false
  }

  internal func scrollGeometry(for nodeID: NodeID) -> ScrollGeometry? {
    guard let physics = containers[nodeID]?.physics else { return nil }
    let ox = Self.finiteFloat(physics.offset.x)
    let oy = Self.finiteFloat(physics.offset.y)
    let cw = Self.finiteNonNegativeFloat(physics.contentSize.x)
    let ch = Self.finiteNonNegativeFloat(physics.contentSize.y)
    let vw = Self.finiteNonNegativeFloat(physics.viewportSize.x)
    let vh = Self.finiteNonNegativeFloat(physics.viewportSize.y)
    return ScrollGeometry(
      contentOffset: SIMD2(ox, oy),
      contentSize: SIMD2(cw, ch),
      containerSize: SIMD2(vw, vh),
      visibleRect: LayoutRect(x: ox, y: oy, width: vw, height: vh)
    )
  }

  internal func allScrollGeometries() -> [NodeID: ScrollGeometry] {
    var result: [NodeID: ScrollGeometry] = [:]
    result.reserveCapacity(containers.count)
    for nodeID in containers.keys {
      if let geometry = scrollGeometry(for: nodeID) {
        result[nodeID] = geometry
      }
    }
    return result
  }

  internal func scrollSnapKinematics(
    for nodeID: NodeID
  ) -> (offset: SIMD2<Double>, projectedOffset: SIMD2<Double>, velocity: SIMD2<Double>)? {
    guard let entry = containers[nodeID] else { return nil }
    let projected = entry.interaction.state.springTarget?.target ?? entry.physics.projectedOffset()
    return (entry.physics.offset, projected, entry.physics.velocity)
  }

  internal func reconcile(for id: NodeID, spec: ScrollSpec?) {
    guard let spec else {
      if !containers.isEmpty { containers.removeValue(forKey: id) }
      return
    }
    if var entry = containers[id] {
      let previousContentSize = entry.physics.contentSize
      let resized = entry.physics.viewportSize != spec.viewportSize
      entry.physics.contentSize = spec.contentSize
      entry.physics.viewportSize = spec.viewportSize
      entry.physics.axisLock = spec.axisLock
      entry.physics.alwaysBounce = false
      entry.showsIndicators = spec.scrollShowsIndicators
      if !spec.scrollShowsIndicators { _ = entry.bar.send(.reset) }
      entry.isVirtualScroll = spec.isVirtualScroll
      entry.virtualBaseOffset = spec.virtualScrollBaseOffset
      let isExternalJump =
        abs(spec.virtualScrollBaseOffset - entry.lastSyncedVirtualOffset)
        > Self.externalJumpThreshold
      let isVirtualContentReset =
        spec.isVirtualScroll
        && spec.virtualScrollBaseOffset == 0.0
        && spec.contentSize != previousContentSize
        && (abs(entry.physics.offset.y) > 0.5 || abs(entry.physics.velocity.y) > 0.5
          || entry.physics.isAnimating)
      if isExternalJump || isVirtualContentReset {
        entry.physics.offset.y = spec.virtualScrollBaseOffset
        entry.physics.endDrag(velocity: .zero)
        _ = entry.interaction.send(.reset)
        _ = entry.bar.send(.reset)
        entry.lastSyncedVirtualOffset = spec.virtualScrollBaseOffset
      } else if !entry.physics.isCurrentlyDragging && !entry.physics.isAnimating {
        let bounds = entry.physics.maxOffset
        if entry.physics.offset.x > bounds.x || entry.physics.offset.y > bounds.y {
          entry.physics.offset = SIMD2(
            min(max(entry.physics.offset.x, 0.0), bounds.x),
            min(max(entry.physics.offset.y, 0.0), bounds.y)
          )
          entry.physics.velocity = .zero
        }
      }
      if entry.editingHead != spec.editingHead || resized {
        revealEditingHead(spec.editingHead, in: &entry)
      }
      containers[id] = entry
    } else {
      let physics = ScrollPhysics(
        contentSize: spec.contentSize,
        viewportSize: spec.viewportSize,
        offset: SIMD2(0.0, spec.virtualScrollBaseOffset),
        decay: .normal,
        bounceSpring: .scrollBounce,
        axisLock: spec.axisLock,
        alwaysBounce: false
      )
      var entry = ScrollContainerEntry(
        physics: physics,
        showsIndicators: spec.scrollShowsIndicators,
        isVirtualScroll: spec.isVirtualScroll,
        virtualBaseOffset: spec.virtualScrollBaseOffset,
        lastSyncedVirtualOffset: spec.virtualScrollBaseOffset
      )
      if let head = spec.editingHead { revealEditingHead(head, in: &entry) }
      containers[id] = entry
    }
  }

  /// Only a changed head or viewport reveals the insertion point; manual scrolling survives
  /// unrelated commits, including while a native IME candidate is pinned to a clipped edge.
  private func revealEditingHead(_ head: LayoutRect?, in entry: inout ScrollContainerEntry) {
    entry.editingHead = head
    guard let head else { return }
    let offset = entry.physics.offset
    let top = Double(head.y)
    let minimum = top + Double(head.height) - entry.physics.viewportSize.y
    let next = max(0, min(entry.physics.maxOffset.y, top, max(minimum, offset.y)))
    guard abs(next - offset.y) > 0.001 else { return }
    let snapshot = ScrollInteractionMachine.PhysicsSnapshot(physics: entry.physics)
    _ = applyInteractionEvent(
      .setOffset(target: SIMD2(offset.x, next), animated: false, physics: snapshot),
      entry: &entry, fallbackTimestamp: 0)
  }

  internal func remove(for id: NodeID) {
    containers.removeValue(forKey: id)
  }

  internal func scroll(nodeID: NodeID, delta: SIMD2<Double>, velocity: SIMD2<Double>) {
    guard var entry = containers[nodeID] else { return }
    _ = applyInteractionEvent(
      .immediateScroll(delta: delta, velocity: velocity),
      entry: &entry, fallbackTimestamp: 0.0
    )
    containers[nodeID] = entry
  }

  internal func fling(nodeID: NodeID, velocity: SIMD2<Double>) {
    guard var entry = containers[nodeID] else { return }
    _ = applyInteractionEvent(.fling(velocity: velocity), entry: &entry, fallbackTimestamp: 0.0)
    containers[nodeID] = entry
  }

  internal func setScrollOffset(
    for nodeID: NodeID,
    offset: SIMD2<Float>,
    animated: Bool,
    fallbackTimestamp: Double
  ) -> Bool {
    guard var entry = containers[nodeID] else { return false }
    let target = SIMD2(Double(offset.x), Double(offset.y))
    let snapshot = ScrollInteractionMachine.PhysicsSnapshot(physics: entry.physics)
    _ = applyInteractionEvent(
      .setOffset(target: target, animated: animated, physics: snapshot),
      entry: &entry, fallbackTimestamp: fallbackTimestamp
    )
    containers[nodeID] = entry
    return true
  }

  internal func applyScrollSnap(
    for nodeID: NodeID,
    targetOffset: SIMD2<Float>,
    fallbackTimestamp: Double
  ) -> Bool {
    guard var entry = containers[nodeID] else { return false }
    let target = SIMD2(Double(targetOffset.x), Double(targetOffset.y))
    let snapshot = ScrollInteractionMachine.PhysicsSnapshot(physics: entry.physics)
    _ = applyInteractionEvent(
      .applySnap(target: target, physics: snapshot),
      entry: &entry, fallbackTimestamp: fallbackTimestamp
    )
    containers[nodeID] = entry
    return true
  }

  internal func handleScrollGesture(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    phase: ScrollGesturePhase,
    momentumPhase: ScrollGestureMomentumPhase,
    isPrecise: Bool,
    hasNativePhases: Bool,
    hasAttachedSurface: Bool,
    timestamp: Double,
    fallbackTimestamp: Double
  ) -> Bool {
    guard var entry = containers[nodeID] else { return false }
    let ts = SceneCommit.sanitizeTimestamp(
      timestamp, fallback: max(entry.interaction.state.lastEventTimestamp ?? 0.0, fallbackTimestamp)
    )
    let safeDelta = SIMD2(delta.x.isFinite ? delta.x : 0.0, delta.y.isFinite ? delta.y : 0.0)
    let snapshot = ScrollInteractionMachine.PhysicsSnapshot(physics: entry.physics)
    let changed = applyInteractionEvent(
      .gesture(
        delta: safeDelta, phase: phase, momentumPhase: momentumPhase, isPrecise: isPrecise,
        hasNativePhases: hasNativePhases, hasAttachedSurface: hasAttachedSurface,
        timestamp: ts, physics: snapshot
      ),
      entry: &entry, fallbackTimestamp: fallbackTimestamp
    )
    containers[nodeID] = entry
    return changed
  }
}

extension ScrollCoordinator {
  internal func step(dt: Double, now: Double) -> Int {
    guard !containers.isEmpty else { return 0 }
    var activeCount = 0
    for nodeID in containers.keys {
      guard var entry = containers[nodeID] else { continue }
      let physicsActive = stepContainerPhysics(&entry, dt: dt, now: now)
      if physicsActive { activeCount += 1 }
      if !entry.bar.state.isHidden {
        let isScrollActive = isContainerActive(entry)
        _ = entry.bar.send(.tick(now: now, isScrollActive: isScrollActive))
        if entry.bar.state.needsAnimationTick {
          activeCount += 1
        }
      }
      containers[nodeID] = entry
    }
    return activeCount
  }

  private func stepContainerPhysics(
    _ entry: inout ScrollContainerEntry,
    dt: Double,
    now: Double
  ) -> Bool {
    if let anim = entry.interaction.state.springTarget {
      let animDT = consumeEffectiveDT(&entry, dt: dt, now: now)
      return stepSpringAnimation(&entry, anim: anim, dt: animDT)
    }
    let snapshot = ScrollInteractionMachine.PhysicsSnapshot(physics: entry.physics)
    var waitingForInactivity = false
    let effects = entry.interaction.send(.tickInactivity(now: now, physics: snapshot))
    effects.forEachEffect { effect in
      if case .waitForInactivity = effect {
        waitingForInactivity = true
      } else {
        _ = executeEffect(effect, entry: &entry, fallbackTimestamp: now)
      }
    }
    // A watchdog requests another frame, but a bounds change can also require a bounce now.
    let effectiveDT = consumeEffectiveDT(&entry, dt: dt, now: now)
    let stepped = entry.physics.step(dt: effectiveDT)
    if !stepped && !entry.physics.isAnimating {
      _ = entry.interaction.send(.physicsSettled)
      return waitingForInactivity
    }
    return true
  }

  private func consumeEffectiveDT(
    _ entry: inout ScrollContainerEntry,
    dt: Double,
    now: Double
  ) -> Double {
    guard let endTS = entry.interaction.state.pendingEndTimestamp else { return dt }
    // Reset pendingEndTimestamp via next state or keep clean:
    let clamped = max(0.0, min(dt, now - endTS))
    entry.clearPendingEndTimestamp()
    return clamped
  }

  private func stepSpringAnimation(
    _ entry: inout ScrollContainerEntry,
    anim: ScrollSpringTarget,
    dt: Double
  ) -> Bool {
    let bounds = entry.physics.maxOffset
    let target = SIMD2(
      min(max(anim.target.x, 0.0), bounds.x),
      min(max(anim.target.y, 0.0), bounds.y)
    )
    let safeOffset = SIMD2(
      entry.physics.offset.x.isFinite ? entry.physics.offset.x : 0.0,
      entry.physics.offset.y.isFinite ? entry.physics.offset.y : 0.0
    )
    let safeVel = SIMD2(
      entry.physics.velocity.x.isFinite ? entry.physics.velocity.x : 0.0,
      entry.physics.velocity.y.isFinite ? entry.physics.velocity.y : 0.0
    )
    guard dt.isFinite && dt > 0.0 else { return true }
    let sx = anim.spring.sample(
      from: safeOffset.x, to: target.x, initialVelocity: safeVel.x, elapsed: dt
    )
    let sy = anim.spring.sample(
      from: safeOffset.y, to: target.y, initialVelocity: safeVel.y, elapsed: dt
    )
    let settledX =
      abs(sx.value - target.x) <= Self.positionEpsilon && abs(sx.velocity) <= Self.velocityEpsilon
    let settledY =
      abs(sy.value - target.y) <= Self.positionEpsilon && abs(sy.velocity) <= Self.velocityEpsilon
    entry.physics.offset = SIMD2(settledX ? target.x : sx.value, settledY ? target.y : sy.value)
    entry.physics.velocity = SIMD2(settledX ? 0.0 : sx.velocity, settledY ? 0.0 : sy.velocity)
    if settledX && settledY {
      _ = entry.interaction.send(.springSettled)
      return false
    }
    return true
  }

  private func applyInteractionEvent(
    _ event: ScrollInteractionMachine.Event,
    entry: inout ScrollContainerEntry,
    fallbackTimestamp: Double
  ) -> Bool {
    var changed = false
    let effects = entry.interaction.send(event)
    effects.forEachEffect { effect in
      if executeEffect(effect, entry: &entry, fallbackTimestamp: fallbackTimestamp) {
        changed = true
      }
    }
    return changed
  }

  private func executeEffect(
    _ effect: ScrollInteractionMachine.Effect,
    entry: inout ScrollContainerEntry,
    fallbackTimestamp: Double
  ) -> Bool {
    switch effect {
    case .beginDrag:
      entry.physics.beginDrag()
      return false
    case .drag(let delta):
      entry.physics.drag(by: delta)
      return false
    case .discreteStep(let delta):
      entry.physics.beginDrag()
      entry.physics.drag(by: delta)
      entry.physics.endDrag(velocity: .zero)
      return false
    case .endDrag(let velocity):
      entry.physics.endDrag(velocity: velocity)
      return false
    case .fling(let velocity):
      entry.physics.fling(velocity: velocity)
      return false
    case .setOffset(let offset, let clearVelocity):
      entry.physics.offset = offset
      if clearVelocity { entry.physics.velocity = .zero }
      return false
    case .markScrollBarActive(let timestamp):
      return markScrollBarActive(&entry, at: timestamp, fallback: fallbackTimestamp)
    case .notifyScrollBarSettled(let timestamp):
      return notifyScrollBarSettled(&entry, at: timestamp)
    case .markChanged:
      return true
    case .waitForInactivity:
      return false
    }
  }

  internal func isContainerActive(_ entry: ScrollContainerEntry) -> Bool {
    let st = entry.interaction.state
    return st.springTarget != nil
      || entry.physics.isCurrentlyDragging
      || entry.physics.isAnimating
      || st.isOSMomentumActive
      || (st.isGestureActive && st.hasNativePhases)
  }

  private static func finiteFloat(_ value: Double) -> Float {
    let narrowed = Float(value)
    return narrowed.isFinite ? narrowed : 0.0
  }

  private static func finiteNonNegativeFloat(_ value: Double) -> Float {
    let narrowed = Float(value)
    return narrowed.isFinite ? max(narrowed, 0.0) : 0.0
  }
}

extension ScrollContainerEntry {
  internal mutating func clearPendingEndTimestamp() {
    _ = interaction.send(.clearPendingEndTimestamp)
  }
}
