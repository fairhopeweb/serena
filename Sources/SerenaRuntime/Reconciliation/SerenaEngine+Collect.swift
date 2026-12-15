import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaText

internal struct SubtreeCollectContext {
  var inheritedClip: LayoutRect
  var inheritedOffset: SIMD2<Float>
  var inheritedOpacity: Float
  var hiddenByDisplayNone: Bool
  var hiddenByCustomContainer: Bool = false
  var isVisuallyHidden: Bool
  var allowsHitTesting: Bool
  var transform: HitTransform = .identity
  var ancestorClips: [HitClip] = []

  static func root(clip: LayoutRect) -> Self {
    Self(
      inheritedClip: clip, inheritedOffset: .zero, inheritedOpacity: 1.0,
      hiddenByDisplayNone: false, hiddenByCustomContainer: false,
      isVisuallyHidden: false, allowsHitTesting: true, transform: .identity, ancestorClips: []
    )
  }

  func resolve(
    for node: NodeDescriptor,
    absRect: LayoutRect,
    isHiddenByCustom: Bool,
    overrideOffset: SIMD2<Float>? = nil
  ) -> (
    hitRect: LayoutRect,
    hitClip: LayoutRect,
    hitTransform: HitTransform,
    hitAncestorClips: [HitClip],
    emitHit: Bool,
    childContext: Self
  ) {
    let isDisplayNone = hiddenByDisplayNone || isHiddenByCustom || node.style.display == .none
    let ownOffset: SIMD2<Float>
    if let overrideOffset {
      let live = node.visual.liveOffset?.value ?? .zero
      ownOffset = SIMD2(
        (overrideOffset.x.isFinite ? overrideOffset.x : 0) + (live.x.isFinite ? live.x : 0),
        (overrideOffset.y.isFinite ? overrideOffset.y : 0) + (live.y.isFinite ? live.y : 0)
      )
    } else {
      ownOffset = node.visual.combinedOffset
    }
    let rawOffset = inheritedOffset + ownOffset
    let effectiveOffset = SIMD2<Float>(
      rawOffset.x.isFinite ? rawOffset.x : 0, rawOffset.y.isFinite ? rawOffset.y : 0
    )
    let effectiveHidden = isVisuallyHidden || node.visual.isVisuallyHidden
    let effectiveAllowsHit = allowsHitTesting && node.visual.allowsHitTesting
    let effectiveOpacity = resolvedOpacity(for: node.visual)
    let hx = absRect.x + effectiveOffset.x
    let hy = absRect.y + effectiveOffset.y
    let hitRect = LayoutRect(
      x: hx.isFinite ? hx : absRect.x, y: hy.isFinite ? hy : absRect.y,
      width: absRect.width, height: absRect.height
    )
    let (localTransform, isDegenerateScale) = Self.resolveLocalTransform(
      visual: node.visual, rect: hitRect
    )
    let hasTransform = !localTransform.isIdentity
    let nodeTransform = transform.concatenating(localTransform)
    let nodeAncestorClips: [HitClip] =
      hasTransform
      ? (ancestorClips + [HitClip(rect: inheritedClip, transform: transform)]) : ancestorClips
    let hitClip = hasTransform ? RetainedSceneTree.unclippedLayoutRect : inheritedClip
    let emitHit =
      !isDisplayNone && !effectiveHidden && !isDegenerateScale && effectiveAllowsHit
      && !node.visual.hitTestChildrenOnly
      && (effectiveOpacity > 0.001 || node.visual.contentShapeRect)
    let clipsChildren =
      node.visual.clipToBounds || node.scrollEnabled
      || !node.visual.clipShapePrimitives.isEmpty || !node.maskDescriptor.isEmpty
    let childClip: LayoutRect =
      isDisplayNone ? .zero : (clipsChildren ? AppSession.intersectRect(hitClip, hitRect) : hitClip)
    let next = Self(
      inheritedClip: childClip, inheritedOffset: effectiveOffset,
      inheritedOpacity: effectiveOpacity, hiddenByDisplayNone: isDisplayNone || isDegenerateScale,
      hiddenByCustomContainer: hiddenByCustomContainer || isHiddenByCustom,
      isVisuallyHidden: effectiveHidden, allowsHitTesting: effectiveAllowsHit,
      transform: nodeTransform, ancestorClips: nodeAncestorClips
    )
    return (hitRect, hitClip, nodeTransform, nodeAncestorClips, emitHit, next)
  }

  private func resolvedOpacity(for visual: NodeVisual) -> Float {
    let base: Float = visual.opacity.isFinite ? min(max(visual.opacity, 0.0), 1.0) : 1.0
    let live: Float =
      visual.liveOpacity.map { l in
        let v = l.value
        return v.isFinite ? min(max(v, 0.0), 1.0) : 1.0
      } ?? 1.0
    return inheritedOpacity * min(max(base * live, 0.0), 1.0)
  }

  private static func resolveLocalTransform(
    visual: NodeVisual,
    rect: LayoutRect
  ) -> (transform: HitTransform, isDegenerate: Bool) {
    guard visual.hasColdState else { return (.identity, false) }
    let scale = visual.scale
    let isDegenerate = abs(scale.x) <= 1e-5 || abs(scale.y) <= 1e-5
    let scalePivot = SIMD2<Float>(
      rect.x + visual.scaleAnchor.x * rect.width, rect.y + visual.scaleAnchor.y * rect.height
    )
    let rotPivot = SIMD2<Float>(
      rect.x + visual.rotationAnchor.x * rect.width,
      rect.y + visual.rotationAnchor.y * rect.height
    )
    return (
      HitTransform.nodeTransform(
        scale: scale, scalePivot: scalePivot,
        rotation: visual.rotationRadians, rotationPivot: rotPivot
      ),
      isDegenerate
    )
  }
}

internal struct CollectFrame {
  let node: NodeDescriptor
  let layoutID: LayoutNodeID
  let absRect: LayoutRect
  let isHidden: Bool
  let isHiddenByCustom: Bool
  let isMaskChild: Bool
  let payloadIndex: Int?
  let childContext: SubtreeCollectContext
  let isRecordingRoot: Bool
  let nodesStart: Int
  let imagesStart: Int
  let startAtlasEvictions: Int
  let recordKey: CollectSubtreeCacheKey?
  var hasLiveOffsetOrOpacity: Bool = false
  var nextChildIndex: Int = 0
  var nextMaskIndex: Int = 0
  var visibleChildIDs: [NodeID] = []
  var visibleMaskChildIDs: [NodeID] = []
  var recordedHiddenCustomNodeIDs: [NodeID] = []
}

extension AppSession {
  internal func assembleSceneCommit(
    root: NodeDescriptor,
    commitID: UInt64,
    previousCommitID: UInt64,
    context: LastCommitContext,
    skipReusedPayloads: Bool,
    isScrollRemount: Bool,
    forceFullAtlasSnapshot: Bool,
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)? = nil
  ) -> SceneCommit {
    let viewportClip = LayoutRect(
      x: 0, y: 0, width: context.viewport.x, height: context.viewport.y
    )
    var builder = CommitBuilderState()
    if !skipReusedPayloads {
      let estimated = layoutStore.liveNodeCount
      builder.targets.reserveCapacity(estimated)
      builder.nodes.reserveCapacity(estimated)
    }
    var emittedNodeIDs: Set<NodeID> = []
    hiddenCustomNodeIDs.removeAll(keepingCapacity: true)
    let startEvictions = textEmitter.atlasEvictionCount
    let savedTextTransitions = textEmitter.previousTextTransitionByNodeID
    var collect = collectSubtree(
      node: root, parentID: nil, context: .root(clip: viewportClip), scale: context.scale,
      reusedSubtreeRoots: context.reusedSubtreeRoots,
      hadDuplicateNodeIDs: context.hadDuplicateNodeIDs,
      skipReusedPayloads: skipReusedPayloads, expandSkippedSubtree: expandSkippedSubtree,
      emittedNodeIDs: &emittedNodeIDs, into: &builder
    )
    // Evict only between passes. A full replay must not invalidate its own outline indices.
    let resetOutlines = textEmitter.textSystem.evictExcessOutlines()
    if resetOutlines || textEmitter.atlasEvictionCount != startEvictions {
      textEmitter.previousTextTransitionByNodeID = savedTextTransitions
      subtreeCache.invalidateCollectAndTextCaches()
      builder = CommitBuilderState()
      emittedNodeIDs.removeAll(keepingCapacity: true)
      hiddenCustomNodeIDs.removeAll(keepingCapacity: true)
      collect = collectSubtree(
        node: root, parentID: nil, context: .root(clip: viewportClip), scale: context.scale,
        reusedSubtreeRoots: [], hadDuplicateNodeIDs: context.hadDuplicateNodeIDs,
        skipReusedPayloads: false, expandSkippedSubtree: expandSkippedSubtree,
        emittedNodeIDs: &emittedNodeIDs, into: &builder
      )
    }

    let (glyphPages, revision) = textEmitter.snapshotAtlasIfChanged(
      forceFullSnapshot: forceFullAtlasSnapshot
    )
    let imagePages = imageManager.finalizeCommitImages(
      in: &builder, forceFullSnapshot: forceFullAtlasSnapshot
    )
    let commitKind: CommitKind =
      if isScrollRemount && !forceFullAtlasSnapshot {
        .remount
      } else if collect.skippedAnySubtree {
        .delta
      } else {
        .full
      }
    lastCommitKind = commitKind
    reportMemoryGauges()
    return SceneCommit(
      commitID: commitID, kind: commitKind, timestamp: context.timestamp,
      viewport: context.viewport, scale: context.scale, clearColor: context.clearColor,
      animateInsertions: context.animateInsertions, targets: builder.targets, nodes: builder.nodes,
      atlasGlyphPages: glyphPages, atlasRevision: revision, atlasImagePages: imagePages,
      outlineStore: textEmitter.outlineSnapshot,
      outlineStoreGeneration: textEmitter.outlineStoreGeneration,
      hitEntries: builder.hitEntries, lowerMs: context.lowerMs, layoutMs: context.layoutMs,
      commitExitAnimation: context.commitExitAnimation,
      commitCompletionTokens: context.commitCompletionTokens,
      loopAttachments: builder.loopAttachments,
      incrementalBaseCommitID: collect.skippedAnySubtree ? previousCommitID : nil,
      incrementalRootNodeID: collect.skippedAnySubtree ? collect.rootVisibleID : nil,
      removedNodeIDs: collect.skippedAnySubtree ? collect.removedVisibleNodeIDs : []
    )
  }

  private func collectSubtree(
    node root: NodeDescriptor,
    parentID: NodeID?,
    context: SubtreeCollectContext,
    scale: Float,
    reusedSubtreeRoots: Set<NodeID>,
    hadDuplicateNodeIDs: Bool,
    skipReusedPayloads: Bool,
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)? = nil,
    emittedNodeIDs: inout Set<NodeID>,
    into builder: inout CommitBuilderState
  ) -> CollectOutcome {
    let allowCache = !hadDuplicateNodeIDs
    var hitSubtreeRoots: Set<NodeID> = []
    var recordedSubtreeEntries: [NodeID: CollectSubtreeCacheEntry] = [:]
    var directVisibleIDs: Set<NodeID> = []
    let rootVisibleID: NodeID? =
      (context.hiddenByDisplayNone || root.style.display == .none) ? nil : root.id

    if allowCache,
      subtreeCache.tryHitCollectCache(
        node: root, parentID: parentID, context: context, isMaskChild: false,
        scale: scale, glyphRenderMode: glyphRenderMode, reusedSubtreeRoots: reusedSubtreeRoots,
        skipReusedPayloads: skipReusedPayloads, layoutIDByNodeID: layoutIDByNodeID,
        layoutStore: layoutStore, allHiddenCustomDirectNodeIDs: allHiddenCustomDirectNodeIDs,
        hiddenCustomEpoch: hiddenCustomEpoch, matchedGeometryEpoch: matchedGeometry.epoch,
        textEmitter: textEmitter, hitSubtreeRoots: &hitSubtreeRoots,
        hiddenCustomNodeIDs: &hiddenCustomNodeIDs
      ) != nil
    {
      return subtreeCache.finalizeCollectVisibility(
        rootVisibleID: rootVisibleID, skipReusedPayloads: skipReusedPayloads,
        hitSubtreeRoots: hitSubtreeRoots, recordedSubtreeEntries: recordedSubtreeEntries,
        directVisibleIDs: directVisibleIDs
      )
    }
    var recordingRootIndex: Int?
    guard
      let rootFrame = enterCollectFrame(
        node: root, parentID: parentID, context: context, isMaskChild: false,
        scale: scale, allowCache: allowCache, expandSkippedSubtree: expandSkippedSubtree,
        recordingRootIndex: &recordingRootIndex, stackCount: 0,
        emittedNodeIDs: &emittedNodeIDs, directVisibleIDs: &directVisibleIDs, into: &builder
      )
    else {
      return subtreeCache.finalizeCollectVisibility(
        rootVisibleID: nil, skipReusedPayloads: skipReusedPayloads,
        hitSubtreeRoots: hitSubtreeRoots, recordedSubtreeEntries: recordedSubtreeEntries,
        directVisibleIDs: directVisibleIDs
      )
    }
    var stack: [CollectFrame] = [rootFrame]
    while !stack.isEmpty {
      let topIdx = stack.count - 1
      if stack[topIdx].nextChildIndex < stack[topIdx].node.children.count {
        let idx = stack[topIdx].nextChildIndex
        stack[topIdx].nextChildIndex = idx + 1
        stepCollectChild(
          stack[topIdx].node.children[idx], isMaskChild: false, parentIdx: topIdx,
          context: stack[topIdx].childContext, scale: scale, allowCache: allowCache,
          reusedSubtreeRoots: reusedSubtreeRoots, skipReusedPayloads: skipReusedPayloads,
          expandSkippedSubtree: expandSkippedSubtree, recordingRootIndex: &recordingRootIndex,
          hitSubtreeRoots: &hitSubtreeRoots, emittedNodeIDs: &emittedNodeIDs,
          directVisibleIDs: &directVisibleIDs, into: &builder, stack: &stack
        )
      } else if stack[topIdx].nextMaskIndex < stack[topIdx].node.maskDescriptor.count {
        let idx = stack[topIdx].nextMaskIndex
        stack[topIdx].nextMaskIndex = idx + 1
        var maskContext = stack[topIdx].childContext
        maskContext.allowsHitTesting = false
        maskContext.inheritedOpacity = 1.0
        stepCollectChild(
          stack[topIdx].node.maskDescriptor[idx], isMaskChild: true, parentIdx: topIdx,
          context: maskContext, scale: scale, allowCache: allowCache,
          reusedSubtreeRoots: reusedSubtreeRoots, skipReusedPayloads: skipReusedPayloads,
          expandSkippedSubtree: expandSkippedSubtree, recordingRootIndex: &recordingRootIndex,
          hitSubtreeRoots: &hitSubtreeRoots, emittedNodeIDs: &emittedNodeIDs,
          directVisibleIDs: &directVisibleIDs, into: &builder, stack: &stack
        )
      } else {
        finishCollectFrame(
          stack.removeLast(), recordingRootIndex: &recordingRootIndex,
          recordedSubtreeEntries: &recordedSubtreeEntries, into: &builder, stack: &stack
        )
      }
    }
    return subtreeCache.finalizeCollectVisibility(
      rootVisibleID: rootVisibleID, skipReusedPayloads: skipReusedPayloads,
      hitSubtreeRoots: hitSubtreeRoots, recordedSubtreeEntries: recordedSubtreeEntries,
      directVisibleIDs: directVisibleIDs
    )
  }

  private func stepCollectChild(
    _ child: NodeDescriptor,
    isMaskChild: Bool,
    parentIdx: Int,
    context: SubtreeCollectContext,
    scale: Float,
    allowCache: Bool,
    reusedSubtreeRoots: Set<NodeID>,
    skipReusedPayloads: Bool,
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)?,
    recordingRootIndex: inout Int?,
    hitSubtreeRoots: inout Set<NodeID>,
    emittedNodeIDs: inout Set<NodeID>,
    directVisibleIDs: inout Set<NodeID>,
    into builder: inout CommitBuilderState,
    stack: inout [CollectFrame]
  ) {
    let parentID = stack[parentIdx].node.id
    if allowCache && recordingRootIndex == nil,
      let rootVisible = subtreeCache.tryHitCollectCache(
        node: child, parentID: parentID, context: context, isMaskChild: isMaskChild,
        scale: scale, glyphRenderMode: glyphRenderMode, reusedSubtreeRoots: reusedSubtreeRoots,
        skipReusedPayloads: skipReusedPayloads, layoutIDByNodeID: layoutIDByNodeID,
        layoutStore: layoutStore, allHiddenCustomDirectNodeIDs: allHiddenCustomDirectNodeIDs,
        hiddenCustomEpoch: hiddenCustomEpoch, matchedGeometryEpoch: matchedGeometry.epoch,
        textEmitter: textEmitter, hitSubtreeRoots: &hitSubtreeRoots,
        hiddenCustomNodeIDs: &hiddenCustomNodeIDs
      )
    {
      if !stack[parentIdx].isHidden && rootVisible {
        if isMaskChild {
          stack[parentIdx].visibleMaskChildIDs.append(child.id)
        } else {
          stack[parentIdx].visibleChildIDs.append(child.id)
        }
      }
      return
    }
    if let frame = enterCollectFrame(
      node: child, parentID: parentID, context: context, isMaskChild: isMaskChild,
      scale: scale, allowCache: allowCache, expandSkippedSubtree: expandSkippedSubtree,
      recordingRootIndex: &recordingRootIndex, stackCount: stack.count,
      emittedNodeIDs: &emittedNodeIDs, directVisibleIDs: &directVisibleIDs, into: &builder
    ) {
      if let recIdx = recordingRootIndex, !frame.isRecordingRoot {
        if frame.hasLiveOffsetOrOpacity { stack[recIdx].hasLiveOffsetOrOpacity = true }
        if frame.isHiddenByCustom {
          stack[recIdx].recordedHiddenCustomNodeIDs.append(frame.node.id)
        }
      }
      stack.append(frame)
    }
  }

  private func enterCollectFrame(
    node rawNode: NodeDescriptor,
    parentID: NodeID?,
    context: SubtreeCollectContext,
    isMaskChild: Bool,
    scale: Float,
    allowCache: Bool,
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)?,
    recordingRootIndex: inout Int?,
    stackCount: Int,
    emittedNodeIDs: inout Set<NodeID>,
    directVisibleIDs: inout Set<NodeID>,
    into builder: inout CommitBuilderState
  ) -> CollectFrame? {
    let node: NodeDescriptor =
      if rawNode.cacheToken != 0 && rawNode.children.isEmpty && rawNode.maskDescriptor.isEmpty,
        let expanded = expandSkippedSubtree?(rawNode.id, rawNode.cacheToken)
      {
        expanded
      } else {
        rawNode
      }
    guard emittedNodeIDs.insert(node.id).inserted else { return nil }
    let layoutID = layoutIDByNodeID[node.id] ?? LayoutNodeID(rawValue: 0)
    let isHiddenByCustom =
      context.hiddenByCustomContainer || allHiddenCustomDirectNodeIDs.contains(node.id)
    let isHidden = isHiddenByCustom || context.hiddenByDisplayNone || node.style.display == .none
    let absRect = isHidden ? LayoutRect.zero : layoutStore.absoluteLayout(of: layoutID)
    if isHiddenByCustom { hiddenCustomNodeIDs.insert(node.id) }
    let isRecordingRoot =
      !isHiddenByCustom && allowCache && recordingRootIndex == nil && node.cacheToken != 0
    let nodesStart = builder.nodes.count
    let imagesStart = builder.imageRecords.count
    let startAtlasEvictions = textEmitter.atlasEvictionCount
    let recordKey: CollectSubtreeCacheKey? =
      isRecordingRoot
      ? subtreeCache.makeCollectCacheKey(
        node: node, parentID: parentID, isMaskChild: isMaskChild, absRect: absRect,
        context: context, scale: scale, glyphRenderMode: glyphRenderMode,
        textEmitter: textEmitter, hiddenCustomEpoch: hiddenCustomEpoch,
        matchedGeometryEpoch: matchedGeometry.epoch
      )
      : nil
    let resolved = context.resolve(
      for: node, absRect: absRect, isHiddenByCustom: isHiddenByCustom,
      overrideOffset: matchedGeometry.resolvedOffset(for: node.id)
    )
    var payloadIndex: Int?
    if !isHidden {
      directVisibleIDs.insert(node.id)
      payloadIndex = appendVisibleNode(
        node: node, parentID: parentID, absRect: absRect, scale: scale, into: &builder
      )
    }
    if isRecordingRoot { recordingRootIndex = stackCount }
    var frame = CollectFrame(
      node: node, layoutID: layoutID, absRect: absRect, isHidden: isHidden,
      isHiddenByCustom: isHiddenByCustom, isMaskChild: isMaskChild, payloadIndex: payloadIndex,
      childContext: resolved.childContext, isRecordingRoot: isRecordingRoot,
      nodesStart: nodesStart, imagesStart: imagesStart,
      startAtlasEvictions: startAtlasEvictions, recordKey: recordKey
    )
    frame.hasLiveOffsetOrOpacity =
      (node.visual.hasLiveOrEffectBindings || !node.loopSpecs.isEmpty
        || node.textContentTransition != .none
        || matchedGeometry.resolvedOffset(for: node.id) != nil)
    return frame
  }

  private func finishCollectFrame(
    _ finished: CollectFrame,
    recordingRootIndex: inout Int?,
    recordedSubtreeEntries: inout [NodeID: CollectSubtreeCacheEntry],
    into builder: inout CommitBuilderState,
    stack: inout [CollectFrame]
  ) {
    if let payloadIndex = finished.payloadIndex {
      builder.nodes[payloadIndex].childIDs = finished.visibleChildIDs
      builder.nodes[payloadIndex].maskChildIDs = finished.visibleMaskChildIDs
    }
    if finished.isRecordingRoot {
      recordingRootIndex = nil
      subtreeCache.storeCollectedSubtreeIfCacheable(
        finished, textEmitter: textEmitter, hiddenCustomEpoch: hiddenCustomEpoch,
        matchedGeometryEpoch: matchedGeometry.epoch,
        recordedSubtreeEntries: &recordedSubtreeEntries, builder: builder
      )
    }
    if !stack.isEmpty {
      let parentIdx = stack.count - 1
      let selfVisible = !stack[parentIdx].isHidden && !finished.isHidden
      if finished.isMaskChild {
        if selfVisible { stack[parentIdx].visibleMaskChildIDs.append(finished.node.id) }
      } else if selfVisible {
        stack[parentIdx].visibleChildIDs.append(finished.node.id)
      }
    }
  }
}
