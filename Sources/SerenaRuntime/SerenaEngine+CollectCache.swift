import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaText

internal struct LastCommitContext {
  let timestamp: Double
  let viewport: SIMD2<Float>
  let scale: Float
  let clearColor: Color
  let animateInsertions: Bool
  let lowerMs: Double
  let layoutMs: Double
  let reusedSubtreeRoots: Set<NodeID>
  let hadDuplicateNodeIDs: Bool
  let commitExitAnimation: MotionAnimationSpec?
  let commitCompletionTokens: [UInt64]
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
    let startEvictions = textSystem.atlas.evictionCount
    let startOutlineGeneration = textSystem.outlineStoreGeneration
    let savedTextTransitions = previousTextTransitionByNodeID
    var collect = collectSubtree(
      node: root,
      parentID: nil,
      context: .root(clip: viewportClip),
      scale: context.scale,
      reusedSubtreeRoots: context.reusedSubtreeRoots,
      hadDuplicateNodeIDs: context.hadDuplicateNodeIDs,
      skipReusedPayloads: skipReusedPayloads,
      expandSkippedSubtree: expandSkippedSubtree,
      emittedNodeIDs: &emittedNodeIDs,
      into: &builder
    )
    if textSystem.atlas.evictionCount != startEvictions
      || textSystem.outlineStoreGeneration != startOutlineGeneration
    {
      collect = retryCollectAfterAtlasEviction(
        root: root, viewportClip: viewportClip, context: context,
        savedTextTransitions: savedTextTransitions,
        expandSkippedSubtree: expandSkippedSubtree,
        emittedNodeIDs: &emittedNodeIDs, into: &builder
      )
    }

    return finalizeSceneCommit(
      commitID: commitID,
      previousCommitID: previousCommitID,
      context: context,
      collect: collect,
      isScrollRemount: isScrollRemount,
      forceFullAtlasSnapshot: forceFullAtlasSnapshot,
      builder: &builder
    )
  }

  private func finalizeSceneCommit(
    commitID: UInt64,
    previousCommitID: UInt64,
    context: LastCommitContext,
    collect: CollectOutcome,
    isScrollRemount: Bool,
    forceFullAtlasSnapshot: Bool,
    builder: inout CommitBuilderState
  ) -> SceneCommit {
    let (glyphPages, revision) = snapshotAtlasIfChanged(
      forceFullSnapshot: forceFullAtlasSnapshot
    )
    let imagePages = finalizeCommitImages(
      in: &builder, forceFullSnapshot: forceFullAtlasSnapshot
    )
    let outlineSnapshot: WindfoilOutlineStore? =
      textSystem.outlineStore.records.isEmpty ? nil : textSystem.outlineStore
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
      commitID: commitID,
      kind: commitKind,
      timestamp: context.timestamp,
      viewport: context.viewport,
      scale: context.scale,
      clearColor: context.clearColor,
      animateInsertions: context.animateInsertions,
      targets: builder.targets,
      nodes: builder.nodes,
      atlasGlyphPages: glyphPages,
      atlasRevision: revision,
      atlasImagePages: imagePages,
      outlineStore: outlineSnapshot,
      outlineStoreGeneration: textSystem.outlineStoreGeneration,
      hitEntries: builder.hitEntries,
      lowerMs: context.lowerMs,
      layoutMs: context.layoutMs,
      commitExitAnimation: context.commitExitAnimation,
      commitCompletionTokens: context.commitCompletionTokens,
      loopAttachments: builder.loopAttachments,
      incrementalBaseCommitID: collect.skippedAnySubtree ? previousCommitID : nil,
      incrementalRootNodeID: collect.skippedAnySubtree ? collect.rootVisibleID : nil,
      removedNodeIDs: collect.skippedAnySubtree ? collect.removedVisibleNodeIDs : []
    )
  }

  private func retryCollectAfterAtlasEviction(
    root: NodeDescriptor,
    viewportClip: LayoutRect,
    context: LastCommitContext,
    savedTextTransitions: [NodeID: PreviousTextTransitionState],
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)?,
    emittedNodeIDs: inout Set<NodeID>,
    into builder: inout CommitBuilderState
  ) -> CollectOutcome {
    previousTextTransitionByNodeID = savedTextTransitions
    emittedTextCacheByNodeID.removeAll(keepingCapacity: true)
    sharedTextPool.removeAll(keepingCapacity: true)
    collectSubtreeCache.removeAll(keepingCapacity: true)
    lastEmittedDirectVisibleIDs.removeAll(keepingCapacity: true)
    lastEmittedCachedSubtreeRoots.removeAll(keepingCapacity: true)
    lastEmittedSubtreeVisibleIDs.removeAll(keepingCapacity: true)
    builder = CommitBuilderState()
    emittedNodeIDs.removeAll(keepingCapacity: true)
    hiddenCustomNodeIDs.removeAll(keepingCapacity: true)
    return collectSubtree(
      node: root,
      parentID: nil,
      context: .root(clip: viewportClip),
      scale: context.scale,
      reusedSubtreeRoots: [],
      hadDuplicateNodeIDs: context.hadDuplicateNodeIDs,
      skipReusedPayloads: false,
      expandSkippedSubtree: expandSkippedSubtree,
      emittedNodeIDs: &emittedNodeIDs,
      into: &builder
    )
  }
}

extension AppSession {
  internal func stepCollectChild(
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
      let rootVisible = tryAppendCachedCollectSubtree(
        node: child, parentID: parentID, context: context, isMaskChild: isMaskChild,
        scale: scale, reusedSubtreeRoots: reusedSubtreeRoots,
        skipReusedPayloads: skipReusedPayloads, hitSubtreeRoots: &hitSubtreeRoots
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
      recordingRootIndex: &recordingRootIndex,
      stackCount: stack.count, emittedNodeIDs: &emittedNodeIDs,
      directVisibleIDs: &directVisibleIDs, into: &builder
    ) {
      if let recIdx = recordingRootIndex, !frame.isRecordingRoot {
        if frame.hasLiveOffsetOrOpacity {
          stack[recIdx].hasLiveOffsetOrOpacity = true
        }
        if frame.isHiddenByCustom {
          stack[recIdx].recordedHiddenCustomNodeIDs.append(frame.node.id)
        }
      }
      stack.append(frame)
    }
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
          for id in oldIDs {
            prevNonReused.insert(id)
          }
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
      for id in entry.visibleNodeIDs {
        nextDirect.remove(id)
      }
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

  internal func tryAppendCachedCollectSubtree(
    node: NodeDescriptor,
    parentID: NodeID?,
    context: SubtreeCollectContext,
    isMaskChild: Bool,
    scale: Float,
    reusedSubtreeRoots: Set<NodeID>,
    skipReusedPayloads: Bool,
    hitSubtreeRoots: inout Set<NodeID>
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
    guard !isHiddenByCustom else {
      return nil
    }
    let isHidden = context.hiddenByDisplayNone || node.style.display == .none
    let absRect = isHidden ? LayoutRect.zero : layoutStore.absoluteLayout(of: layoutID)
    let key = makeCollectCacheKey(
      node: node, parentID: parentID, isMaskChild: isMaskChild,
      absRect: absRect, context: context, scale: scale
    )
    guard cached.key == key else {
      return nil
    }
    hitSubtreeRoots.insert(node.id)
    for hiddenID in cached.hiddenCustomNodeIDs {
      hiddenCustomNodeIDs.insert(hiddenID)
    }
    return cached.rootVisible
  }

  internal func enterCollectFrame(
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
    guard emittedNodeIDs.insert(node.id).inserted else {
      return nil
    }
    let layoutID = layoutIDByNodeID[node.id] ?? LayoutNodeID(rawValue: 0)
    let isHiddenByCustom =
      context.hiddenByCustomContainer || allHiddenCustomDirectNodeIDs.contains(node.id)
    let isHidden = isHiddenByCustom || context.hiddenByDisplayNone || node.style.display == .none
    let absRect = isHidden ? LayoutRect.zero : layoutStore.absoluteLayout(of: layoutID)
    if isHiddenByCustom {
      hiddenCustomNodeIDs.insert(node.id)
    }
    let isRecordingRoot =
      !isHiddenByCustom && allowCache && recordingRootIndex == nil && node.cacheToken != 0
    let nodesStart = builder.nodes.count
    let imagesStart = builder.imageRecords.count
    let startAtlasEvictions = textSystem.atlas.evictionCount
    let recordKey: CollectSubtreeCacheKey? =
      isRecordingRoot
      ? makeCollectCacheKey(
        node: node, parentID: parentID, isMaskChild: isMaskChild,
        absRect: absRect, context: context, scale: scale
      )
      : nil
    let resolved = context.resolve(
      for: node, absRect: absRect, isHiddenByCustom: isHiddenByCustom,
      overrideOffset: resolvedMatchedFollowerOffsets[node.id]
    )
    var payloadIndex: Int?
    if !isHidden {
      directVisibleIDs.insert(node.id)
      payloadIndex = appendVisibleNode(
        node: node, parentID: parentID, absRect: absRect,
        hitRect: resolved.hitRect, hitClip: resolved.hitClip,
        hitTransform: resolved.hitTransform, hitAncestorClips: resolved.hitAncestorClips,
        emitHit: resolved.emitHit, scale: scale, into: &builder
      )
    }
    if isRecordingRoot {
      recordingRootIndex = stackCount
    }
    var frame = CollectFrame(
      node: node, layoutID: layoutID, absRect: absRect, isHidden: isHidden,
      isHiddenByCustom: isHiddenByCustom,
      isMaskChild: isMaskChild, payloadIndex: payloadIndex, childContext: resolved.childContext,
      isRecordingRoot: isRecordingRoot, nodesStart: nodesStart,
      imagesStart: imagesStart, startAtlasEvictions: startAtlasEvictions,
      recordKey: recordKey
    )
    frame.hasLiveOffsetOrOpacity =
      (node.visual.hasLiveOrEffectBindings
        || !node.loopSpecs.isEmpty || node.textContentTransition != .none
        || resolvedMatchedFollowerOffsets[node.id] != nil)
    return frame
  }

  internal func finishCollectFrame(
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
      storeCollectedSubtreeIfCacheable(
        finished, recordedSubtreeEntries: &recordedSubtreeEntries, builder: builder
      )
    }
    if !stack.isEmpty {
      let parentIdx = stack.count - 1
      let selfVisible = !stack[parentIdx].isHidden && !finished.isHidden
      if finished.isMaskChild {
        if selfVisible {
          stack[parentIdx].visibleMaskChildIDs.append(finished.node.id)
        }
      } else if selfVisible {
        stack[parentIdx].visibleChildIDs.append(finished.node.id)
      }
    }
  }

  private func storeCollectedSubtreeIfCacheable(
    _ finished: CollectFrame,
    recordedSubtreeEntries: inout [NodeID: CollectSubtreeCacheEntry],
    builder: CommitBuilderState
  ) {
    guard !finished.hasLiveOffsetOrOpacity,
      builder.imageRecords.count == finished.imagesStart,
      finished.startAtlasEvictions == textSystem.atlas.evictionCount,
      let baseKey = finished.recordKey,
      baseKey.glyphAtlasGeneration == textSystem.atlas.generation
    else {
      collectSubtreeCache.removeValue(forKey: finished.node.id)
      return
    }
    let storedKey = CollectSubtreeCacheKey(
      token: baseKey.token,
      parentID: baseKey.parentID,
      isMaskChild: baseKey.isMaskChild,
      rootRectBits: baseKey.rootRectBits,
      inheritedClipBits: baseKey.inheritedClipBits,
      inheritedOffsetBits: baseKey.inheritedOffsetBits,
      inheritedOpacityBits: baseKey.inheritedOpacityBits,
      hiddenByDisplayNone: baseKey.hiddenByDisplayNone,
      hiddenByCustomContainer: baseKey.hiddenByCustomContainer,
      isVisuallyHidden: baseKey.isVisuallyHidden,
      allowsHitTesting: baseKey.allowsHitTesting,
      transform: baseKey.transform,
      ancestorClips: baseKey.ancestorClips,
      scaleBits: baseKey.scaleBits,
      glyphRenderMode: baseKey.glyphRenderMode,
      textRegistryGeneration: textSystem.registryGeneration,
      glyphAtlasGeneration: textSystem.atlas.generation,
      reconcileEpoch: reconcileEpoch,
      selectionHighlightEpoch: selectionHighlightEpoch,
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
}
