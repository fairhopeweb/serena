internal import SerenaCore
internal import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime

/// Keeps the handlers that actually entered so removal still emits an end transition.
@AppActor
internal struct ContinuousHoverState {
  private struct Listener {
    let handler: InputHandlers.Hover
    let point: SIMD2<Float>
  }

  private var active: [NodeID: [Listener]] = [:]

  mutating func update(
    point: SIMD2<Float>, hits: [PickHit], actions: [NodeID: ActionRecord],
    spaces: [CoordinateSpace: NodeID], presented: [HitEntry], stationary: Bool
  ) {
    var next: [NodeID: [Listener]] = [:]
    for hit in hits {
      guard let action = actions[hit.nodeID], !action.disabled, next[hit.nodeID] == nil,
        let handlers = action.interactionExtras?.inputHandlers.hover, !handlers.isEmpty
      else { continue }
      next[hit.nodeID] = handlers.map { handler in
        var location = point
        switch handler.space.backing {
        case .global: break
        case .local:
          location = Self.local(point, rect: hit.rect, transform: hit.transform)
        case .named:
          if let id = spaces[handler.space],
            let entry = presented.first(where: { $0.nodeID == id })
          {
            location = Self.local(point, rect: entry.rect, transform: entry.transform)
          }
        }
        return Listener(handler: handler, point: location)
      }
    }
    for (id, listeners) in active where next[id] == nil {
      for listener in listeners { listener.handler.perform(.ended) }
    }
    for (id, listeners) in next {
      for (index, listener) in listeners.enumerated() {
        if stationary, let previous = active[id], previous.indices.contains(index),
          previous[index].point == listener.point,
          previous[index].handler.space == listener.handler.space
        {
          continue
        }
        listener.handler.perform(.active(listener.point))
      }
    }
    active = next
  }

  mutating func clear() {
    for listeners in active.values {
      for listener in listeners { listener.handler.perform(.ended) }
    }
    active.removeAll(keepingCapacity: true)
  }

  mutating func prune(actions: [NodeID: ActionRecord]) {
    for (id, listeners) in active {
      guard actions[id]?.inputHandlers.hasHover != true || actions[id]?.disabled == true else {
        continue
      }
      active.removeValue(forKey: id)
      for listener in listeners { listener.handler.perform(.ended) }
    }
  }

  private static func local(
    _ point: SIMD2<Float>, rect: LayoutRect, transform: HitTransform
  ) -> SIMD2<Float> {
    (transform.inverse?.apply(to: point) ?? point) - SIMD2(rect.x, rect.y)
  }
}

extension SerenaAppHost {
  /// Re-pick the committed presentation without synthesizing a pointer move or drag.
  internal func refreshHoverAfterScroll() async {
    guard tables.hasHoverHandlers, let point = pointerArena.lastPointerPosition else { return }
    let (result, presented) = await session.pipeline.pickPointer(
      at: point, lastPosition: point,
      includePresentation: !pointerArena.gestureHost.coordinateSpaceNodeIDs.isEmpty
    )
    guard pointerArena.lastPointerPosition == point else { return }
    pointerArena.updateHoverState(
      for: .moved, hits: effectiveHits(from: result.hits), actions: tables.actionsByNodeID,
      presented: presented, stationary: true
    )
  }
}

extension PointerArena {
  // MARK: - Hover Tracking

  internal func updateHoverState(
    for phase: PointerPhase,
    hits: [PickHit],
    actions: [NodeID: ActionRecord],
    presented: [HitEntry] = [],
    stationary: Bool = false
  ) {
    if phase == .exited || phase == .cancelled {
      clearHoverState(actions: actions)
      return
    }
    if let point = lastPointerPosition {
      continuousHover.update(
        point: point, hits: hits, actions: actions,
        spaces: gestureHost.coordinateSpaceNodeIDs, presented: presented, stationary: stationary
      )
    }
    lastHoverHits = hits
    lastHoverHitNodeIDs = hits.map(\.nodeID)
    let nextHovered = Set(
      hits.map(\.nodeID).filter { id in
        actions[id]?.onHover != nil && actions[id]?.disabled != true
      }
    )
    for exited in hoveredNodeIDs where !nextHovered.contains(exited) {
      actions[exited]?.onHover?(false)
    }
    for entered in nextHovered where !hoveredNodeIDs.contains(entered) {
      actions[entered]?.onHover?(true)
    }
    hoveredNodeIDs = nextHovered
  }

  internal func clearHoverState(actions: [NodeID: ActionRecord]) {
    continuousHover.clear()
    for exited in hoveredNodeIDs {
      actions[exited]?.onHover?(false)
    }
    hoveredNodeIDs.removeAll(keepingCapacity: true)
    lastHoverHitNodeIDs.removeAll(keepingCapacity: true)
    lastHoverHits.removeAll(keepingCapacity: true)
    lastPointerPosition = nil
  }
}
