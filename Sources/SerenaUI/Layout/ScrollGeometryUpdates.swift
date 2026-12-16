import SerenaCore
import SerenaLayout
import SerenaRuntime

/// A layout frame already includes the virtual window's base translation. Subtract only the
/// residual translation that the renderer applies to children of each scroll ancestor.
internal struct GeometryTransform {
  var offset: SIMD2<Float> = .zero
  var ancestors: [NodeID] = []

  func apply(to rect: LayoutRect, offsets: [NodeID: SIMD2<Float>]) -> LayoutRect {
    var translation = offset
    for id in ancestors { translation -= offsets[id] ?? .zero }
    return LayoutRect(
      x: rect.x + translation.x, y: rect.y + translation.y,
      width: rect.width, height: rect.height
    )
  }
}

extension GeometryPreferenceStore {
  internal func indexTransforms(in root: LoweredNode, reorderItems: [NodeID: [NodeID]] = [:]) {
    transforms.removeAll(keepingCapacity: true)
    hasScrollAncestors = false
    guard
      !orderedGeometryObservers.isEmpty || !geometryReaderReportsByNodeID.isEmpty
        || !reorderItems.isEmpty
    else {
      childOffsets.removeAll(keepingCapacity: true)
      return
    }
    var targets = Set(geometryReaderReportsByNodeID.keys)
    for ids in reorderItems.values { targets.formUnion(ids) }
    for report in geometryReaderReportsByNodeID.values {
      for space in report.coordinateSpaces { targets.insert(space.nodeID) }
    }
    for entry in orderedGeometryObservers {
      targets.insert(entry.nodeID)
      for observer in entry.observers {
        for space in observer.coordinateSpaces { targets.insert(space.nodeID) }
      }
    }
    var stack = [(root, GeometryTransform())]
    while let (node, transform) = stack.popLast() {
      var next = transform
      next.offset += node.descriptor.visual.offset
      if targets.contains(node.descriptor.id) {
        transforms[node.descriptor.id] = next
        if !next.ancestors.isEmpty { hasScrollAncestors = true }
      }
      if node.descriptor.scrollEnabled { next.ancestors.append(node.descriptor.id) }
      for child in node.children { stack.append((child, next)) }
    }
  }

  internal func visualRect(_ id: NodeID, session: AppSession) -> LayoutRect? {
    guard let rect = session.lastLayoutRect(for: id) else { return nil }
    return transforms[id]?.apply(to: rect, offsets: childOffsets) ?? rect
  }
}

extension SerenaAppHost {
  internal func syncIndicatorHover() async {
    let bucket = subtreeCache.scrollHost
    guard !bucket.styledContainers.isEmpty || !bucket.hoveredContainers.isEmpty else { return }
    var next: Set<NodeID> = []
    if let point = pointerArena.lastPointerPosition {
      for hit in pointerArena.lastHoverHits where bucket.styledContainers.contains(hit.nodeID) {
        if await session.pipeline.isOverIndicator(hit, at: point) { next.insert(hit.nodeID) }
      }
    }
    let changed = bucket.hoveredContainers.symmetricDifference(next)
    guard !changed.isEmpty else { return }
    bucket.hoveredContainers = next
    for id in changed {
      await session.pipeline.setScrollIndicatorHover(for: id, hovered: next.contains(id))
    }
    needsPresent = true
  }

  /// One drain preserves transitions that happen between two displayed frames. The same
  /// path handles headless input and the desktop render worker's final settling tick.
  internal func deliverScrollUpdates(
    afterCommit: Bool = false, presented: Bool = false
  ) async {
    let observesHover = tables.hasHoverHandlers && pointerArena.lastPointerPosition != nil
    let pipeline = session.pipeline
    guard
      let updates = await pipeline.takeScrollUpdates(
        keepGeometryPending: observesHover && !presented
      )
    else { return }
    let relaidOut = presented && pointerArena.lastPresentedCommit != session.commitCount
    if relaidOut {
      pointerArena.lastPresentedCommit = session.commitCount
      if observesHover { await refreshStationaryHover() }
    }
    let checkSelection = presented && !lifecycle.selectionObservers.isEmpty
    let newCommit = lifecycle.selectionCommit != session.commitCount
    if checkSelection && newCommit { await reportTextSelection() }
    let bucket = subtreeCache.scrollHost
    if !afterCommit || (bucket.scrollRegistrations.isEmpty && !geometry.hasScrollAncestors) {
      guard updates.changed else { return }
    }
    if observesHover && presented && !relaidOut { await refreshStationaryHover() }
    if checkSelection && !newCommit { await reportTextSelection() }
    for event in updates.phases {
      bucket.scrollRegistrations[event.nodeID]?.phaseChange?(event.from, event.to)
    }
    if geometry.hasScrollAncestors {
      geometry.childOffsets = await pipeline.childScrollOffsets()
      geometry.reconcileGeometry(
        liveNodeIDs: tables.cachedLiveNodeIDs, session: session, subtreeCache: subtreeCache
      )
    }
    for (id, registration) in bucket.scrollRegistrations where !registration.observers.isEmpty {
      guard let snapshot = await session.scrollGeometry(for: id) else { continue }
      ScrollRuntimeCoordinator.evaluateObservers(in: bucket, for: id, geometry: snapshot)
    }
  }
}
