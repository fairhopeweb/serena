import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

extension RenderPipeline {
  /// Applies `commit` on `@RenderActor`, returning `false` without mutating state if an
  /// incremental delta commit's base commit ID no longer matches `latestCommitID`.
  package func applyIfMatchingBase(_ commit: consuming SceneCommit) -> Bool {
    if let baseID = commit.incrementalBaseCommitID, baseID != latestCommitID {
      return false
    }
    _ = apply(commit)
    return true
  }

  internal func applyIncrementalCommit(_ commit: consuming SceneCommit) -> UInt64 {
    let safeViewport = SceneCommit.sanitizeViewport(commit.viewport)
    let safeScale = SceneCommit.sanitizeScale(commit.scale)
    let safeTimestamp = SceneCommit.sanitizeTimestamp(
      commit.timestamp, fallback: lastTimestamp ?? 0.0
    )
    latestCommitID = commit.commitID
    viewport = safeViewport
    scale = safeScale
    clearColor = commit.clearColor
    pendingLowerMs = commit.lowerMs
    pendingLayoutMs = commit.layoutMs

    syncBackendResources(
      clearColor: commit.clearColor,
      glyphPages: commit.atlasGlyphPages,
      atlasRevision: commit.atlasRevision,
      imagePages: commit.atlasImagePages,
      outlineStore: commit.outlineStore,
      outlineStoreGeneration: commit.outlineStoreGeneration
    )
    syncMotionTraceHeaderIfNeeded()

    rootNodeID = commit.incrementalRootNodeID
    committedOrderValid = false

    let removedIDs = commit.removedNodeIDs
    for id in removedIDs {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
      committedNodeIDs.remove(id)
    }
    for id in exitingNodeIDs {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
    }
    for id in scrollStates.keys {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
    }

    for payload in commit.nodes {
      let id = payload.nodeID
      committedNodeIDs.insert(id)
      payloadsByID[id] = payload
      reconcileScrollState(for: id, spec: payload.scrollSpec)
    }
    syncLiveWakeBindingsIfNeeded()

    let removedMotionIDs: [MotionNodeID] =
      removedIDs.isEmpty ? [] : removedIDs.map(\.motionID)
    motionScene.commitDelta(
      updatedTargets: commit.targets,
      removedIDs: removedMotionIDs,
      at: safeTimestamp,
      animateInsertions: commit.animateInsertions,
      exitAnimation: commit.commitExitAnimation,
      completionTokens: commit.commitCompletionTokens
    )
    reconcileLoopAttachments(
      commit.loopAttachments,
      isIncremental: true,
      updatedNodeIDs: commit.nodes.map(\.nodeID),
      removedNodeIDs: removedIDs,
      at: safeTimestamp
    )
    _ = motionScene.drainExitedNodes()

    reconcileIncrementalExiting(removedIDs: removedIDs)
    hitEntriesNeedRebuild = true
    return DedicatedThreadExecutor.currentThreadNumericID()
  }

  private func reconcileIncrementalExiting(removedIDs: [NodeID]) {
    if motionScene.exitingCount == 0 {
      exitingNodeIDs.removeAll(keepingCapacity: true)
      if !removedIDs.isEmpty {
        var removedAny = false
        for id in removedIDs where !committedNodeIDs.contains(id) {
          if payloadsByID.removeValue(forKey: id) != nil {
            removedAny = true
          }
          removeScrollState(for: id)
          lastPresentedByID.removeValue(forKey: id)
        }
        if removedAny {
          syncLiveWakeBindingsIfNeeded()
        }
      }
      return
    }
    var nextExiting: [NodeID] = []
    var seen: Set<NodeID> = []
    for candidate in removedIDs where !committedNodeIDs.contains(candidate) {
      guard seen.insert(candidate).inserted,
        motionScene.phase(of: candidate.motionID) == .exiting,
        payloadsByID[candidate] != nil
      else {
        continue
      }
      nextExiting.append(candidate)
    }
    for candidate in exitingNodeIDs where !committedNodeIDs.contains(candidate) {
      guard seen.insert(candidate).inserted,
        motionScene.phase(of: candidate.motionID) == .exiting,
        payloadsByID[candidate] != nil
      else {
        continue
      }
      nextExiting.append(candidate)
    }
    exitingNodeIDs = nextExiting
    pruneUnreachablePayloads()
  }

  internal func rebuildCommittedHitEntriesIfNeeded() {
    guard hitEntriesNeedRebuild else { return }
    hitEntriesNeedRebuild = false
    latestHitEntries.removeAll(keepingCapacity: true)
    guard let rootID = rootNodeID else { return }
    let viewportClip = LayoutRect(x: 0, y: 0, width: viewport.x, height: viewport.y)
    var visited: Set<NodeID> = []
    var stack: [(id: NodeID, context: SubtreeCollectContext)] = [
      (rootID, .root(clip: viewportClip))
    ]
    while let current = stack.popLast() {
      guard visited.insert(current.id).inserted,
        let payload = payloadsByID[current.id]
      else {
        continue
      }
      let resolved = resolveHitContext(for: payload, context: current.context)
      if resolved.emitHit {
        latestHitEntries.append(
          HitEntry(
            nodeID: payload.nodeID,
            key: payload.key,
            role: payload.role,
            label: payload.label,
            rect: resolved.hitRect,
            clipRect: resolved.hitClip,
            instanceRange: 0..<0,
            provenance: payload.provenance,
            transform: resolved.hitTransform,
            ancestorClips: resolved.hitAncestorClips
          )
        )
      }
      if !payload.maskChildIDs.isEmpty {
        var maskCtx = resolved.childContext
        maskCtx.allowsHitTesting = false
        maskCtx.inheritedOpacity = 1.0
        for maskID in payload.maskChildIDs.reversed() {
          stack.append((maskID, maskCtx))
        }
      }
      for childID in payload.childIDs.reversed() {
        stack.append((childID, resolved.childContext))
      }
    }
  }

  private func resolveHitContext(
    for payload: PresentedNodePayload,
    context: SubtreeCollectContext
  ) -> (
    hitRect: LayoutRect,
    hitClip: LayoutRect,
    hitTransform: HitTransform,
    hitAncestorClips: [HitClip],
    emitHit: Bool,
    childContext: SubtreeCollectContext
  ) {
    let visual = payload.visual
    let absRect = payload.layoutRect
    let rawOffset = context.inheritedOffset + visual.combinedOffset
    let effectiveOffset = SIMD2<Float>(
      rawOffset.x.isFinite ? rawOffset.x : 0,
      rawOffset.y.isFinite ? rawOffset.y : 0
    )
    let effectiveHidden = context.isVisuallyHidden || visual.isVisuallyHidden
    let effectiveAllowsHit = context.allowsHitTesting && visual.allowsHitTesting
    let baseOpacity: Float = visual.opacity.isFinite ? min(max(visual.opacity, 0.0), 1.0) : 1.0
    let liveOpacity: Float =
      visual.liveOpacity.map { l in
        let v = l.value
        return v.isFinite ? min(max(v, 0.0), 1.0) : 1.0
      } ?? 1.0
    let effectiveOpacity = context.inheritedOpacity * min(max(baseOpacity * liveOpacity, 0.0), 1.0)
    let hx = absRect.x + effectiveOffset.x
    let hy = absRect.y + effectiveOffset.y
    let hitRect = LayoutRect(
      x: hx.isFinite ? hx : absRect.x,
      y: hy.isFinite ? hy : absRect.y,
      width: absRect.width,
      height: absRect.height
    )
    let scaleVec = visual.scale
    let isDegenerate = abs(scaleVec.x) <= 1e-5 || abs(scaleVec.y) <= 1e-5
    let scalePivot = SIMD2<Float>(
      hitRect.x + visual.scaleAnchor.x * hitRect.width,
      hitRect.y + visual.scaleAnchor.y * hitRect.height
    )
    let rotPivot = SIMD2<Float>(
      hitRect.x + visual.rotationAnchor.x * hitRect.width,
      hitRect.y + visual.rotationAnchor.y * hitRect.height
    )
    let localTransform = HitTransform.nodeTransform(
      scale: scaleVec, scalePivot: scalePivot,
      rotation: visual.rotationRadians, rotationPivot: rotPivot
    )
    let hasTransform = !localTransform.isIdentity
    let nodeTransform = context.transform.concatenating(localTransform)
    let nodeAncestorClips: [HitClip] =
      hasTransform
      ? (context.ancestorClips
        + [HitClip(rect: context.inheritedClip, transform: context.transform)])
      : context.ancestorClips
    let hitClip = hasTransform ? Self.unclippedLayoutRect : context.inheritedClip
    let emitHit =
      !context.hiddenByDisplayNone && !effectiveHidden && !isDegenerate && effectiveAllowsHit
      && (effectiveOpacity > 0.001 || visual.contentShapeRect)
    let clipsChildren =
      visual.clipToBounds || payload.scrollSpec != nil
      || !visual.clipShapePrimitives.isEmpty || !payload.maskChildIDs.isEmpty
    let childClip = clipsChildren ? AppSession.intersectRect(hitClip, hitRect) : hitClip
    let childContext = SubtreeCollectContext(
      inheritedClip: childClip,
      inheritedOffset: effectiveOffset,
      inheritedOpacity: effectiveOpacity,
      hiddenByDisplayNone: context.hiddenByDisplayNone || isDegenerate,
      isVisuallyHidden: effectiveHidden,
      allowsHitTesting: effectiveAllowsHit,
      transform: nodeTransform,
      ancestorClips: nodeAncestorClips
    )
    return (hitRect, hitClip, nodeTransform, nodeAncestorClips, emitHit, childContext)
  }
}

extension RenderPipeline {
  internal func snapshotRemovedAndActiveNodesBeforeCommit(
    previousOrder: [NodeID],
    previousExiting: [NodeID]
  ) {
    for id in previousOrder where !committedNodeIDs.contains(id) {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
    }
    for id in previousExiting {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
    }
    for id in scrollStates.keys {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
    }
  }

  internal func updateCommittedPayloads(_ nodes: [PresentedNodePayload]) {
    rootNodeID = nodes.first?.nodeID
    committedOrder.removeAll(keepingCapacity: true)
    committedOrder.reserveCapacity(nodes.count)
    committedNodeIDs.removeAll(keepingCapacity: true)
    committedNodeIDs.reserveCapacity(nodes.count)
    if payloadsByID.capacity < nodes.count {
      payloadsByID.reserveCapacity(nodes.count)
    }

    for payload in nodes {
      let id = payload.nodeID
      committedOrder.append(id)
      committedNodeIDs.insert(id)
      payloadsByID[id] = payload
      reconcileScrollState(for: id, spec: payload.scrollSpec)
    }
    syncLiveWakeBindingsIfNeeded()
  }

  internal func rebuildExitingOrder(previousOrder: [NodeID], previousExiting: [NodeID]) {
    guard motionScene.exitingCount > 0 else {
      exitingNodeIDs.removeAll(keepingCapacity: true)
      pruneUnreachablePayloads()
      return
    }
    var nextExiting: [NodeID] = []
    var seen: Set<NodeID> = []
    for candidate in previousOrder {
      guard !committedNodeIDs.contains(candidate),
        seen.insert(candidate).inserted,
        motionScene.phase(of: candidate.motionID) == .exiting,
        payloadsByID[candidate] != nil
      else {
        continue
      }
      nextExiting.append(candidate)
    }
    for candidate in previousExiting {
      guard !committedNodeIDs.contains(candidate),
        seen.insert(candidate).inserted,
        motionScene.phase(of: candidate.motionID) == .exiting,
        payloadsByID[candidate] != nil
      else {
        continue
      }
      nextExiting.append(candidate)
    }
    exitingNodeIDs = nextExiting
    pruneUnreachablePayloads()
  }

  internal func removeUnmountedNodes(_ exited: [MotionNodeID]) {
    guard !exited.isEmpty else {
      return
    }
    for mid in exited {
      activeLoopNodeIDs.remove(mid)
    }
    let removedSet = Set(exited.map { NodeID($0.rawValue) })
    exitingNodeIDs.removeAll { removedSet.contains($0) }
    pruneUnreachablePayloads()
  }

  internal func pruneUnreachablePayloads() {
    if exitingNodeIDs.isEmpty && payloadsByID.count == committedNodeIDs.count {
      return
    }
    var retained = committedNodeIDs
    var stack = exitingNodeIDs
    while let current = stack.popLast() {
      guard retained.insert(current).inserted else {
        continue
      }
      if let payload = payloadsByID[current] {
        for childID in payload.childIDs where !retained.contains(childID) {
          stack.append(childID)
        }
        for maskID in payload.maskChildIDs where !retained.contains(maskID) {
          stack.append(maskID)
        }
      }
    }
    let stalePayloads = payloadsByID.keys.filter { !retained.contains($0) }
    for id in stalePayloads {
      payloadsByID.removeValue(forKey: id)
      removeScrollState(for: id)
      lastPresentedByID.removeValue(forKey: id)
      activeLoopNodeIDs.remove(id.motionID)
    }
    if !stalePayloads.isEmpty {
      syncLiveWakeBindingsIfNeeded()
    }
  }
}
