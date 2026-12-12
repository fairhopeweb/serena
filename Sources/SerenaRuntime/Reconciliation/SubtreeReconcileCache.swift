import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaText

internal struct RetainedSubtreeReconcileEntry {
  let token: UInt64
  let rootNodeID: NodeID
  let rootLayoutID: LayoutNodeID
  let subtreeNodeIDs: [NodeID]
  let unkeyedCustomLayoutIDs: [LayoutNodeID]
  var lastCommitID: UInt64
  let reconcileEpoch: UInt64
}

internal struct ReconcileOutcome {
  let rootLayoutID: LayoutNodeID?
  let reusedSubtreeRoots: Set<NodeID>
  let hadDuplicateNodeIDs: Bool
}

internal struct CollectSubtreeCacheKey: Equatable {
  let token: UInt64
  let parentID: NodeID?
  let isMaskChild: Bool
  let rootRectBits: SIMD4<UInt32>
  let inheritedClipBits: SIMD4<UInt32>
  let inheritedOffsetBits: SIMD2<UInt32>
  let inheritedOpacityBits: UInt32
  let hiddenByDisplayNone: Bool
  let hiddenByCustomContainer: Bool
  let isVisuallyHidden: Bool
  let allowsHitTesting: Bool
  let transform: HitTransform
  let ancestorClips: [HitClip]
  let scaleBits: UInt32
  let glyphRenderMode: GlyphRenderMode
  let textRegistryGeneration: UInt64
  let glyphAtlasGeneration: UInt64
  let reconcileEpoch: UInt64
  let selectionHighlightEpoch: UInt64
  let hiddenCustomEpoch: UInt64
  let matchedGeometryEpoch: UInt64
}

internal struct CollectSubtreeCacheEntry {
  let key: CollectSubtreeCacheKey
  let rootVisible: Bool
  let visibleNodeIDs: [NodeID]
  let hiddenCustomNodeIDs: [NodeID]
}

internal struct CollectOutcome {
  let skippedAnySubtree: Bool
  let rootVisibleID: NodeID?
  let removedVisibleNodeIDs: [NodeID]
}

/// `@AppActor`-owned collaborator managing retained subtree reconciliation, incremental collect
/// caching, per-node emitted text caches, and the bounded short-string `SharedGlyphInstances` pool.
@AppActor
internal final class SubtreeReconcileCache {
  internal var directLiveNodeIDs: Set<NodeID> = []
  internal var activeReconcileSubtreeRoots: Set<NodeID> = []
  internal var retainedReconcileSubtrees: [NodeID: RetainedSubtreeReconcileEntry] = [:]
  internal var ownerSubtreeByNodeID: [NodeID: NodeID] = [:]
  internal var collectSubtreeCache: [NodeID: CollectSubtreeCacheEntry] = [:]
  internal var lastEmittedDirectVisibleIDs: Set<NodeID> = []
  internal var lastEmittedCachedSubtreeRoots: Set<NodeID> = []
  internal var lastEmittedSubtreeVisibleIDs: [NodeID: [NodeID]] = [:]
  internal var lastPipelineAppliedCommitID: UInt64 = 0
  internal var reconcileEpoch: UInt64 = 0

  internal var emittedTextCacheByNodeID: [NodeID: EmittedTextCacheEntry] = [:]
  internal var sharedTextPool: [SharedTextPoolKey: SharedGlyphInstances] = [:]
  private var sharedTextPoolAtlasGen: UInt64 = 0
  private var sharedTextPoolRegistryGen: UInt64 = 0

  internal func canReuseSubtree(nodeID: NodeID, token: UInt64, commitCount: UInt64) -> Bool {
    guard token != 0,
      commitCount > 0,
      lastPipelineAppliedCommitID == commitCount,
      activeReconcileSubtreeRoots.contains(nodeID),
      let cached = retainedReconcileSubtrees[nodeID],
      cached.token == token,
      cached.lastCommitID == commitCount,
      cached.reconcileEpoch == reconcileEpoch
    else {
      return false
    }
    return true
  }

  internal func markPipelineCommitApplied(_ commitID: UInt64) {
    lastPipelineAppliedCommitID = commitID
  }

  internal func stampActiveRootsCommitID(_ commitID: UInt64) {
    for rootID in activeReconcileSubtreeRoots {
      retainedReconcileSubtrees[rootID]?.lastCommitID = commitID
    }
  }

  internal func invalidateAllForFontChange() {
    reconcileEpoch &+= 1
    invalidateCollectAndTextCaches()
    lastPipelineAppliedCommitID = 0
  }

  internal func invalidateCollectAndTextCaches() {
    emittedTextCacheByNodeID.removeAll(keepingCapacity: true)
    sharedTextPool.removeAll(keepingCapacity: true)
    collectSubtreeCache.removeAll(keepingCapacity: true)
    lastEmittedDirectVisibleIDs.removeAll(keepingCapacity: true)
    lastEmittedCachedSubtreeRoots.removeAll(keepingCapacity: true)
    lastEmittedSubtreeVisibleIDs.removeAll(keepingCapacity: true)
  }

  internal func pruneNode(_ nodeID: NodeID) {
    emittedTextCacheByNodeID.removeValue(forKey: nodeID)
    collectSubtreeCache.removeValue(forKey: nodeID)
    retainedReconcileSubtrees.removeValue(forKey: nodeID)
    ownerSubtreeByNodeID.removeValue(forKey: nodeID)
  }

  // MARK: - Emitted Text Cache & Shared Text Pool

  internal func lookupEmittedText(
    for nodeID: NodeID,
    matching key: EmittedTextCacheKey
  ) -> EmittedTextCacheEntry? {
    guard let entry = emittedTextCacheByNodeID[nodeID], entry.key == key else { return nil }
    return entry
  }

  internal func storeEmittedText(for nodeID: NodeID, entry: EmittedTextCacheEntry) {
    emittedTextCacheByNodeID[nodeID] = entry
  }

  internal func removeEmittedText(for nodeID: NodeID) {
    emittedTextCacheByNodeID.removeValue(forKey: nodeID)
  }

  internal func makeSharedTextPoolKey(
    text: String,
    style: SharedTextStyle,
    spans: [TextSpan],
    wrapWidth: Float,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    atlasGeneration: UInt64,
    registryGeneration: UInt64
  ) -> SharedTextPoolKey? {
    if sharedTextPoolAtlasGen != atlasGeneration || sharedTextPoolRegistryGen != registryGeneration
    {
      sharedTextPool.removeAll(keepingCapacity: true)
      sharedTextPoolAtlasGen = atlasGeneration
      sharedTextPoolRegistryGen = registryGeneration
    }
    guard spans.isEmpty && text.utf8.count <= 32 else { return nil }
    return SharedTextPoolKey(
      source: CachedTextSource(text: text), style: style, wrapWidthBits: wrapWidth.bitPattern,
      scaleBits: scale.bitPattern, glyphRenderMode: glyphRenderMode
    )
  }

  internal func lookupSharedTextPool(_ key: SharedTextPoolKey) -> SharedGlyphInstances? {
    sharedTextPool[key]
  }

  internal func storeSharedTextPool(_ key: SharedTextPoolKey, instances: SharedGlyphInstances) {
    guard sharedTextPool.count < 2_048 else { return }
    sharedTextPool[key] = instances
  }

  // MARK: - Reconcile Subtree Caching

  internal func tryReuseReconcileSubtree(
    _ node: NodeDescriptor,
    commitID: UInt64,
    allowSkip: Bool,
    recordingActive: Bool,
    reusedSubtreeRoots: inout Set<NodeID>,
    visitedDirectNodeIDs: Set<NodeID>,
    layoutStore: inout LayoutStore
  ) -> LayoutNodeID? {
    guard allowSkip, !recordingActive, node.cacheToken != 0,
      activeReconcileSubtreeRoots.contains(node.id),
      let cached = retainedReconcileSubtrees[node.id],
      cached.token == node.cacheToken,
      cached.lastCommitID == commitID &- 1,
      cached.reconcileEpoch == reconcileEpoch,
      !visitedDirectNodeIDs.contains(node.id),
      reusedSubtreeRoots.insert(node.id).inserted
    else {
      return nil
    }
    retainedReconcileSubtrees[node.id]?.lastCommitID = commitID
    for layoutID in cached.unkeyedCustomLayoutIDs {
      layoutStore.markDirty(layoutID)
    }
    return cached.rootLayoutID
  }

  internal func hasReusedSubtreeConflict(
    visitedDirectNodeIDs: Set<NodeID>,
    reusedSubtreeRoots: Set<NodeID>,
    commitID: UInt64
  ) -> Bool {
    guard !reusedSubtreeRoots.isEmpty else { return false }
    for id in visitedDirectNodeIDs {
      if let owner = ownerSubtreeByNodeID[id], reusedSubtreeRoots.contains(owner) {
        for reusedID in reusedSubtreeRoots {
          retainedReconcileSubtrees[reusedID]?.lastCommitID = commitID &- 1
        }
        return true
      }
    }
    return false
  }

  internal func finalizeReconcileBookkeeping(
    reusedSubtreeRoots: Set<NodeID>,
    visitedDirectNodeIDs: Set<NodeID>,
    visitedDirectPreOrder: [NodeID],
    newSubtreeEntries: [RetainedSubtreeReconcileEntry],
    speculativeNodeIDs: Set<NodeID>,
    pruneRemoved: ([NodeID]) -> Void
  ) -> CommitLifecycleDiff {
    var prevNonReused = directLiveNodeIDs
    for oldRootID in activeReconcileSubtreeRoots where !reusedSubtreeRoots.contains(oldRootID) {
      if let oldEntry = retainedReconcileSubtrees.removeValue(forKey: oldRootID) {
        for id in oldEntry.subtreeNodeIDs {
          prevNonReused.insert(id)
          ownerSubtreeByNodeID.removeValue(forKey: id)
        }
      }
    }
    let mounted = visitedDirectPreOrder.filter { !prevNonReused.contains($0) }
    let unmounted =
      prevNonReused
      .filter { !visitedDirectNodeIDs.contains($0) }
      .sorted { $0.rawValue < $1.rawValue }
    let diff = CommitLifecycleDiff(mounted: mounted, unmounted: unmounted)
    pruneRemoved(unmounted)
    if !speculativeNodeIDs.isEmpty {
      let orphaned = Array(
        speculativeNodeIDs.filter {
          !visitedDirectNodeIDs.contains($0) && !prevNonReused.contains($0)
        }
      )
      if !orphaned.isEmpty { pruneRemoved(orphaned) }
    }

    var nextDirect = visitedDirectNodeIDs
    var nextActiveRoots = reusedSubtreeRoots
    for entry in newSubtreeEntries {
      retainedReconcileSubtrees[entry.rootNodeID] = entry
      nextActiveRoots.insert(entry.rootNodeID)
      for id in entry.subtreeNodeIDs {
        ownerSubtreeByNodeID[id] = entry.rootNodeID
        nextDirect.remove(id)
      }
    }
    directLiveNodeIDs = nextDirect
    activeReconcileSubtreeRoots = nextActiveRoots
    return diff
  }
}

extension SubtreeReconcileCache {
  // MARK: - Collect Subtree Caching

  internal static func rectBitPattern(_ rect: LayoutRect) -> SIMD4<UInt32> {
    SIMD4(
      rect.x.bitPattern, rect.y.bitPattern, rect.width.bitPattern, rect.height.bitPattern
    )
  }

  internal func makeCollectCacheKey(
    node: NodeDescriptor,
    parentID: NodeID?,
    isMaskChild: Bool,
    absRect: LayoutRect,
    context: SubtreeCollectContext,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    textEmitter: AppTextEmitter,
    hiddenCustomEpoch: UInt64,
    matchedGeometryEpoch: UInt64
  ) -> CollectSubtreeCacheKey {
    CollectSubtreeCacheKey(
      token: node.cacheToken,
      parentID: parentID,
      isMaskChild: isMaskChild,
      rootRectBits: Self.rectBitPattern(absRect),
      inheritedClipBits: Self.rectBitPattern(context.inheritedClip),
      inheritedOffsetBits: SIMD2(
        context.inheritedOffset.x.bitPattern, context.inheritedOffset.y.bitPattern
      ),
      inheritedOpacityBits: context.inheritedOpacity.bitPattern,
      hiddenByDisplayNone: context.hiddenByDisplayNone,
      hiddenByCustomContainer: context.hiddenByCustomContainer,
      isVisuallyHidden: context.isVisuallyHidden,
      allowsHitTesting: context.allowsHitTesting,
      transform: context.transform,
      ancestorClips: context.ancestorClips,
      scaleBits: scale.bitPattern,
      glyphRenderMode: glyphRenderMode,
      textRegistryGeneration: textEmitter.registryGeneration,
      glyphAtlasGeneration: textEmitter.atlasGeneration,
      reconcileEpoch: reconcileEpoch,
      selectionHighlightEpoch: textEmitter.selectionHighlightEpoch,
      hiddenCustomEpoch: hiddenCustomEpoch,
      matchedGeometryEpoch: matchedGeometryEpoch
    )
  }

  internal func tryHitCollectCache(
    node: NodeDescriptor,
    parentID: NodeID?,
    context: SubtreeCollectContext,
    isMaskChild: Bool,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    reusedSubtreeRoots: Set<NodeID>,
    skipReusedPayloads: Bool,
    layoutIDByNodeID: [NodeID: LayoutNodeID],
    layoutStore: borrowing LayoutStore,
    allHiddenCustomDirectNodeIDs: Set<NodeID>,
    hiddenCustomEpoch: UInt64,
    matchedGeometryEpoch: UInt64,
    textEmitter: AppTextEmitter,
    hitSubtreeRoots: inout Set<NodeID>,
    hiddenCustomNodeIDs: inout Set<NodeID>
  ) -> Bool? {
    guard skipReusedPayloads,
      node.cacheToken != 0,
      reusedSubtreeRoots.contains(node.id),
      lastEmittedCachedSubtreeRoots.contains(node.id),
      let cached = collectSubtreeCache[node.id]
    else {
      return nil
    }
    let layoutID = layoutIDByNodeID[node.id] ?? LayoutNodeID(rawValue: 0)
    let isHiddenByCustom =
      context.hiddenByCustomContainer || allHiddenCustomDirectNodeIDs.contains(node.id)
    guard !isHiddenByCustom else { return nil }
    let isHidden = context.hiddenByDisplayNone || node.style.display == .none
    let absRect = isHidden ? LayoutRect.zero : layoutStore.absoluteLayout(of: layoutID)
    let key = makeCollectCacheKey(
      node: node, parentID: parentID, isMaskChild: isMaskChild, absRect: absRect,
      context: context, scale: scale, glyphRenderMode: glyphRenderMode,
      textEmitter: textEmitter, hiddenCustomEpoch: hiddenCustomEpoch,
      matchedGeometryEpoch: matchedGeometryEpoch
    )
    guard cached.key == key else { return nil }
    hitSubtreeRoots.insert(node.id)
    for hiddenID in cached.hiddenCustomNodeIDs {
      hiddenCustomNodeIDs.insert(hiddenID)
    }
    return cached.rootVisible
  }

  internal func storeCollectedSubtreeIfCacheable(
    _ finished: CollectFrame,
    textEmitter: AppTextEmitter,
    hiddenCustomEpoch: UInt64,
    matchedGeometryEpoch: UInt64,
    recordedSubtreeEntries: inout [NodeID: CollectSubtreeCacheEntry],
    builder: CommitBuilderState
  ) {
    guard !finished.hasLiveOffsetOrOpacity,
      builder.imageRecords.count == finished.imagesStart,
      finished.startAtlasEvictions == textEmitter.atlasEvictionCount,
      let baseKey = finished.recordKey,
      baseKey.glyphAtlasGeneration == textEmitter.atlasGeneration
    else {
      collectSubtreeCache.removeValue(forKey: finished.node.id)
      return
    }
    let storedKey = CollectSubtreeCacheKey(
      token: baseKey.token, parentID: baseKey.parentID, isMaskChild: baseKey.isMaskChild,
      rootRectBits: baseKey.rootRectBits, inheritedClipBits: baseKey.inheritedClipBits,
      inheritedOffsetBits: baseKey.inheritedOffsetBits,
      inheritedOpacityBits: baseKey.inheritedOpacityBits,
      hiddenByDisplayNone: baseKey.hiddenByDisplayNone,
      hiddenByCustomContainer: baseKey.hiddenByCustomContainer,
      isVisuallyHidden: baseKey.isVisuallyHidden, allowsHitTesting: baseKey.allowsHitTesting,
      transform: baseKey.transform, ancestorClips: baseKey.ancestorClips,
      scaleBits: baseKey.scaleBits, glyphRenderMode: baseKey.glyphRenderMode,
      textRegistryGeneration: textEmitter.registryGeneration,
      glyphAtlasGeneration: textEmitter.atlasGeneration,
      reconcileEpoch: reconcileEpoch,
      selectionHighlightEpoch: textEmitter.selectionHighlightEpoch,
      hiddenCustomEpoch: hiddenCustomEpoch,
      matchedGeometryEpoch: matchedGeometryEpoch
    )
    var visibleIDs: [NodeID] = []
    visibleIDs.reserveCapacity(builder.nodes.count - finished.nodesStart)
    for idx in finished.nodesStart..<builder.nodes.count {
      visibleIDs.append(builder.nodes[idx].nodeID)
    }
    let entry = CollectSubtreeCacheEntry(
      key: storedKey,
      rootVisible: finished.node.style.display != .none,
      visibleNodeIDs: visibleIDs,
      hiddenCustomNodeIDs: finished.recordedHiddenCustomNodeIDs
    )
    collectSubtreeCache[finished.node.id] = entry
    recordedSubtreeEntries[finished.node.id] = entry
  }

  internal func finalizeCollectVisibility(
    rootVisibleID: NodeID?,
    skipReusedPayloads: Bool,
    hitSubtreeRoots: Set<NodeID>,
    recordedSubtreeEntries: [NodeID: CollectSubtreeCacheEntry],
    directVisibleIDs: Set<NodeID>
  ) -> CollectOutcome {
    var removedVisible: [NodeID] = []
    if skipReusedPayloads && !hitSubtreeRoots.isEmpty {
      var prevNonReused = lastEmittedDirectVisibleIDs
      for oldRoot in lastEmittedCachedSubtreeRoots where !hitSubtreeRoots.contains(oldRoot) {
        if let oldIDs = lastEmittedSubtreeVisibleIDs[oldRoot] {
          for id in oldIDs { prevNonReused.insert(id) }
        }
      }
      for id in prevNonReused where !directVisibleIDs.contains(id) {
        removedVisible.append(id)
      }
    }
    var nextDirect = directVisibleIDs
    var nextRoots = hitSubtreeRoots
    var nextVisibleIDs: [NodeID: [NodeID]] = [:]
    nextVisibleIDs.reserveCapacity(hitSubtreeRoots.count + recordedSubtreeEntries.count)
    for rootID in hitSubtreeRoots {
      if let ids = collectSubtreeCache[rootID]?.visibleNodeIDs
        ?? lastEmittedSubtreeVisibleIDs[rootID]
      {
        nextVisibleIDs[rootID] = ids
      }
    }
    for (rootID, entry) in recordedSubtreeEntries {
      nextRoots.insert(rootID)
      nextVisibleIDs[rootID] = entry.visibleNodeIDs
      for id in entry.visibleNodeIDs { nextDirect.remove(id) }
    }
    lastEmittedDirectVisibleIDs = nextDirect
    lastEmittedCachedSubtreeRoots = nextRoots
    lastEmittedSubtreeVisibleIDs = nextVisibleIDs
    return CollectOutcome(
      skippedAnySubtree: skipReusedPayloads && !hitSubtreeRoots.isEmpty,
      rootVisibleID: rootVisibleID,
      removedVisibleNodeIDs: removedVisible
    )
  }
}
