internal import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - NativeSurfaceHostState Placement, Scroll Clipping, & Occlusion Engine

extension NativeSurfaceHostState {
  internal func teardown(subtreeCache: SubtreeCacheStore) {
    let reconciler = subtreeCache.nativeSurfaceReconciler
    subtreeCache.viewStateStore.pruneUnvisited(keeping: []) { entry in
      NativeSurfaceLifecycleHelpers.dismantlePrunedEntryIfNeeded(entry, reconciler: reconciler)
    }
    subtreeCache.nativeSurfaceSnapshots.removeAll(keepingCapacity: false)
    mountedSurfaces.removeAll(keepingCapacity: false)
    placements.removeAll(keepingCapacity: false)
    clearTracking(keepingCapacity: false)
    reconciler?.destroyAll()
  }

  internal func reconcileAfterCommit(
    rootNode: LoweredNode,
    overlays: [PresentationOverlayEntry],
    viewportSize: SIMD2<Float>,
    scale: Float,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) {
    guard !mountedSurfaces.isEmpty || !placements.isEmpty else { return }
    if mountedSurfaces.isEmpty {
      clearAllTracking(subtreeCache: subtreeCache)
      return
    }
    lastLoweredRoot = rootNode
    lastPresentationOverlays = overlays
    recomputePlacements(
      rootNode: rootNode,
      overlays: overlays,
      viewportSize: viewportSize,
      scale: scale,
      session: session,
      subtreeCache: subtreeCache
    )
    for entry in mountedSurfaces { entry.onPollEvents?() }
  }

  internal func finalizeAfterCommit(
    viewportSize: SIMD2<Float>,
    scale: Float,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    notifyWake: () -> Void,
    runFollowUpCommit: () async -> Void
  ) async {
    if !activeScrollAncestorIDs.isEmpty {
      await refreshScrollPlacementsIfNeeded(
        viewportSize: viewportSize,
        scale: scale,
        session: session,
        subtreeCache: subtreeCache,
        notifyWake: notifyWake
      )
    }
    await capturePendingOcclusionSnapshots(subtreeCache: subtreeCache)
    guard pendingSnapshotCommit else { return }
    pendingSnapshotCommit = false
    await runFollowUpCommit()
    if !activeScrollAncestorIDs.isEmpty {
      await refreshScrollPlacementsIfNeeded(
        viewportSize: viewportSize,
        scale: scale,
        session: session,
        subtreeCache: subtreeCache,
        notifyWake: notifyWake
      )
    }
  }

  internal func refreshScrollPlacementsIfNeeded(
    viewportSize: SIMD2<Float>,
    scale: Float,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    notifyWake: () -> Void
  ) async {
    guard !activeScrollAncestorIDs.isEmpty, let rootNode = lastLoweredRoot else { return }
    var changed = false
    let commit = session.commitCount
    let offsets = await session.pipeline.childScrollOffsets()
    guard commit == session.commitCount else { return }
    for scrollID in activeScrollAncestorIDs {
      let next = offsets[scrollID] ?? .zero
      if cachedScrollOffsetsByNodeID[scrollID] != next {
        cachedScrollOffsetsByNodeID[scrollID] = next
        changed = true
      }
    }
    if changed {
      let hadChildren = placements.contains { $0.isEffectivelyVisible }
      recomputePlacements(
        rootNode: rootNode,
        overlays: lastPresentationOverlays,
        viewportSize: viewportSize,
        scale: scale,
        session: session,
        subtreeCache: subtreeCache
      )
      let hasChildren = placements.contains { $0.isEffectivelyVisible }
      if hadChildren != hasChildren {
        await session.pipeline.updateChildVisibility(hasChildren, matchingCommit: commit)
      }
      await capturePendingOcclusionSnapshots(subtreeCache: subtreeCache)
      notifyWake()
    }
  }

  private func capturePendingOcclusionSnapshots(subtreeCache: SubtreeCacheStore) async {
    guard !pendingSnapshotCaptures.isEmpty else { return }
    var pending: [PendingSnapshotCapture] = []
    swap(&pending, &pendingSnapshotCaptures)
    for req in pending {
      guard isOcclusionSnapshotCurrent(req) else { continue }
      if let snapshot = await req.driver.captureSnapshot(
        for: req.handle, maxWidth: req.width, maxHeight: req.height
      ),
        isOcclusionSnapshotCurrent(req),
        let image = NativeSurfaceLifecycleHelpers.makeSnapshotNodeImage(from: snapshot)
      {
        subtreeCache.nativeSurfaceSnapshots[req.surfaceID] = image
        subtreeCache.markSubtreesContaining(req.nodeID)
        pendingSnapshotCommit = true
      }
    }
  }

  private func isOcclusionSnapshotCurrent(_ req: PendingSnapshotCapture) -> Bool {
    guard occludedSurfaceIDs.contains(req.surfaceID),
      occlusionEpochByID[req.surfaceID] == req.epoch,
      let mounted = mountedSurfaces.first(where: { $0.surfaceID == req.surfaceID }),
      let active = mounted.resolveDriverAndHandle(),
      active.handle == req.handle,
      active.driver === req.driver
    else { return false }
    return true
  }

  private func clearAllTracking(subtreeCache: SubtreeCacheStore) {
    clearTracking(keepingCapacity: true)
    subtreeCache.nativeSurfaceSnapshots.removeAll(keepingCapacity: true)
    if !placements.isEmpty {
      placements = []
      onPlacementsChanged?([])
    }
  }

}

extension NativeSurfaceHostState {
  private struct PlacementWalkContext {
    var clipRect: LayoutRect
    var scrollOffset: SIMD2<Float>
    var visualOffset: SIMD2<Float>
    var opacity: Float
    var isHidden: Bool
    var overlayLayer: Int
    var scrollAncestors: [NodeID]
  }

  private func recomputePlacements(
    rootNode: LoweredNode,
    overlays: [PresentationOverlayEntry],
    viewportSize: SIMD2<Float>,
    scale: Float,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) {
    let viewportRect = LayoutRect(
      x: 0,
      y: 0,
      width: viewportSize.x.isFinite ? max(viewportSize.x, 0) : 0,
      height: viewportSize.y.isFinite ? max(viewportSize.y, 0) : 0
    )
    let occludersByLayer = buildOverlayOccluders(
      from: overlays, viewportRect: viewportRect, session: session
    )
    let overlayRootIDs: [NodeID: Int] = Dictionary(
      overlays.enumerated().map { ($0.element.node.descriptor.id, $0.offset) },
      uniquingKeysWith: { first, _ in first }
    )

    var collectedPlacements: [NativeSurfacePlacement] = []
    var collectedEntries: [NativeSurfaceMountEntry] = []
    var scrollAncestorSet: Set<NodeID> = []
    collectedPlacements.reserveCapacity(mountedSurfaces.count)
    collectedEntries.reserveCapacity(mountedSurfaces.count)

    let initialContext = PlacementWalkContext(
      clipRect: viewportRect, scrollOffset: .zero, visualOffset: .zero,
      opacity: 1.0, isHidden: false, overlayLayer: -1, scrollAncestors: []
    )
    walkTreeForNativeSurfaces(
      node: rootNode, context: initialContext, overlayRootIDs: overlayRootIDs,
      occludersByLayer: occludersByLayer, scale: scale, session: session,
      placements: &collectedPlacements, entries: &collectedEntries,
      scrollAncestorSet: &scrollAncestorSet
    )

    activeScrollAncestorIDs = Array(scrollAncestorSet)
    subtreeCache.nativeSurfaceReconciler?.updateFocusVisibility(collectedPlacements)
    reconcileOcclusionSnapshotsAndDrivers(
      placements: collectedPlacements, entries: collectedEntries,
      scale: scale, subtreeCache: subtreeCache
    )
    pruneStaleSurfaceTracking(
      keeping: Set(collectedPlacements.map(\.id)), subtreeCache: subtreeCache
    )

    if placements != collectedPlacements {
      placements = collectedPlacements
      onPlacementsChanged?(collectedPlacements)
    }
  }

  private func walkTreeForNativeSurfaces(
    node: LoweredNode,
    context: PlacementWalkContext,
    overlayRootIDs: [NodeID: Int],
    occludersByLayer: [(layer: Int, rects: [LayoutRect])],
    scale: Float,
    session: AppSession,
    placements: inout [NativeSurfacePlacement],
    entries: inout [NativeSurfaceMountEntry],
    scrollAncestorSet: inout Set<NodeID>
  ) {
    let id = node.descriptor.id
    let layer = overlayRootIDs[id] ?? context.overlayLayer
    let rawRect = session.lastLayoutRect(for: id) ?? .zero
    let ownOffset = Self.sanitizeOffset(node.descriptor.visual.offset)
    let worldRect = LayoutRect(
      x: rawRect.x + context.visualOffset.x + ownOffset.x - context.scrollOffset.x,
      y: rawRect.y + context.visualOffset.y + ownOffset.y - context.scrollOffset.y,
      width: rawRect.width,
      height: rawRect.height
    )
    let isSelfHidden =
      node.descriptor.style.display == .none
      || node.descriptor.visual.isVisuallyHidden
      || node.semantic.states.contains(.hidden)
      || session.isCustomChildHidden(id)
    let nodeHidden = context.isHidden || isSelfHidden
    let nodeOpacity = context.opacity * node.descriptor.visual.opacity

    if let mount = node.nativeSurface {
      let surfaceClip = Self.intersectRects(context.clipRect, worldRect)
      let effectivelyHidden =
        nodeHidden || nodeOpacity <= 0
        || surfaceClip.width <= 0 || surfaceClip.height <= 0
        || worldRect.width <= 0 || worldRect.height <= 0
      let isOccluded =
        !effectivelyHidden
        && Self.isRectOccluded(surfaceClip, atLayer: layer, occludersByLayer: occludersByLayer)
      var placement = NativeSurfacePlacement(
        id: mount.surfaceID,
        rect: worldRect,
        clipRect: surfaceClip,
        cornerRadius: max(mount.cornerRadius, node.descriptor.visual.cornerRadii.x),
        opacity: nodeOpacity,
        isHidden: effectivelyHidden,
        isOccludedByOverlay: isOccluded,
        scaleFactor: scale
      )
      if case .atEdges(let axes) = mount.scrollPolicy {
        placement.passesHorizontalEdges = axes.contains(.horizontal)
        placement.passesVerticalEdges = axes.contains(.vertical)
      }
      placements.append(placement)
      entries.append(mount)
      for scrollID in context.scrollAncestors { scrollAncestorSet.insert(scrollID) }
    }

    guard !node.children.isEmpty else { return }
    let childContext = makeChildWalkContext(
      from: context, node: node, worldRect: worldRect, ownOffset: ownOffset,
      nodeOpacity: nodeOpacity, nodeHidden: nodeHidden, layer: layer
    )
    for child in node.children {
      walkTreeForNativeSurfaces(
        node: child, context: childContext, overlayRootIDs: overlayRootIDs,
        occludersByLayer: occludersByLayer, scale: scale, session: session,
        placements: &placements, entries: &entries, scrollAncestorSet: &scrollAncestorSet
      )
    }
  }

  private func makeChildWalkContext(
    from context: PlacementWalkContext,
    node: LoweredNode,
    worldRect: LayoutRect,
    ownOffset: SIMD2<Float>,
    nodeOpacity: Float,
    nodeHidden: Bool,
    layer: Int
  ) -> PlacementWalkContext {
    let isClipper = node.descriptor.scrollEnabled || node.descriptor.visual.clipToBounds
    var childContext = PlacementWalkContext(
      clipRect: isClipper ? Self.intersectRects(context.clipRect, worldRect) : context.clipRect,
      scrollOffset: context.scrollOffset,
      visualOffset: context.visualOffset + ownOffset,
      opacity: nodeOpacity,
      isHidden: nodeHidden,
      overlayLayer: layer,
      scrollAncestors: context.scrollAncestors
    )
    if node.descriptor.scrollEnabled {
      let id = node.descriptor.id
      childContext.scrollOffset += cachedScrollOffsetsByNodeID[id] ?? .zero
      childContext.scrollAncestors.append(id)
    }
    return childContext
  }

  private func buildOverlayOccluders(
    from overlays: [PresentationOverlayEntry],
    viewportRect: LayoutRect,
    session: AppSession
  ) -> [(layer: Int, rects: [LayoutRect])] {
    guard !overlays.isEmpty else { return [] }
    var result: [(layer: Int, rects: [LayoutRect])] = []
    result.reserveCapacity(overlays.count)
    for (idx, entry) in overlays.enumerated() {
      let isModal =
        entry.node.semantic.states.contains(.modal)
        || (entry.escapeHandler.isActiveModalBarrier?() == true)
      if isModal {
        let modalRect = session.lastLayoutRect(for: entry.node.descriptor.id) ?? viewportRect
        result.append((layer: idx, rects: [modalRect]))
      } else {
        var rects: [LayoutRect] = []
        collectPaintedOverlayRects(in: entry.node, session: session, into: &rects)
        if !rects.isEmpty { result.append((layer: idx, rects: rects)) }
      }
    }
    return result
  }

  private func collectPaintedOverlayRects(
    in node: LoweredNode,
    session: AppSession,
    into rects: inout [LayoutRect]
  ) {
    let visual = node.descriptor.visual
    if node.descriptor.style.display == .none || visual.isVisuallyHidden || visual.opacity <= 0 {
      return
    }
    let hasPaintedSurface =
      visual.background.alpha > 0.001 || visual.borderWidth > 0 || visual.gradient != nil
      || visual.image != nil || visual.effectSpec != nil || visual.backdropBlurSigma > 0
      || !visual.canvasPrimitives.isEmpty || node.descriptor.text != nil
    if hasPaintedSurface {
      if let rect = session.lastLayoutRect(for: node.descriptor.id),
        rect.width > 0, rect.height > 0
      {
        rects.append(rect)
      }
      return
    }
    for child in node.children {
      collectPaintedOverlayRects(in: child, session: session, into: &rects)
    }
  }

  private func reconcileOcclusionSnapshotsAndDrivers(
    placements: [NativeSurfacePlacement],
    entries: [NativeSurfaceMountEntry],
    scale: Float,
    subtreeCache: SubtreeCacheStore
  ) {
    let hasThread0Reconciler = subtreeCache.nativeSurfaceReconciler != nil
    for (placement, entry) in zip(placements, entries) {
      let id = placement.id
      let resolved = entry.resolveDriverAndHandle()

      if placement.isOccludedByOverlay {
        if !occludedSurfaceIDs.contains(id) { bumpOcclusionEpoch(for: id) }
        occludedSurfaceIDs.insert(id)
        if !attemptedOcclusionSnapshotIDs.contains(id), let resolved, resolved.handle.isValid {
          attemptedOcclusionSnapshotIDs.insert(id)
          if !hasThread0Reconciler && lastAppliedPlacementByID[id] == nil {
            resolved.driver.updatePlacement(placement, for: resolved.handle)
            lastAppliedPlacementByID[id] = placement
          }
          let epoch = occlusionEpochByID[id] ?? bumpOcclusionEpoch(for: id)
          let targetW = min(max(Int((placement.rect.width * scale).rounded()), 1), 4_096)
          let targetH = min(max(Int((placement.rect.height * scale).rounded()), 1), 4_096)
          pendingSnapshotCaptures.append(
            .init(
              surfaceID: id, nodeID: entry.nodeID, driver: resolved.driver,
              handle: resolved.handle, epoch: epoch, width: targetW, height: targetH
            )
          )
        }
      } else if occludedSurfaceIDs.remove(id) != nil
        || attemptedOcclusionSnapshotIDs.remove(id) != nil
      {
        bumpOcclusionEpoch(for: id)
        attemptedOcclusionSnapshotIDs.remove(id)
        pendingSnapshotCaptures.removeAll { $0.surfaceID == id }
        if subtreeCache.nativeSurfaceSnapshots.removeValue(forKey: id) != nil {
          subtreeCache.markSubtreesContaining(entry.nodeID)
          pendingSnapshotCommit = true
        }
      }

      if !hasThread0Reconciler, let resolved, resolved.handle.isValid {
        if lastAppliedPlacementByID[id] != placement {
          if !placement.isEffectivelyVisible,
            lastAppliedPlacementByID[id]?.isEffectivelyVisible == true
          {
            resolved.driver.setFocused(false, for: resolved.handle)
          }
          resolved.driver.updatePlacement(placement, for: resolved.handle)
          lastAppliedPlacementByID[id] = placement
        }
      }
      if lastNotifiedPlacementByID[id] != placement {
        lastNotifiedPlacementByID[id] = placement
        entry.onPlacementChange?(placement)
      }
    }
  }

  private func pruneStaleSurfaceTracking(
    keeping activeIDs: Set<NativeSurfaceID>,
    subtreeCache: SubtreeCacheStore
  ) {
    let keep: (NativeSurfaceID) -> Bool = { activeIDs.contains($0) }
    lastAppliedPlacementByID = lastAppliedPlacementByID.filter { keep($0.key) }
    lastNotifiedPlacementByID = lastNotifiedPlacementByID.filter { keep($0.key) }
    occludedSurfaceIDs = occludedSurfaceIDs.filter(keep)
    attemptedOcclusionSnapshotIDs = attemptedOcclusionSnapshotIDs.filter(keep)
    occlusionEpochByID = occlusionEpochByID.filter { keep($0.key) }
    if !pendingSnapshotCaptures.isEmpty {
      pendingSnapshotCaptures.removeAll { !keep($0.surfaceID) }
    }
    if !subtreeCache.nativeSurfaceSnapshots.isEmpty {
      subtreeCache.nativeSurfaceSnapshots = subtreeCache.nativeSurfaceSnapshots.filter {
        keep($0.key)
      }
    }
  }

  private static func isRectOccluded(
    _ rect: LayoutRect,
    atLayer surfaceLayer: Int,
    occludersByLayer: [(layer: Int, rects: [LayoutRect])]
  ) -> Bool {
    for group in occludersByLayer where group.layer > surfaceLayer {
      for occRect in group.rects where rectsIntersect(occRect, rect) { return true }
    }
    return false
  }

  internal static func intersectRects(_ a: LayoutRect, _ b: LayoutRect) -> LayoutRect {
    let left = max(a.x, b.x)
    let top = max(a.y, b.y)
    let right = min(a.x + max(a.width, 0), b.x + max(b.width, 0))
    let bottom = min(a.y + max(a.height, 0), b.y + max(b.height, 0))
    return LayoutRect(x: left, y: top, width: max(right - left, 0), height: max(bottom - top, 0))
  }

  internal static func rectsIntersect(_ a: LayoutRect, _ b: LayoutRect) -> Bool {
    let inter = intersectRects(a, b)
    return inter.width > 0 && inter.height > 0
  }

  private static func sanitizeOffset(_ offset: SIMD2<Float>) -> SIMD2<Float> {
    SIMD2(offset.x.isFinite ? offset.x : 0, offset.y.isFinite ? offset.y : 0)
  }
}
