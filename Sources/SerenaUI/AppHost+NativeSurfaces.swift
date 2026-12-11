internal import SerenaA11y
internal import SerenaCore
public import SerenaGPU
public import SerenaHost
internal import SerenaLayout
internal import SerenaRuntime

/// Compact per-host state backing `NativeSurfaceView` post-layout placement computation,
/// scroll-clipping synchronization, and overlay-occlusion snapshot fallback.
///
/// Remains completely inert (zero allocations, zero tree walks) whenever a view tree mounts
/// no `NativeSurfaceView` nodes.
@AppActor
internal final class NativeSurfaceHostState {
  internal var mountedSurfaces: [NativeSurfaceMountEntry] = []
  internal var placements: [NativeSurfacePlacement] = []
  internal var onPlacementsChanged: (@Sendable ([NativeSurfacePlacement]) -> Void)?
  internal var lastLoweredRoot: LoweredNode?
  internal var lastPresentationOverlays: [PresentationOverlayEntry] = []
  internal var activeScrollAncestorIDs: [NodeID] = []
  internal var cachedScrollOffsetsByNodeID: [NodeID: SIMD2<Float>] = [:]
  internal var lastAppliedPlacementByID: [NativeSurfaceID: NativeSurfacePlacement] = [:]
  internal var lastNotifiedPlacementByID: [NativeSurfaceID: NativeSurfacePlacement] = [:]
  internal var occludedSurfaceIDs: Set<NativeSurfaceID> = []
  internal var attemptedOcclusionSnapshotIDs: Set<NativeSurfaceID> = []
  internal var pendingSnapshotCommit: Bool = false

  internal func resetForCommit() {
    if !mountedSurfaces.isEmpty {
      mountedSurfaces.removeAll(keepingCapacity: true)
    }
  }

  internal func clearTracking(keepingCapacity: Bool) {
    lastLoweredRoot = nil
    lastPresentationOverlays.removeAll(keepingCapacity: keepingCapacity)
    activeScrollAncestorIDs.removeAll(keepingCapacity: keepingCapacity)
    cachedScrollOffsetsByNodeID.removeAll(keepingCapacity: keepingCapacity)
    lastAppliedPlacementByID.removeAll(keepingCapacity: keepingCapacity)
    lastNotifiedPlacementByID.removeAll(keepingCapacity: keepingCapacity)
    occludedSurfaceIDs.removeAll(keepingCapacity: keepingCapacity)
    attemptedOcclusionSnapshotIDs.removeAll(keepingCapacity: keepingCapacity)
    pendingSnapshotCommit = false
  }
}

// MARK: - Public SerenaAppHost Native Surface API

extension SerenaAppHost {
  /// Post-layout placements for all currently mounted `NativeSurfaceView` / `WebView` instances
  /// in logical window points, including scroll clipping and overlay occlusion state.
  public var nativeSurfacePlacements: [NativeSurfacePlacement] {
    nativeSurfaceState.placements
  }

  /// Optional observer invoked whenever `nativeSurfacePlacements` changes after layout or scroll.
  public var onNativeSurfacePlacementsChanged: (@Sendable ([NativeSurfacePlacement]) -> Void)? {
    get { nativeSurfaceState.onPlacementsChanged }
    set { nativeSurfaceState.onPlacementsChanged = newValue }
  }

  /// Optional platform parent window handle forwarded into `NativeSurfaceContext.parentWindow`.
  public var nativeSurfaceParentWindow: NativeSurfaceHandle? {
    get { subtreeCache.nativeSurfaceParentWindow }
    set { subtreeCache.nativeSurfaceParentWindow = newValue }
  }

  /// Attaches an OS Thread-0 `NativeSurfaceReconciler` and optional parent window handle for live
  /// desktop loops (`DesktopWindowLoop` / `LiveWindowSession`).
  package func attachNativeSurfaceReconciler(
    _ reconciler: NativeSurfaceReconciler?,
    parentWindow: NativeSurfaceHandle?
  ) {
    subtreeCache.nativeSurfaceReconciler = reconciler
    subtreeCache.nativeSurfaceParentWindow = parentWindow
  }

  /// Destroys all active native surface handles owned by mounted views and clears cached
  /// occlusion snapshots during window teardown.
  package func teardownNativeSurfaces() {
    let reconciler = subtreeCache.nativeSurfaceReconciler
    subtreeCache.viewStateStore.pruneUnvisited(keeping: []) { entry in
      NativeSurfaceLifecycleHelpers.dismantlePrunedEntryIfNeeded(entry, reconciler: reconciler)
    }
    subtreeCache.nativeSurfaceSnapshots.removeAll(keepingCapacity: false)
    nativeSurfaceState.mountedSurfaces.removeAll(keepingCapacity: false)
    nativeSurfaceState.placements.removeAll(keepingCapacity: false)
    nativeSurfaceState.clearTracking(keepingCapacity: false)
    reconciler?.destroyAll()
  }
}

// MARK: - Post-Layout Placement, Scroll Clipping, & Overlay Occlusion

extension SerenaAppHost {
  internal func reconcileNativeSurfacesAfterCommit(
    rootNode: LoweredNode,
    overlays: [PresentationOverlayEntry]
  ) {
    let state = nativeSurfaceState
    guard !state.mountedSurfaces.isEmpty || !state.placements.isEmpty else {
      return
    }
    if state.mountedSurfaces.isEmpty {
      clearAllNativeSurfaceTracking()
      return
    }
    state.lastLoweredRoot = rootNode
    state.lastPresentationOverlays = overlays
    recomputeNativeSurfacePlacements(rootNode: rootNode, overlays: overlays)
    for entry in state.mountedSurfaces {
      entry.onPollEvents?()
    }
  }

  internal func finalizeNativeSurfacesAfterCommit(at resolvedTime: Double) async {
    let state = nativeSurfaceState
    if !state.activeScrollAncestorIDs.isEmpty {
      await refreshNativeSurfaceScrollPlacementsIfNeeded()
    }
    guard state.pendingSnapshotCommit else { return }
    state.pendingSnapshotCommit = false
    var unusedRoot: LoweredNode?
    let followUp = buildSceneCommitInternal(
      at: resolvedTime,
      forPipeline: true,
      resyncRoot: &unusedRoot
    )
    let followUpID = followUp.commitID
    if await session.pipeline.applyIfMatchingBase(followUp) {
      session.markPipelineCommitApplied(followUpID)
    } else {
      let fullRoot =
        unusedRoot?.materializeDescriptor(canSkipSubtree: nil)
        ?? NodeDescriptor(id: NodeID(1))
      let fullCommit = session.buildFullResyncCommit(root: fullRoot)
      let fullID = fullCommit.commitID
      await session.pipeline.apply(fullCommit)
      session.markPipelineCommitApplied(fullID)
    }
    if !state.activeScrollAncestorIDs.isEmpty {
      await refreshNativeSurfaceScrollPlacementsIfNeeded()
    }
  }

  /// Samples live `@RenderActor` scroll offsets strictly for scroll containers enclosing active
  /// `NativeSurfaceView` instances and recomputes placements immediately when scrolled.
  internal func refreshNativeSurfaceScrollPlacementsIfNeeded() async {
    let state = nativeSurfaceState
    guard !state.activeScrollAncestorIDs.isEmpty,
      let rootNode = state.lastLoweredRoot
    else {
      return
    }
    var changed = false
    for scrollID in state.activeScrollAncestorIDs {
      let rawOffset = await session.pipeline.scrollOffset(for: scrollID) ?? .zero
      let next = SIMD2<Float>(
        rawOffset.x.isFinite ? Float(rawOffset.x) : 0,
        rawOffset.y.isFinite ? Float(rawOffset.y) : 0
      )
      if state.cachedScrollOffsetsByNodeID[scrollID] != next {
        state.cachedScrollOffsetsByNodeID[scrollID] = next
        changed = true
      }
    }
    if changed {
      recomputeNativeSurfacePlacements(
        rootNode: rootNode,
        overlays: state.lastPresentationOverlays
      )
      notifyWakeNeeded()
    }
  }

  private func clearAllNativeSurfaceTracking() {
    let state = nativeSurfaceState
    state.clearTracking(keepingCapacity: true)
    subtreeCache.nativeSurfaceSnapshots.removeAll(keepingCapacity: true)
    if !state.placements.isEmpty {
      state.placements = []
      state.onPlacementsChanged?([])
    }
  }

  private func recomputeNativeSurfacePlacements(
    rootNode: LoweredNode,
    overlays: [PresentationOverlayEntry]
  ) {
    let state = nativeSurfaceState
    let vp = environment.viewportSize
    let viewportRect = LayoutRect(
      x: 0,
      y: 0,
      width: vp.x.isFinite ? max(vp.x, 0) : 0,
      height: vp.y.isFinite ? max(vp.y, 0) : 0
    )
    let occludersByLayer = buildOverlayOccluders(from: overlays, viewportRect: viewportRect)
    let overlayRootIDs: [NodeID: Int] = Dictionary(
      overlays.enumerated().map { ($0.element.node.descriptor.id, $0.offset) },
      uniquingKeysWith: { first, _ in first }
    )

    var collectedPlacements: [NativeSurfacePlacement] = []
    var collectedEntries: [NativeSurfaceMountEntry] = []
    var scrollAncestorSet: Set<NodeID> = []
    collectedPlacements.reserveCapacity(state.mountedSurfaces.count)
    collectedEntries.reserveCapacity(state.mountedSurfaces.count)

    let initialContext = PlacementWalkContext(
      clipRect: viewportRect, scrollOffset: .zero, visualOffset: .zero,
      opacity: 1.0, isHidden: false, overlayLayer: -1, scrollAncestors: []
    )
    walkTreeForNativeSurfaces(
      node: rootNode, context: initialContext, overlayRootIDs: overlayRootIDs,
      occludersByLayer: occludersByLayer, placements: &collectedPlacements,
      entries: &collectedEntries, scrollAncestorSet: &scrollAncestorSet
    )

    state.activeScrollAncestorIDs = Array(scrollAncestorSet)
    reconcileOcclusionSnapshotsAndDrivers(
      placements: collectedPlacements, entries: collectedEntries
    )
    pruneStaleSurfaceTracking(keeping: Set(collectedPlacements.map(\.id)))

    if state.placements != collectedPlacements {
      state.placements = collectedPlacements
      state.onPlacementsChanged?(collectedPlacements)
    }
  }
}

// MARK: - Top-Down Geometry Walk & Occlusion Helpers

extension SerenaAppHost {
  private struct PlacementWalkContext {
    var clipRect: LayoutRect
    var scrollOffset: SIMD2<Float>
    var visualOffset: SIMD2<Float>
    var opacity: Float
    var isHidden: Bool
    var overlayLayer: Int
    var scrollAncestors: [NodeID]
  }

  private func walkTreeForNativeSurfaces(
    node: LoweredNode,
    context: PlacementWalkContext,
    overlayRootIDs: [NodeID: Int],
    occludersByLayer: [(layer: Int, rects: [LayoutRect])],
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
      let placement = makeMountedSurfacePlacement(
        mount: mount, node: node, worldRect: worldRect, context: context,
        nodeHidden: nodeHidden, nodeOpacity: nodeOpacity, layer: layer,
        occludersByLayer: occludersByLayer
      )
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
        occludersByLayer: occludersByLayer, placements: &placements,
        entries: &entries, scrollAncestorSet: &scrollAncestorSet
      )
    }
  }

  private func makeMountedSurfacePlacement(
    mount: NativeSurfaceMountEntry,
    node: LoweredNode,
    worldRect: LayoutRect,
    context: PlacementWalkContext,
    nodeHidden: Bool,
    nodeOpacity: Float,
    layer: Int,
    occludersByLayer: [(layer: Int, rects: [LayoutRect])]
  ) -> NativeSurfacePlacement {
    let surfaceClip = Self.intersectRects(context.clipRect, worldRect)
    let effectivelyHidden =
      nodeHidden || nodeOpacity <= 0
      || surfaceClip.width <= 0 || surfaceClip.height <= 0
      || worldRect.width <= 0 || worldRect.height <= 0
    let isOccluded =
      !effectivelyHidden
      && Self.isRectOccluded(
        surfaceClip,
        atLayer: layer,
        occludersByLayer: occludersByLayer
      )
    return NativeSurfacePlacement(
      id: mount.surfaceID,
      rect: worldRect,
      clipRect: surfaceClip,
      cornerRadius: max(mount.cornerRadius, node.descriptor.visual.cornerRadii.x),
      opacity: nodeOpacity,
      isHidden: effectivelyHidden,
      isOccludedByOverlay: isOccluded,
      scaleFactor: scale
    )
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
      let cached = nativeSurfaceState.cachedScrollOffsetsByNodeID[id] ?? .zero
      let baseY = Float(node.descriptor.virtualScrollBaseOffset)
      let effectiveY = baseY.isFinite ? (cached.y - baseY) : cached.y
      childContext.scrollOffset += SIMD2(cached.x, effectiveY)
      childContext.scrollAncestors.append(id)
    }
    return childContext
  }

  private func buildOverlayOccluders(
    from overlays: [PresentationOverlayEntry],
    viewportRect: LayoutRect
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
        collectPaintedOverlayRects(in: entry.node, into: &rects)
        if !rects.isEmpty {
          result.append((layer: idx, rects: rects))
        }
      }
    }
    return result
  }

  private func collectPaintedOverlayRects(
    in node: LoweredNode,
    into rects: inout [LayoutRect]
  ) {
    let visual = node.descriptor.visual
    if node.descriptor.style.display == .none || visual.isVisuallyHidden || visual.opacity <= 0 {
      return
    }
    let hasPaintedSurface =
      visual.background.alpha > 0.001
      || visual.borderWidth > 0
      || visual.gradient != nil
      || visual.image != nil
      || visual.effectSpec != nil
      || visual.backdropBlurSigma > 0
      || !visual.canvasPrimitives.isEmpty
      || node.descriptor.text != nil
    if hasPaintedSurface {
      if let rect = session.lastLayoutRect(for: node.descriptor.id),
        rect.width > 0, rect.height > 0
      {
        rects.append(rect)
      }
      return
    }
    for child in node.children {
      collectPaintedOverlayRects(in: child, into: &rects)
    }
  }

  private func reconcileOcclusionSnapshotsAndDrivers(
    placements: [NativeSurfacePlacement],
    entries: [NativeSurfaceMountEntry]
  ) {
    let state = nativeSurfaceState
    let hasThread0Reconciler = subtreeCache.nativeSurfaceReconciler != nil
    for (placement, entry) in zip(placements, entries) {
      let id = placement.id
      let resolved = entry.resolveDriverAndHandle()

      if placement.isOccludedByOverlay {
        let needsCapture = !state.attemptedOcclusionSnapshotIDs.contains(id)
        if needsCapture, let resolved, resolved.handle.isValid {
          state.attemptedOcclusionSnapshotIDs.insert(id)
          if !hasThread0Reconciler && state.lastAppliedPlacementByID[id] == nil {
            resolved.driver.updatePlacement(placement, for: resolved.handle)
            state.lastAppliedPlacementByID[id] = placement
          }
          let targetW = min(max(Int((placement.rect.width * scale).rounded()), 1), 4_096)
          let targetH = min(max(Int((placement.rect.height * scale).rounded()), 1), 4_096)
          if let snapshot = resolved.driver.captureSnapshot(
            for: resolved.handle,
            maxWidth: targetW,
            maxHeight: targetH
          ),
            let image = NativeSurfaceLifecycleHelpers.makeSnapshotNodeImage(from: snapshot)
          {
            subtreeCache.nativeSurfaceSnapshots[id] = image
            subtreeCache.markSubtreesContaining(entry.nodeID)
            state.pendingSnapshotCommit = true
          }
        }
        state.occludedSurfaceIDs.insert(id)
      } else if state.occludedSurfaceIDs.remove(id) != nil
        || state.attemptedOcclusionSnapshotIDs.remove(id) != nil
      {
        state.attemptedOcclusionSnapshotIDs.remove(id)
        if subtreeCache.nativeSurfaceSnapshots.removeValue(forKey: id) != nil {
          subtreeCache.markSubtreesContaining(entry.nodeID)
          state.pendingSnapshotCommit = true
        }
      }

      if !hasThread0Reconciler, let resolved, resolved.handle.isValid {
        if state.lastAppliedPlacementByID[id] != placement {
          resolved.driver.updatePlacement(placement, for: resolved.handle)
          state.lastAppliedPlacementByID[id] = placement
        }
      }
      if state.lastNotifiedPlacementByID[id] != placement {
        state.lastNotifiedPlacementByID[id] = placement
        entry.onPlacementChange?(placement)
      }
    }
  }

  private func pruneStaleSurfaceTracking(keeping activeIDs: Set<NativeSurfaceID>) {
    let state = nativeSurfaceState
    state.lastAppliedPlacementByID = state.lastAppliedPlacementByID.filter {
      activeIDs.contains($0.key)
    }
    state.lastNotifiedPlacementByID = state.lastNotifiedPlacementByID.filter {
      activeIDs.contains($0.key)
    }
    state.occludedSurfaceIDs = state.occludedSurfaceIDs.filter { activeIDs.contains($0) }
    state.attemptedOcclusionSnapshotIDs = state.attemptedOcclusionSnapshotIDs.filter {
      activeIDs.contains($0)
    }
    if !subtreeCache.nativeSurfaceSnapshots.isEmpty {
      subtreeCache.nativeSurfaceSnapshots = subtreeCache.nativeSurfaceSnapshots.filter {
        activeIDs.contains($0.key)
      }
    }
  }

  private static func isRectOccluded(
    _ rect: LayoutRect,
    atLayer surfaceLayer: Int,
    occludersByLayer: [(layer: Int, rects: [LayoutRect])]
  ) -> Bool {
    for group in occludersByLayer where group.layer > surfaceLayer {
      for occRect in group.rects where rectsIntersect(occRect, rect) {
        return true
      }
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
    SIMD2(
      offset.x.isFinite ? offset.x : 0,
      offset.y.isFinite ? offset.y : 0
    )
  }
}
