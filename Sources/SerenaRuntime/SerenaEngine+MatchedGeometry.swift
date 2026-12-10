public import SerenaCore
import SerenaLayout
public import SerenaMotion
import SerenaText

extension AppSession {
  /// Synchronously reconciles layout and produces a `consuming`-ready full `SceneCommit` without
  /// sending it to `pipeline` yet.
  public func buildCommit(
    root: NodeDescriptor,
    viewport: SIMD2<Float>,
    scale: Float = 1.0,
    at timestamp: Double,
    clearColor overrideClearColor: Color? = nil,
    animateInsertions: Bool? = nil,
    lowerMs: Double? = nil,
    commitExitAnimation: MotionAnimationSpec? = nil,
    commitCompletionTokens: [UInt64] = [],
    matchedGeometryLinks: [NodeID: MatchedGeometryFollowerLink] = [:],
    isScrollRemount: Bool = false
  ) -> SceneCommit {
    lastPipelineAppliedCommitID = 0
    return buildCommitInternal(
      root: root,
      viewport: viewport,
      scale: scale,
      at: timestamp,
      clearColor: overrideClearColor,
      animateInsertions: animateInsertions,
      lowerMs: lowerMs,
      commitExitAnimation: commitExitAnimation,
      commitCompletionTokens: commitCompletionTokens,
      matchedGeometryLinks: matchedGeometryLinks,
      allowIncrementalDelta: false,
      isScrollRemount: isScrollRemount
    )
  }

  /// Reconciles layout and produces a `SceneCommit` eligible for O(dirty) incremental application
  /// when transferred immediately to `pipeline.applyIfMatchingBase(_:)`.
  package func buildCommitForPipeline(
    root: NodeDescriptor,
    viewport: SIMD2<Float>,
    scale: Float = 1.0,
    at timestamp: Double,
    clearColor overrideClearColor: Color? = nil,
    animateInsertions: Bool? = nil,
    lowerMs: Double? = nil,
    commitExitAnimation: MotionAnimationSpec? = nil,
    commitCompletionTokens: [UInt64] = [],
    matchedGeometryLinks: [NodeID: MatchedGeometryFollowerLink] = [:],
    isScrollRemount: Bool = false,
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)? = nil
  ) -> SceneCommit {
    buildCommitInternal(
      root: root,
      viewport: viewport,
      scale: scale,
      at: timestamp,
      clearColor: overrideClearColor,
      animateInsertions: animateInsertions,
      lowerMs: lowerMs,
      commitExitAnimation: commitExitAnimation,
      commitCompletionTokens: commitCompletionTokens,
      matchedGeometryLinks: matchedGeometryLinks,
      allowIncrementalDelta: true,
      isScrollRemount: isScrollRemount,
      expandSkippedSubtree: expandSkippedSubtree
    )
  }

  package func markPipelineCommitApplied(_ commitID: UInt64) {
    lastPipelineAppliedCommitID = commitID
  }

  private func buildCommitInternal(
    root: NodeDescriptor,
    viewport: SIMD2<Float>,
    scale: Float,
    at timestamp: Double,
    clearColor overrideClearColor: Color?,
    animateInsertions: Bool?,
    lowerMs: Double?,
    commitExitAnimation: MotionAnimationSpec?,
    commitCompletionTokens: [UInt64],
    matchedGeometryLinks: [NodeID: MatchedGeometryFollowerLink],
    allowIncrementalDelta: Bool,
    isScrollRemount: Bool = false,
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)? = nil
  ) -> SceneCommit {
    let isFirstCommit = commitCount == 0
    let previousCommitID = commitCount
    commitCount &+= 1
    let commitID = commitCount
    let safeScale = SceneCommit.sanitizeScale(scale)
    let safeViewport = SceneCommit.sanitizeViewport(viewport)
    let safeTimestamp = SceneCommit.sanitizeTimestamp(timestamp, fallback: lastCommitTimestamp)
    lastCommitTimestamp = safeTimestamp
    let resolvedClear = overrideClearColor ?? clearColor
    let shouldAnimateInsertions = animateInsertions ?? !isFirstCommit
    let resolvedLowerMs = lowerMs.map(FrameProfileSample.sanitizeDuration) ?? pendingLowerMs
    pendingLowerMs = 0.0
    let (reconcile, layoutMs, matchedChanged) = runReconcileAndLayoutPass(
      root: root,
      commitID: commitID,
      viewport: safeViewport,
      matchedGeometryLinks: matchedGeometryLinks,
      expandSkippedSubtree: expandSkippedSubtree
    )
    let canDelta =
      allowIncrementalDelta && !isFirstCommit && lastPipelineAppliedCommitID == previousCommitID
      && !reconcile.hadDuplicateNodeIDs && !reconcile.reusedSubtreeRoots.isEmpty
      && matchedGeometryLinks.isEmpty && !matchedChanged
    let effectiveScrollRemount =
      isScrollRemount && !isFirstCommit && matchedGeometryLinks.isEmpty && !matchedChanged
    let context = LastCommitContext(
      timestamp: safeTimestamp,
      viewport: safeViewport,
      scale: safeScale,
      clearColor: resolvedClear,
      animateInsertions: shouldAnimateInsertions,
      lowerMs: resolvedLowerMs,
      layoutMs: layoutMs,
      reusedSubtreeRoots: reconcile.reusedSubtreeRoots,
      hadDuplicateNodeIDs: reconcile.hadDuplicateNodeIDs,
      commitExitAnimation: commitExitAnimation,
      commitCompletionTokens: commitCompletionTokens
    )
    lastRootMeta = (id: root.id, role: root.role, style: root.style)
    lastCommitContext = context
    cachedSnapshot = nil
    return assembleSceneCommit(
      root: root,
      commitID: commitID,
      previousCommitID: previousCommitID,
      context: context,
      skipReusedPayloads: canDelta,
      isScrollRemount: effectiveScrollRemount,
      forceFullAtlasSnapshot: false,
      expandSkippedSubtree: expandSkippedSubtree
    )
  }

  private func runReconcileAndLayoutPass(
    root: NodeDescriptor,
    commitID: UInt64,
    viewport: SIMD2<Float>,
    matchedGeometryLinks: [NodeID: MatchedGeometryFollowerLink],
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)?
  ) -> (reconcile: ReconcileOutcome, layoutMs: Double, matchedChanged: Bool) {
    let layoutStart = FrameProfilerClock.now()
    let reconcile = reconcileCommitTree(
      root, commitID: commitID, expandSkippedSubtree: expandSkippedSubtree
    )
    textSystem.atlas.beginFrame()
    let prevMatchedEpoch = matchedGeometryEpoch
    if let rootLayoutID = reconcile.rootLayoutID {
      computeCommitLayout(rootLayoutID: rootLayoutID, viewport: viewport)
      resolveMatchedGeometryFollowers(
        rootLayoutID: rootLayoutID,
        viewport: viewport,
        links: matchedGeometryLinks,
        reusedSubtreeRoots: reconcile.reusedSubtreeRoots
      )
    } else if !resolvedMatchedFollowerOffsets.isEmpty || !matchedFollowerOriginalSizes.isEmpty {
      resolvedMatchedFollowerOffsets.removeAll(keepingCapacity: true)
      matchedFollowerOriginalSizes.removeAll(keepingCapacity: true)
      matchedGeometryEpoch &+= 1
    }
    let layoutMs = FrameProfilerClock.elapsedMs(since: layoutStart)
    return (reconcile, layoutMs, matchedGeometryEpoch != prevMatchedEpoch)
  }

  /// Re-emits a full, self-contained `SceneCommit` from `root` with full glyph and image atlas
  /// snapshots, without re-running reconciliation or clobbering `lastLifecycleDiff`. Used when
  /// `RenderPipeline.applyIfMatchingBase(_:)` rejects an incremental delta.
  package func buildFullResyncCommit(root: NodeDescriptor) -> SceneCommit {
    lastPipelineAppliedCommitID = 0
    commitCount &+= 1
    let commitID = commitCount
    for rootID in activeReconcileSubtreeRoots {
      retainedReconcileSubtrees[rootID]?.lastCommitID = commitID
    }
    guard let context = lastCommitContext else {
      lastCommitKind = .full
      return SceneCommit(
        commitID: commitID,
        kind: .full,
        timestamp: lastCommitTimestamp,
        viewport: SIMD2(1, 1),
        scale: 1.0,
        clearColor: clearColor,
        animateInsertions: false,
        targets: [],
        nodes: [],
        atlasGlyphPages: [],
        atlasRevision: atlasRevision,
        atlasImagePages: nil,
        outlineStore: nil,
        hitEntries: []
      )
    }
    return assembleSceneCommit(
      root: root,
      commitID: commitID,
      previousCommitID: 0,
      context: context,
      skipReusedPayloads: false,
      isScrollRemount: false,
      forceFullAtlasSnapshot: true
    )
  }

  /// Synchronously resolves same-commit `matchedGeometryEffect(isSource: false)` sizes and
  /// position offsets immediately after `computeCommitLayout`, eliminating the 1-frame retry snap.
  internal func resolveMatchedGeometryFollowers(
    rootLayoutID: LayoutNodeID,
    viewport: SIMD2<Float>,
    links: [NodeID: MatchedGeometryFollowerLink],
    reusedSubtreeRoots: Set<NodeID>
  ) {
    let previousOffsets = resolvedMatchedFollowerOffsets
    resolvedMatchedFollowerOffsets.removeAll(keepingCapacity: true)
    guard !links.isEmpty || !matchedFollowerOriginalSizes.isEmpty else {
      if !previousOffsets.isEmpty { matchedGeometryEpoch &+= 1 }
      return
    }

    var needsRelayout = restoreUnmatchedFollowerSizes(links: links)
    var geometryChanged = needsRelayout
    if applyMatchedFollowerSizes(links: links, reusedSubtreeRoots: reusedSubtreeRoots) {
      needsRelayout = true
      geometryChanged = true
    }
    if needsRelayout {
      computeCommitLayout(rootLayoutID: rootLayoutID, viewport: viewport)
    }

    for (followerID, link) in links where link.matchesPosition {
      guard let srcLayoutID = layoutIDByNodeID[link.sourceNodeID],
        let folLayoutID = layoutIDByNodeID[followerID]
      else {
        continue
      }
      let srcRect = layoutStore.absoluteLayout(of: srcLayoutID)
      let folRect = layoutStore.absoluteLayout(of: folLayoutID)
      let srcAnchorX = srcRect.x + link.anchor.x * srcRect.width
      let srcAnchorY = srcRect.y + link.anchor.y * srcRect.height
      let folAnchorX = folRect.x + link.anchor.x * folRect.width
      let folAnchorY = folRect.y + link.anchor.y * folRect.height
      let dx = srcAnchorX - folAnchorX
      let dy = srcAnchorY - folAnchorY
      if dx.isFinite && dy.isFinite {
        resolvedMatchedFollowerOffsets[followerID] = SIMD2(dx, dy)
      }
    }

    if geometryChanged || resolvedMatchedFollowerOffsets != previousOffsets {
      matchedGeometryEpoch &+= 1
    }
  }

  private func restoreUnmatchedFollowerSizes(
    links: [NodeID: MatchedGeometryFollowerLink]
  ) -> Bool {
    guard !matchedFollowerOriginalSizes.isEmpty else { return false }
    var restoredAny = false
    for followerID in Array(matchedFollowerOriginalSizes.keys) {
      let stillSizeMatched: Bool =
        if let link = links[followerID], link.matchesSize,
          layoutIDByNodeID[link.sourceNodeID] != nil
        {
          true
        } else {
          false
        }
      guard !stillSizeMatched else { continue }
      let original = matchedFollowerOriginalSizes.removeValue(forKey: followerID)
      guard let original,
        let folLayoutID = layoutIDByNodeID[followerID],
        var style = layoutStore.style(of: folLayoutID)
      else {
        continue
      }
      if style.width != original.width || style.height != original.height {
        style.width = original.width
        style.height = original.height
        layoutStore.setStyle(style, for: folLayoutID)
        restoredAny = true
      }
    }
    return restoredAny
  }

  private func applyMatchedFollowerSizes(
    links: [NodeID: MatchedGeometryFollowerLink],
    reusedSubtreeRoots: Set<NodeID>
  ) -> Bool {
    var mutatedAny = false
    for (followerID, link) in links where link.matchesSize {
      guard let srcLayoutID = layoutIDByNodeID[link.sourceNodeID],
        let folLayoutID = layoutIDByNodeID[followerID],
        var updatedStyle = layoutStore.style(of: folLayoutID)
      else {
        continue
      }
      let ownerRoot = ownerSubtreeByNodeID[followerID]
      let wasReused = ownerRoot.map { reusedSubtreeRoots.contains($0) } ?? false
      if !wasReused || matchedFollowerOriginalSizes[followerID] == nil {
        matchedFollowerOriginalSizes[followerID] = (updatedStyle.width, updatedStyle.height)
      }
      let srcRect = layoutStore.absoluteLayout(of: srcLayoutID)
      let folRect = layoutStore.absoluteLayout(of: folLayoutID)
      let targetW = max(srcRect.width, 0)
      let targetH = max(srcRect.height, 0)
      if abs(folRect.width - targetW) > 0.25 || abs(folRect.height - targetH) > 0.25 {
        updatedStyle.width = .points(targetW)
        updatedStyle.height = .points(targetH)
        layoutStore.setStyle(updatedStyle, for: folLayoutID)
        mutatedAny = true
      }
    }
    return mutatedAny
  }
}
