package import SerenaCore
private import SerenaMotion
private import SerenaRender

extension ScrollContainerEntry {
  /// The interaction machine owns the gesture. Physics also covers the time between a
  /// platform momentum handoff and the end of a rubber-band bounce.
  internal var phase: ScrollPhase {
    switch interaction.state.phase {
    case .mayBegin: .tracking
    case .dragging: .interacting
    case .springAnimation: .animating
    case .osMomentum: .decelerating
    case .inertial, .suppressingOSMomentum, .idle: physics.isAnimating ? .decelerating : .idle
    }
  }

  internal var childOffset: SIMD2<Float> {
    let x = Float(physics.offset.x) - contentOrigin.x
    let y = Float(physics.offset.y - virtualBaseOffset) - contentOrigin.y
    return SIMD2(x.isFinite ? x : 0, y.isFinite ? y : 0)
  }

  internal func geometryDiffers(from other: Self) -> Bool {
    physics.offset != other.physics.offset || physics.viewportSize != other.physics.viewportSize
      || physics.contentSize != other.physics.contentSize || childOffset != other.childOffset
  }
}

extension ScrollCoordinator {
  internal func store(_ entry: ScrollContainerEntry, for id: NodeID) {
    if entry.observesGeometry || entry.phaseObserver != nil {
      let prior = containers[id]
      if entry.observesGeometry && (prior.map { entry.geometryDiffers(from: $0) } ?? true) {
        geometryChanged = true
      }
      if let observer = entry.phaseObserver, let prior, prior.phaseObserver == observer,
        prior.phase != entry.phase
      {
        phaseChanges.append((id, observer, prior.phase, entry.phase))
      }
    }
    containers[id] = entry
  }

  internal func drainScrollPhaseChanges(
    keepGeometryPending: Bool
  ) -> [(nodeID: NodeID, from: ScrollPhase, to: ScrollPhase)] {
    if !keepGeometryPending { geometryChanged = false }
    guard !phaseChanges.isEmpty else { return [] }
    var result: [(NodeID, ScrollPhase, ScrollPhase)] = []
    result.reserveCapacity(phaseChanges.count)
    for i in 0..<phaseChanges.count {
      let event = phaseChanges[i]
      guard containers[event.nodeID]?.phaseObserver == event.observer else { continue }
      result.append((event.nodeID, event.from, event.to))
    }
    phaseChanges.removeAll()
    return result
  }
}

extension RenderPipeline {
  package var hasPendingScrollUpdates: Bool {
    scroll.geometryChanged || !scroll.phaseChanges.isEmpty
  }

  /// Phase transitions can be consumed during input. A stationary pointer still needs a
  /// new pick when the render actor has published the corresponding presentation geometry.
  package func drainScrollPhaseChanges(
    keepGeometryPending: Bool = false
  ) -> [(nodeID: NodeID, from: ScrollPhase, to: ScrollPhase)] {
    scroll.drainScrollPhaseChanges(keepGeometryPending: keepGeometryPending)
  }

  /// Child displacement subtracted at paint time, including virtual bases and content alignment.
  package func childScrollOffsets() -> [NodeID: SIMD2<Float>] {
    scroll.containers.mapValues(\.childOffset)
  }

  package func setScrollIndicatorHover(for id: NodeID, hovered: Bool) {
    guard var entry = scroll.containers[id], entry.indicatorHovered != hovered else { return }
    entry.indicatorHovered = hovered
    scroll.containers[id] = entry
    backend.invalidateDamage()
  }
}
