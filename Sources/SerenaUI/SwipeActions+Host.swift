private import SerenaA11y
private import SerenaCore
internal import SerenaHost
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - SerenaAppHost Swipe Scroll & Pointer Routing

extension SerenaAppHost {
  internal func handleSwipeScrollIfNeeded(_ scroll: ScrollEvent) async -> Bool {
    guard scroll.delta.x.isFinite && scroll.delta.y.isFinite && scroll.position.x.isFinite else {
      return false
    }
    if let captured = activeSwipeScrollNodeID {
      let clearCapture =
        scroll.phase == .ended || scroll.phase == .cancelled
        || (scroll.phase == .momentum
          && (scroll.momentumPhase == .ended || scroll.momentumPhase == .cancelled))
      if clearCapture {
        activeSwipeScrollNodeID = nil
      }
      if isEffectivelyInteractive(SemanticNodeID(captured.rawValue)),
        let record = actionsByNodeID[captured], !record.disabled,
        let handler = record.onScrollSwipe
      {
        let rect = session.lastLayoutRect(for: captured) ?? .zero
        return handler(scroll, rect)
      }
      activeSwipeScrollNodeID = nil
      return false
    }
    guard scroll.phase != .momentum, abs(scroll.delta.x) > abs(scroll.delta.y) else {
      return false
    }
    let result = await session.pipeline.pick(at: scroll.position)
    for hit in effectiveHits(from: result.hits) {
      guard let record = actionsByNodeID[hit.nodeID], !record.disabled,
        let handler = record.onScrollSwipe
      else { continue }
      if handler(scroll, hit.rect) {
        if let pendingVertical = activeScrollGestureNodeID {
          activeScrollGestureNodeID = nil
          await cancelCapturedScrollGesture(nodeID: pendingVertical, at: lastTimestamp)
        }
        if scroll.phase == .began || scroll.phase == .mayBegin || scroll.phase == .changed {
          activeSwipeScrollNodeID = hit.nodeID
        }
        return true
      }
    }
    return false
  }

  internal func handleSwipePointerDown(_ pointer: PointerEvent, hits: [PickHit]) {
    cancelActiveSwipePointers()
    guard (pointer.button ?? .primary) == .primary, pointer.position.x.isFinite else {
      return
    }
    for hit in hits {
      guard let record = actionsByNodeID[hit.nodeID], !record.disabled,
        let handler = record.onSwipePointer
      else { continue }
      _ = handler(pointer, hit.rect)
      activeSwipePointerCandidates.append(hit.nodeID)
    }
  }

  internal func handleSwipePointerMove(_ pointer: PointerEvent, hits: [PickHit]) -> Bool {
    if let btn = pointer.button, btn != .primary { return false }
    guard pointer.position.x.isFinite else { return false }
    if let owner = activeSwipePointerOwnerID {
      guard let record = actionsByNodeID[owner], !record.disabled,
        let handler = record.onSwipePointer
      else {
        activeSwipePointerOwnerID = nil
        return false
      }
      let rect =
        hits.first(where: { $0.nodeID == owner })?.rect
        ?? session.lastLayoutRect(for: owner)
        ?? .zero
      _ = handler(pointer, rect)
      return true
    }
    guard !activeSwipePointerCandidates.isEmpty else { return false }
    for candidate in activeSwipePointerCandidates {
      guard let record = actionsByNodeID[candidate], !record.disabled,
        let handler = record.onSwipePointer
      else { continue }
      let rect =
        hits.first(where: { $0.nodeID == candidate })?.rect
        ?? session.lastLayoutRect(for: candidate)
        ?? .zero
      if handler(pointer, rect) {
        activeSwipePointerOwnerID = candidate
        cancelUnownedSwipeCandidates(keeping: candidate)
        activePointerCaptureNodeID = nil
        _ = DragMachine.step(state: &dragState, sequence: &dragSequence, event: .cancel)
        return true
      }
    }
    return false
  }

  internal func handleSwipePointerEnd(_ pointer: PointerEvent, hits: [PickHit]) -> Bool {
    if pointer.phase == .up, let btn = pointer.button, btn != .primary {
      return false
    }
    let owner = activeSwipePointerOwnerID
    let candidates = activeSwipePointerCandidates
    activeSwipePointerOwnerID = nil
    activeSwipePointerCandidates.removeAll(keepingCapacity: true)
    if let owner, let record = actionsByNodeID[owner], !record.disabled,
      let handler = record.onSwipePointer
    {
      let rect =
        hits.first(where: { $0.nodeID == owner })?.rect
        ?? session.lastLayoutRect(for: owner)
        ?? .zero
      _ = handler(pointer, rect)
      return true
    }
    let cancelEvent = PointerEvent(
      position: pointer.position, button: .primary, phase: .cancelled, timestamp: pointer.timestamp
    )
    for id in candidates {
      guard let record = actionsByNodeID[id], !record.disabled,
        let handler = record.onSwipePointer
      else { continue }
      let rect = session.lastLayoutRect(for: id) ?? .zero
      _ = handler(cancelEvent, rect)
    }
    return false
  }

  internal func cancelActiveSwipePointers() {
    let owner = activeSwipePointerOwnerID
    let candidates = activeSwipePointerCandidates
    activeSwipePointerOwnerID = nil
    activeSwipePointerCandidates.removeAll(keepingCapacity: true)
    let cancelEvent = PointerEvent(
      position: .zero, button: .primary, phase: .cancelled, timestamp: lastTimestamp
    )
    if let owner, let handler = actionsByNodeID[owner]?.onSwipePointer {
      _ = handler(cancelEvent, session.lastLayoutRect(for: owner) ?? .zero)
    }
    for id in candidates where id != owner {
      if let handler = actionsByNodeID[id]?.onSwipePointer {
        _ = handler(cancelEvent, session.lastLayoutRect(for: id) ?? .zero)
      }
    }
  }

  private func cancelUnownedSwipeCandidates(keeping owner: NodeID) {
    let cancelEvent = PointerEvent(
      position: .zero, button: .primary, phase: .cancelled, timestamp: lastTimestamp
    )
    for id in activeSwipePointerCandidates where id != owner {
      if let handler = actionsByNodeID[id]?.onSwipePointer {
        _ = handler(cancelEvent, session.lastLayoutRect(for: id) ?? .zero)
      }
    }
    activeSwipePointerCandidates.removeAll(keepingCapacity: true)
  }
}
