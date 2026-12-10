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
  let targetsStart: Int
  let nodesStart: Int
  let hitsStart: Int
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
    forceFullAtlasSnapshot: Bool
  ) -> SceneCommit {
    let viewportClip = LayoutRect(
      x: 0, y: 0, width: context.viewport.x, height: context.viewport.y
    )
    var builder = CommitBuilderState()
    var emittedNodeIDs: Set<NodeID> = []
    hiddenCustomNodeIDs.removeAll(keepingCapacity: true)
    let startEvictions = textSystem.atlas.evictionCount
    let savedTextTransitions = previousTextTransitionByNodeID
    var collect = collectSubtree(
      node: root,
      parentID: nil,
      context: .root(clip: viewportClip),
      scale: context.scale,
      reusedSubtreeRoots: context.reusedSubtreeRoots,
      hadDuplicateNodeIDs: context.hadDuplicateNodeIDs,
      skipReusedPayloads: skipReusedPayloads,
      emittedNodeIDs: &emittedNodeIDs,
      into: &builder
    )
    if textSystem.atlas.evictionCount != startEvictions {
      collect = retryCollectAfterAtlasEviction(
        root: root, viewportClip: viewportClip, context: context,
        savedTextTransitions: savedTextTransitions,
        emittedNodeIDs: &emittedNodeIDs, into: &builder
      )
    }

    let (glyphPages, revision) = snapshotAtlasIfChanged(
      forceFullSnapshot: forceFullAtlasSnapshot
    )
    let imagePages = finalizeCommitImages(
      in: &builder, forceFullSnapshot: forceFullAtlasSnapshot
    )
    let outlineSnapshot: WindfoilOutlineStore? =
      textSystem.outlineStore.records.isEmpty ? nil : textSystem.outlineStore
    return SceneCommit(
      commitID: commitID,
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
    emittedNodeIDs: inout Set<NodeID>,
    into builder: inout CommitBuilderState
  ) -> CollectOutcome {
    previousTextTransitionByNodeID = savedTextTransitions
    emittedTextCacheByNodeID.removeAll(keepingCapacity: true)
    collectSubtreeCache.removeAll(keepingCapacity: true)
    lastEmittedDirectVisibleIDs.removeAll(keepingCapacity: true)
    lastEmittedCachedSubtreeRoots.removeAll(keepingCapacity: true)
    lastEmittedCollectEntries.removeAll(keepingCapacity: true)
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
        skipReusedPayloads: skipReusedPayloads, hitSubtreeRoots: &hitSubtreeRoots,
        into: &builder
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
      scale: scale, allowCache: allowCache, recordingRootIndex: &recordingRootIndex,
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
        if let oldEntry = lastEmittedCollectEntries[oldRoot] {
          for id in oldEntry.visibleNodeIDs {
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
    var nextEntries: [NodeID: CollectSubtreeCacheEntry] = [:]
    nextEntries.reserveCapacity(hitSubtreeRoots.count + recordedSubtreeEntries.count)
    for rootID in hitSubtreeRoots {
      if let entry = collectSubtreeCache[rootID] ?? lastEmittedCollectEntries[rootID] {
        nextEntries[rootID] = entry
      }
    }
    for (rootID, entry) in recordedSubtreeEntries {
      nextRoots.insert(rootID)
      nextEntries[rootID] = entry
      for id in entry.visibleNodeIDs {
        nextDirect.remove(id)
      }
    }
    lastEmittedDirectVisibleIDs = nextDirect
    lastEmittedCachedSubtreeRoots = nextRoots
    lastEmittedCollectEntries = nextEntries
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
    hitSubtreeRoots: inout Set<NodeID>,
    into builder: inout CommitBuilderState
  ) -> Bool? {
    guard node.cacheToken != 0,
      reusedSubtreeRoots.contains(node.id),
      !skipReusedPayloads || lastEmittedCachedSubtreeRoots.contains(node.id),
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
      lastRects.removeValue(forKey: hiddenID)
    }
    if !skipReusedPayloads {
      builder.targets.append(contentsOf: cached.targets)
      builder.nodes.append(contentsOf: cached.nodes)
      builder.hitEntries.append(contentsOf: cached.hitEntries)
    }
    return cached.rootVisible
  }

  internal func enterCollectFrame(
    node: NodeDescriptor,
    parentID: NodeID?,
    context: SubtreeCollectContext,
    isMaskChild: Bool,
    scale: Float,
    allowCache: Bool,
    recordingRootIndex: inout Int?,
    stackCount: Int,
    emittedNodeIDs: inout Set<NodeID>,
    directVisibleIDs: inout Set<NodeID>,
    into builder: inout CommitBuilderState
  ) -> CollectFrame? {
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
      lastRects.removeValue(forKey: node.id)
    } else {
      lastRects[node.id] = absRect
    }
    let isRecordingRoot =
      !isHiddenByCustom && allowCache && recordingRootIndex == nil && node.cacheToken != 0
    let targetsStart = builder.targets.count
    let nodesStart = builder.nodes.count
    let hitsStart = builder.hitEntries.count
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
      isRecordingRoot: isRecordingRoot, targetsStart: targetsStart, nodesStart: nodesStart,
      hitsStart: hitsStart, imagesStart: imagesStart, startAtlasEvictions: startAtlasEvictions,
      recordKey: recordKey
    )
    frame.hasLiveOffsetOrOpacity =
      (node.visual.liveOffset != nil || node.visual.liveOpacity != nil
        || node.visual.liveScale != nil || node.visual.liveRotation != nil
        || node.visual.liveCornerRadii != nil || node.visual.liveBlur != nil
        || node.visual.effectSpec != nil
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
    let sliceNodes = Array(builder.nodes[finished.nodesStart...])
    let entry = CollectSubtreeCacheEntry(
      key: storedKey,
      rootVisible: finished.node.style.display != .none,
      visibleNodeIDs: sliceNodes.map(\.nodeID),
      hiddenCustomNodeIDs: finished.recordedHiddenCustomNodeIDs,
      targets: Array(builder.targets[finished.targetsStart...]),
      nodes: sliceNodes,
      hitEntries: Array(builder.hitEntries[finished.hitsStart...])
    )
    collectSubtreeCache[finished.node.id] = entry
    recordedSubtreeEntries[finished.node.id] = entry
  }
}
