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
  let targets: [SceneTargetNode]
  let nodes: [PresentedNodePayload]
  let hitEntries: [HitEntry]
}

internal struct CollectOutcome {
  let skippedAnySubtree: Bool
  let rootVisibleID: NodeID?
  let removedVisibleNodeIDs: [NodeID]
}

extension AppSession {
  internal static func rectBitPattern(_ rect: LayoutRect) -> SIMD4<UInt32> {
    SIMD4(
      rect.x.bitPattern,
      rect.y.bitPattern,
      rect.width.bitPattern,
      rect.height.bitPattern
    )
  }

  internal func makeCollectCacheKey(
    node: NodeDescriptor,
    parentID: NodeID?,
    isMaskChild: Bool,
    absRect: LayoutRect,
    context: SubtreeCollectContext,
    scale: Float
  ) -> CollectSubtreeCacheKey {
    CollectSubtreeCacheKey(
      token: node.cacheToken,
      parentID: parentID,
      isMaskChild: isMaskChild,
      rootRectBits: Self.rectBitPattern(absRect),
      inheritedClipBits: Self.rectBitPattern(context.inheritedClip),
      inheritedOffsetBits: SIMD2(
        context.inheritedOffset.x.bitPattern,
        context.inheritedOffset.y.bitPattern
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
      textRegistryGeneration: textSystem.registryGeneration,
      glyphAtlasGeneration: textSystem.atlas.generation,
      reconcileEpoch: reconcileEpoch,
      selectionHighlightEpoch: selectionHighlightEpoch,
      hiddenCustomEpoch: hiddenCustomEpoch,
      matchedGeometryEpoch: matchedGeometryEpoch
    )
  }

  private struct ReconcileFrame {
    let node: NodeDescriptor
    let layoutID: LayoutNodeID
    let isMaskChild: Bool
    let isRecordingRoot: Bool
    var nextChildIndex: Int = 0
    var nextMaskIndex: Int = 0
    var childLayoutIDs: [LayoutNodeID] = []
    var maskLayoutIDs: [LayoutNodeID] = []
    var recordedNodeIDs: [NodeID] = []
    var recordedUnkeyedCustomLayoutIDs: [LayoutNodeID] = []
    var recordingCacheable: Bool = true
  }

  internal func reconcileCommitTree(
    _ root: NodeDescriptor,
    commitID: UInt64,
    allowSkip: Bool = true,
    speculativeNodeIDs: Set<NodeID> = []
  ) -> ReconcileOutcome {
    var reusedSubtreeRoots: Set<NodeID> = []
    var visitedDirectNodeIDs: Set<NodeID> = []
    var visitedDirectPreOrder: [NodeID] = []
    var newSubtreeEntries: [RetainedSubtreeReconcileEntry] = []
    var hadDuplicateNodeIDs = false

    let rootLayoutID: LayoutNodeID?
    if let reusedRoot = tryReuseCachedSubtree(
      root, commitID: commitID, allowSkip: allowSkip, recordingActive: false,
      reusedSubtreeRoots: &reusedSubtreeRoots, visitedDirectNodeIDs: visitedDirectNodeIDs
    ) {
      rootLayoutID = reusedRoot
    } else {
      rootLayoutID = walkReconcileTree(
        root, commitID: commitID, allowSkip: allowSkip,
        reusedSubtreeRoots: &reusedSubtreeRoots,
        visitedDirectNodeIDs: &visitedDirectNodeIDs,
        visitedDirectPreOrder: &visitedDirectPreOrder,
        newSubtreeEntries: &newSubtreeEntries,
        hadDuplicateNodeIDs: &hadDuplicateNodeIDs
      )
    }

    if allowSkip && !reusedSubtreeRoots.isEmpty {
      for id in visitedDirectNodeIDs {
        if let owner = ownerSubtreeByNodeID[id], reusedSubtreeRoots.contains(owner) {
          for reusedID in reusedSubtreeRoots {
            retainedReconcileSubtrees[reusedID]?.lastCommitID = commitID &- 1
          }
          return reconcileCommitTree(
            root, commitID: commitID, allowSkip: false,
            speculativeNodeIDs: visitedDirectNodeIDs
          )
        }
      }
    }

    finalizeReconcileBookkeeping(
      reusedSubtreeRoots: reusedSubtreeRoots,
      visitedDirectNodeIDs: visitedDirectNodeIDs,
      visitedDirectPreOrder: visitedDirectPreOrder,
      newSubtreeEntries: newSubtreeEntries,
      speculativeNodeIDs: speculativeNodeIDs
    )
    return ReconcileOutcome(
      rootLayoutID: rootLayoutID,
      reusedSubtreeRoots: reusedSubtreeRoots,
      hadDuplicateNodeIDs: hadDuplicateNodeIDs || !allowSkip
    )
  }

  private func walkReconcileTree(
    _ root: NodeDescriptor,
    commitID: UInt64,
    allowSkip: Bool,
    reusedSubtreeRoots: inout Set<NodeID>,
    visitedDirectNodeIDs: inout Set<NodeID>,
    visitedDirectPreOrder: inout [NodeID],
    newSubtreeEntries: inout [RetainedSubtreeReconcileEntry],
    hadDuplicateNodeIDs: inout Bool
  ) -> LayoutNodeID? {
    var recordingRootIndex: Int?
    guard
      let rootFrame = enterReconcileFrame(
        root, isMaskChild: false,
        recordingRootIndex: &recordingRootIndex, stackCount: 0,
        visitedDirectNodeIDs: &visitedDirectNodeIDs,
        visitedDirectPreOrder: &visitedDirectPreOrder,
        hadDuplicateNodeIDs: &hadDuplicateNodeIDs
      )
    else {
      return nil
    }
    let rootLayoutID = rootFrame.layoutID
    var stack: [ReconcileFrame] = [rootFrame]
    while !stack.isEmpty {
      let topIdx = stack.count - 1
      if stack[topIdx].nextChildIndex < stack[topIdx].node.children.count {
        let idx = stack[topIdx].nextChildIndex
        stack[topIdx].nextChildIndex = idx + 1
        stepReconcileChild(
          stack[topIdx].node.children[idx], isMaskChild: false, parentIdx: topIdx,
          commitID: commitID, allowSkip: allowSkip, recordingRootIndex: &recordingRootIndex,
          reusedSubtreeRoots: &reusedSubtreeRoots, visitedDirectNodeIDs: &visitedDirectNodeIDs,
          visitedDirectPreOrder: &visitedDirectPreOrder,
          hadDuplicateNodeIDs: &hadDuplicateNodeIDs, stack: &stack
        )
      } else if stack[topIdx].nextMaskIndex < stack[topIdx].node.maskDescriptor.count {
        let idx = stack[topIdx].nextMaskIndex
        stack[topIdx].nextMaskIndex = idx + 1
        stepReconcileChild(
          stack[topIdx].node.maskDescriptor[idx], isMaskChild: true, parentIdx: topIdx,
          commitID: commitID, allowSkip: allowSkip, recordingRootIndex: &recordingRootIndex,
          reusedSubtreeRoots: &reusedSubtreeRoots, visitedDirectNodeIDs: &visitedDirectNodeIDs,
          visitedDirectPreOrder: &visitedDirectPreOrder,
          hadDuplicateNodeIDs: &hadDuplicateNodeIDs, stack: &stack
        )
      } else {
        finishReconcileFrame(
          stack.removeLast(), commitID: commitID,
          recordingRootIndex: &recordingRootIndex,
          newSubtreeEntries: &newSubtreeEntries, stack: &stack
        )
      }
    }
    return rootLayoutID
  }

  private func stepReconcileChild(
    _ child: NodeDescriptor,
    isMaskChild: Bool,
    parentIdx: Int,
    commitID: UInt64,
    allowSkip: Bool,
    recordingRootIndex: inout Int?,
    reusedSubtreeRoots: inout Set<NodeID>,
    visitedDirectNodeIDs: inout Set<NodeID>,
    visitedDirectPreOrder: inout [NodeID],
    hadDuplicateNodeIDs: inout Bool,
    stack: inout [ReconcileFrame]
  ) {
    if let reused = tryReuseCachedSubtree(
      child, commitID: commitID, allowSkip: allowSkip,
      recordingActive: recordingRootIndex != nil,
      reusedSubtreeRoots: &reusedSubtreeRoots,
      visitedDirectNodeIDs: visitedDirectNodeIDs
    ) {
      if isMaskChild {
        stack[parentIdx].maskLayoutIDs.append(reused)
      } else {
        stack[parentIdx].childLayoutIDs.append(reused)
      }
      return
    }
    if let frame = enterReconcileFrame(
      child, isMaskChild: isMaskChild,
      recordingRootIndex: &recordingRootIndex, stackCount: stack.count,
      visitedDirectNodeIDs: &visitedDirectNodeIDs,
      visitedDirectPreOrder: &visitedDirectPreOrder,
      hadDuplicateNodeIDs: &hadDuplicateNodeIDs
    ) {
      if let recIdx = recordingRootIndex, !frame.isRecordingRoot {
        stack[recIdx].recordedNodeIDs.append(child.id)
        if child.customLayout?.cacheKey == 0 {
          stack[recIdx].recordedUnkeyedCustomLayoutIDs.append(frame.layoutID)
        }
      }
      stack.append(frame)
    } else if let recIdx = recordingRootIndex {
      stack[recIdx].recordingCacheable = false
    }
  }

  private func tryReuseCachedSubtree(
    _ node: NodeDescriptor,
    commitID: UInt64,
    allowSkip: Bool,
    recordingActive: Bool,
    reusedSubtreeRoots: inout Set<NodeID>,
    visitedDirectNodeIDs: Set<NodeID>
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

  private func enterReconcileFrame(
    _ node: NodeDescriptor,
    isMaskChild: Bool,
    recordingRootIndex: inout Int?,
    stackCount: Int,
    visitedDirectNodeIDs: inout Set<NodeID>,
    visitedDirectPreOrder: inout [NodeID],
    hadDuplicateNodeIDs: inout Bool
  ) -> ReconcileFrame? {
    guard visitedDirectNodeIDs.insert(node.id).inserted else {
      hadDuplicateNodeIDs = true
      return nil
    }
    visitedDirectPreOrder.append(node.id)
    let layoutID = reconcileSingleDescriptor(node)
    let isRecordingRoot = (recordingRootIndex == nil && node.cacheToken != 0)
    var frame = ReconcileFrame(
      node: node,
      layoutID: layoutID,
      isMaskChild: isMaskChild,
      isRecordingRoot: isRecordingRoot
    )
    if isRecordingRoot {
      recordingRootIndex = stackCount
      frame.recordedNodeIDs.append(node.id)
      if node.customLayout?.cacheKey == 0 {
        frame.recordedUnkeyedCustomLayoutIDs.append(layoutID)
      }
    }
    frame.childLayoutIDs.reserveCapacity(
      node.children.count + (node.maskDescriptor.isEmpty ? 0 : 1)
    )
    frame.maskLayoutIDs.reserveCapacity(node.maskDescriptor.count)
    return frame
  }

  private func finishReconcileFrame(
    _ finished: ReconcileFrame,
    commitID: UInt64,
    recordingRootIndex: inout Int?,
    newSubtreeEntries: inout [RetainedSubtreeReconcileEntry],
    stack: inout [ReconcileFrame]
  ) {
    var childLayoutIDs = finished.childLayoutIDs
    if let wrapperID = reconcileMaskWrapper(
      for: finished.node.id, maskLayoutIDs: finished.maskLayoutIDs
    ) {
      childLayoutIDs.append(wrapperID)
    }
    layoutStore.setChildren(childLayoutIDs, for: finished.layoutID)
    if finished.isRecordingRoot {
      recordingRootIndex = nil
      if finished.recordingCacheable {
        newSubtreeEntries.append(
          RetainedSubtreeReconcileEntry(
            token: finished.node.cacheToken,
            rootNodeID: finished.node.id,
            rootLayoutID: finished.layoutID,
            subtreeNodeIDs: finished.recordedNodeIDs,
            unkeyedCustomLayoutIDs: finished.recordedUnkeyedCustomLayoutIDs,
            lastCommitID: commitID,
            reconcileEpoch: reconcileEpoch
          )
        )
      }
    }
    if !stack.isEmpty {
      let parentIdx = stack.count - 1
      if finished.isMaskChild {
        stack[parentIdx].maskLayoutIDs.append(finished.layoutID)
      } else {
        stack[parentIdx].childLayoutIDs.append(finished.layoutID)
      }
    }
  }
}

extension AppSession {
  internal func finalizeReconcileBookkeeping(
    reusedSubtreeRoots: Set<NodeID>,
    visitedDirectNodeIDs: Set<NodeID>,
    visitedDirectPreOrder: [NodeID],
    newSubtreeEntries: [RetainedSubtreeReconcileEntry],
    speculativeNodeIDs: Set<NodeID>
  ) {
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
    lastLifecycleDiff = CommitLifecycleDiff(mounted: mounted, unmounted: unmounted)
    pruneRemovedNodes(removing: unmounted)
    if !speculativeNodeIDs.isEmpty {
      let orphaned = Array(
        speculativeNodeIDs.filter {
          !visitedDirectNodeIDs.contains($0) && !prevNonReused.contains($0)
        }
      )
      if !orphaned.isEmpty {
        pruneRemovedNodes(removing: orphaned)
      }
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
  }
}

extension AppSession {
  private struct SnapshotFrame {
    let node: NodeDescriptor
    let layoutID: LayoutNodeID
    let absRect: LayoutRect
    let isMaskChild: Bool
    var nextChildIndex: Int = 0
    var nextMaskIndex: Int = 0
    var childSnapshots: [RuntimeNodeSnapshot] = []
  }

  internal func buildSnapshot(from root: NodeDescriptor) -> RuntimeNodeSnapshot? {
    var seen: Set<NodeID> = []
    guard
      let rootFrame = enterSnapshotFrame(node: root, isMaskChild: false, seen: &seen)
    else {
      return nil
    }
    var stack: [SnapshotFrame] = [rootFrame]
    var rootSnapshot: RuntimeNodeSnapshot?
    while !stack.isEmpty {
      let topIdx = stack.count - 1
      if stack[topIdx].nextChildIndex < stack[topIdx].node.children.count {
        let idx = stack[topIdx].nextChildIndex
        stack[topIdx].nextChildIndex = idx + 1
        let child = stack[topIdx].node.children[idx]
        if let frame = enterSnapshotFrame(node: child, isMaskChild: false, seen: &seen) {
          stack.append(frame)
        }
      } else if stack[topIdx].nextMaskIndex < stack[topIdx].node.maskDescriptor.count {
        let idx = stack[topIdx].nextMaskIndex
        stack[topIdx].nextMaskIndex = idx + 1
        let maskChild = stack[topIdx].node.maskDescriptor[idx]
        if let frame = enterSnapshotFrame(node: maskChild, isMaskChild: true, seen: &seen) {
          stack.append(frame)
        }
      } else {
        let finished = stack.removeLast()
        let snap = RuntimeNodeSnapshot(
          nodeID: finished.node.id,
          layoutNodeID: finished.layoutID,
          key: finished.node.key,
          role: finished.node.role,
          label: finished.node.label,
          text: finished.node.text?.0,
          rect: finished.absRect,
          provenance: finished.node.provenance,
          scrollEnabled: finished.node.scrollEnabled,
          children: finished.childSnapshots
        )
        if stack.isEmpty {
          rootSnapshot = snap
        } else if !finished.isMaskChild {
          stack[stack.count - 1].childSnapshots.append(snap)
        }
      }
    }
    return rootSnapshot
  }

  private func enterSnapshotFrame(
    node: NodeDescriptor,
    isMaskChild: Bool,
    seen: inout Set<NodeID>
  ) -> SnapshotFrame? {
    guard seen.insert(node.id).inserted else { return nil }
    let layoutID = layoutIDByNodeID[node.id] ?? LayoutNodeID(rawValue: 0)
    let absRect = lastRects[node.id] ?? .zero
    var frame = SnapshotFrame(
      node: node, layoutID: layoutID, absRect: absRect, isMaskChild: isMaskChild
    )
    frame.childSnapshots.reserveCapacity(node.children.count)
    return frame
  }
}
