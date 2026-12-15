import SerenaCore
import SerenaLayout

extension SubtreeReconcileCache {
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
    speculativeNodeIDs: Set<NodeID> = [],
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)? = nil,
    layoutStore: inout LayoutStore,
    reconcileDescriptor: (NodeDescriptor, inout LayoutStore) -> LayoutNodeID,
    reconcileMaskWrapper: (NodeID, [LayoutNodeID], inout LayoutStore) -> LayoutNodeID?,
    pruneRemoved: ([NodeID], inout LayoutStore) -> Void
  ) -> (outcome: ReconcileOutcome, lifecycleDiff: CommitLifecycleDiff) {
    var reusedSubtreeRoots: Set<NodeID> = []
    var visitedDirectNodeIDs: Set<NodeID> = []
    var visitedDirectPreOrder: [NodeID] = []
    var newSubtreeEntries: [RetainedSubtreeReconcileEntry] = []
    var hadDuplicateNodeIDs = false

    let rootLayoutID: LayoutNodeID?
    if let reusedRoot = tryReuseReconcileSubtree(
      root, commitID: commitID, allowSkip: allowSkip, recordingActive: false,
      reusedSubtreeRoots: &reusedSubtreeRoots, visitedDirectNodeIDs: visitedDirectNodeIDs,
      layoutStore: &layoutStore
    ) {
      rootLayoutID = reusedRoot
    } else {
      rootLayoutID = walkReconcileTree(
        root, commitID: commitID, allowSkip: allowSkip,
        expandSkippedSubtree: expandSkippedSubtree,
        layoutStore: &layoutStore,
        reconcileDescriptor: reconcileDescriptor,
        reconcileMaskWrapper: reconcileMaskWrapper,
        reusedSubtreeRoots: &reusedSubtreeRoots,
        visitedDirectNodeIDs: &visitedDirectNodeIDs,
        visitedDirectPreOrder: &visitedDirectPreOrder,
        newSubtreeEntries: &newSubtreeEntries,
        hadDuplicateNodeIDs: &hadDuplicateNodeIDs
      )
    }

    if allowSkip
      && hasReusedSubtreeConflict(
        visitedDirectNodeIDs: visitedDirectNodeIDs,
        reusedSubtreeRoots: reusedSubtreeRoots,
        commitID: commitID
      )
    {
      return reconcileCommitTree(
        root, commitID: commitID, allowSkip: false,
        speculativeNodeIDs: speculativeNodeIDs.union(visitedDirectNodeIDs),
        expandSkippedSubtree: expandSkippedSubtree,
        layoutStore: &layoutStore,
        reconcileDescriptor: reconcileDescriptor,
        reconcileMaskWrapper: reconcileMaskWrapper,
        pruneRemoved: pruneRemoved
      )
    }

    let diff = finalizeReconcileBookkeeping(
      reusedSubtreeRoots: reusedSubtreeRoots,
      visitedDirectNodeIDs: visitedDirectNodeIDs,
      visitedDirectPreOrder: visitedDirectPreOrder,
      newSubtreeEntries: newSubtreeEntries,
      speculativeNodeIDs: speculativeNodeIDs,
      pruneRemoved: { pruneRemoved($0, &layoutStore) }
    )
    return (
      ReconcileOutcome(
        rootLayoutID: rootLayoutID,
        reusedSubtreeRoots: reusedSubtreeRoots,
        hadDuplicateNodeIDs: hadDuplicateNodeIDs || !allowSkip
      ),
      diff
    )
  }

  private func walkReconcileTree(
    _ root: NodeDescriptor,
    commitID: UInt64,
    allowSkip: Bool,
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)?,
    layoutStore: inout LayoutStore,
    reconcileDescriptor: (NodeDescriptor, inout LayoutStore) -> LayoutNodeID,
    reconcileMaskWrapper: (NodeID, [LayoutNodeID], inout LayoutStore) -> LayoutNodeID?,
    reusedSubtreeRoots: inout Set<NodeID>,
    visitedDirectNodeIDs: inout Set<NodeID>,
    visitedDirectPreOrder: inout [NodeID],
    newSubtreeEntries: inout [RetainedSubtreeReconcileEntry],
    hadDuplicateNodeIDs: inout Bool
  ) -> LayoutNodeID? {
    var recordingRootIndex: Int?
    guard
      let rootFrame = enterReconcileFrame(
        root, isMaskChild: false, expandSkippedSubtree: expandSkippedSubtree,
        layoutStore: &layoutStore, reconcileDescriptor: reconcileDescriptor,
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
          commitID: commitID, allowSkip: allowSkip, expandSkippedSubtree: expandSkippedSubtree,
          layoutStore: &layoutStore, reconcileDescriptor: reconcileDescriptor,
          recordingRootIndex: &recordingRootIndex, reusedSubtreeRoots: &reusedSubtreeRoots,
          visitedDirectNodeIDs: &visitedDirectNodeIDs,
          visitedDirectPreOrder: &visitedDirectPreOrder,
          hadDuplicateNodeIDs: &hadDuplicateNodeIDs, stack: &stack
        )
      } else if stack[topIdx].nextMaskIndex < stack[topIdx].node.maskDescriptor.count {
        let idx = stack[topIdx].nextMaskIndex
        stack[topIdx].nextMaskIndex = idx + 1
        stepReconcileChild(
          stack[topIdx].node.maskDescriptor[idx], isMaskChild: true, parentIdx: topIdx,
          commitID: commitID, allowSkip: allowSkip, expandSkippedSubtree: expandSkippedSubtree,
          layoutStore: &layoutStore, reconcileDescriptor: reconcileDescriptor,
          recordingRootIndex: &recordingRootIndex, reusedSubtreeRoots: &reusedSubtreeRoots,
          visitedDirectNodeIDs: &visitedDirectNodeIDs,
          visitedDirectPreOrder: &visitedDirectPreOrder,
          hadDuplicateNodeIDs: &hadDuplicateNodeIDs, stack: &stack
        )
      } else {
        finishReconcileFrame(
          stack.removeLast(), commitID: commitID, layoutStore: &layoutStore,
          reconcileMaskWrapper: reconcileMaskWrapper, recordingRootIndex: &recordingRootIndex,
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
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)?,
    layoutStore: inout LayoutStore,
    reconcileDescriptor: (NodeDescriptor, inout LayoutStore) -> LayoutNodeID,
    recordingRootIndex: inout Int?,
    reusedSubtreeRoots: inout Set<NodeID>,
    visitedDirectNodeIDs: inout Set<NodeID>,
    visitedDirectPreOrder: inout [NodeID],
    hadDuplicateNodeIDs: inout Bool,
    stack: inout [ReconcileFrame]
  ) {
    if let reused = tryReuseReconcileSubtree(
      child, commitID: commitID, allowSkip: allowSkip, recordingActive: recordingRootIndex != nil,
      reusedSubtreeRoots: &reusedSubtreeRoots, visitedDirectNodeIDs: visitedDirectNodeIDs,
      layoutStore: &layoutStore
    ) {
      if isMaskChild {
        stack[parentIdx].maskLayoutIDs.append(reused)
      } else {
        stack[parentIdx].childLayoutIDs.append(reused)
      }
      return
    }
    if let frame = enterReconcileFrame(
      child, isMaskChild: isMaskChild, expandSkippedSubtree: expandSkippedSubtree,
      layoutStore: &layoutStore, reconcileDescriptor: reconcileDescriptor,
      recordingRootIndex: &recordingRootIndex, stackCount: stack.count,
      visitedDirectNodeIDs: &visitedDirectNodeIDs, visitedDirectPreOrder: &visitedDirectPreOrder,
      hadDuplicateNodeIDs: &hadDuplicateNodeIDs
    ) {
      if let recIdx = recordingRootIndex, !frame.isRecordingRoot {
        stack[recIdx].recordedNodeIDs.append(frame.node.id)
        if frame.node.customLayout?.cacheKey == 0 {
          stack[recIdx].recordedUnkeyedCustomLayoutIDs.append(frame.layoutID)
        }
      }
      stack.append(frame)
    } else if let recIdx = recordingRootIndex {
      stack[recIdx].recordingCacheable = false
    }
  }

  private func enterReconcileFrame(
    _ rawNode: NodeDescriptor,
    isMaskChild: Bool,
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)?,
    layoutStore: inout LayoutStore,
    reconcileDescriptor: (NodeDescriptor, inout LayoutStore) -> LayoutNodeID,
    recordingRootIndex: inout Int?,
    stackCount: Int,
    visitedDirectNodeIDs: inout Set<NodeID>,
    visitedDirectPreOrder: inout [NodeID],
    hadDuplicateNodeIDs: inout Bool
  ) -> ReconcileFrame? {
    let node: NodeDescriptor =
      if rawNode.cacheToken != 0 && rawNode.children.isEmpty && rawNode.maskDescriptor.isEmpty,
        let expanded = expandSkippedSubtree?(rawNode.id, rawNode.cacheToken)
      {
        expanded
      } else {
        rawNode
      }
    guard visitedDirectNodeIDs.insert(node.id).inserted else {
      hadDuplicateNodeIDs = true
      return nil
    }
    visitedDirectPreOrder.append(node.id)
    let layoutID = reconcileDescriptor(node, &layoutStore)
    let isRecordingRoot = (recordingRootIndex == nil && node.cacheToken != 0)
    var frame = ReconcileFrame(
      node: node, layoutID: layoutID, isMaskChild: isMaskChild, isRecordingRoot: isRecordingRoot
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
    layoutStore: inout LayoutStore,
    reconcileMaskWrapper: (NodeID, [LayoutNodeID], inout LayoutStore) -> LayoutNodeID?,
    recordingRootIndex: inout Int?,
    newSubtreeEntries: inout [RetainedSubtreeReconcileEntry],
    stack: inout [ReconcileFrame]
  ) {
    var childLayoutIDs = finished.childLayoutIDs
    if let wrapperID = reconcileMaskWrapper(
      finished.node.id, finished.maskLayoutIDs, &layoutStore
    ) {
      childLayoutIDs.append(wrapperID)
    }
    layoutStore.setChildren(childLayoutIDs, for: finished.layoutID)
    if finished.isRecordingRoot {
      recordingRootIndex = nil
      if finished.recordingCacheable {
        newSubtreeEntries.append(
          RetainedSubtreeReconcileEntry(
            token: finished.node.cacheToken, rootNodeID: finished.node.id,
            rootLayoutID: finished.layoutID, subtreeNodeIDs: finished.recordedNodeIDs,
            unkeyedCustomLayoutIDs: finished.recordedUnkeyedCustomLayoutIDs,
            lastCommitID: commitID, reconcileEpoch: reconcileEpoch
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
