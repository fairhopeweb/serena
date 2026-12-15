package import SerenaCore
package import SerenaLayout
package import SerenaMotion
import SerenaRender
package import SerenaText
import Synchronization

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

extension AppSession {
  // MARK: - Font, Text Hit-Test, Selection, & Metrics Public Delegation

  package func registerFont(_ face: SFNTFontFace) {
    textEmitter.textSystem.registerFont(face)
    invalidateFontDependentState()
  }

  package func registerFallbackFont(_ face: SFNTFontFace) {
    textEmitter.textSystem.registerFallbackFont(face)
    invalidateFontDependentState()
  }

  package var fontResolutionPolicy: FontResolutionPolicy {
    get { textEmitter.textSystem.fontResolutionPolicy }
    set {
      guard textEmitter.textSystem.fontResolutionPolicy != newValue else { return }
      textEmitter.textSystem.fontResolutionPolicy = newValue
      invalidateFontDependentState()
    }
  }

  package var systemFontCatalog: SystemFontCatalog {
    get { textEmitter.textSystem.systemFontCatalog }
    set {
      guard textEmitter.textSystem.systemFontCatalog !== newValue else { return }
      textEmitter.textSystem.systemFontCatalog = newValue
      invalidateFontDependentState()
    }
  }

  package var preferredLocale: String? {
    get { textEmitter.textSystem.preferredLocale }
    set {
      guard textEmitter.textSystem.preferredLocale != newValue else { return }
      textEmitter.textSystem.preferredLocale = newValue
      invalidateFontDependentState()
    }
  }

  package func drainPendingSystemFontLoads() -> [FontLoadTicket] {
    textEmitter.textSystem.drainPendingSystemFontLoads()
  }

  @discardableResult
  package func completeSystemFontLoad(_ ticket: FontLoadTicket, face: SFNTFontFace?) -> Bool {
    let needsCommit = textEmitter.textSystem.completeSystemFontLoad(ticket, face: face)
    if needsCommit { invalidateFontDependentState() }
    return needsCommit
  }

  @discardableResult
  package func setReadOnlySelectionHighlights(
    _ highlights: [NodeID: (range: Range<Int>, color: Color)]
  ) -> Bool {
    textEmitter.setReadOnlySelectionHighlights(highlights)
  }

  @discardableResult
  package func clearReadOnlySelectionHighlights() -> Bool {
    textEmitter.clearReadOnlySelectionHighlights()
  }

  package func committedText(for nodeID: NodeID) -> String? {
    textEmitter.retainedTextSpec(for: nodeID, layoutIDByNodeID: layoutIDByNodeID)?.text
  }

  package func textContentOrigin(for nodeID: NodeID) -> SIMD2<Float>? {
    guard let rect = lastLayoutRect(for: nodeID) else { return nil }
    guard let layoutID = layoutNodeID(for: nodeID), let style = layoutStore.style(of: layoutID)
    else {
      return SIMD2(rect.x, rect.y)
    }
    let insetX =
      style.layoutDirection.isRTL
      ? (Self.finiteNonNegative(style.padding.trailing)
        + Self.finiteNonNegative(style.border.trailing))
      : (Self.finiteNonNegative(style.padding.leading)
        + Self.finiteNonNegative(style.border.leading))
    let insetY =
      Self.finiteNonNegative(style.padding.top) + Self.finiteNonNegative(style.border.top)
    return SIMD2(rect.x + insetX, rect.y + insetY)
  }

  package func hitTestTextCharacter(nodeID: NodeID, localPoint: SIMD2<Float>) -> Int? {
    textEmitter.hitTestTextCharacter(
      nodeID: nodeID, localPoint: localPoint, layoutIDByNodeID: layoutIDByNodeID,
      layoutStore: layoutStore, lastLayoutRect: lastLayoutRect(for: nodeID)
    )
  }

  package func hitTestText(nodeID: NodeID, localPoint: SIMD2<Float>) -> TextCaret? {
    textEmitter.hitTestText(
      nodeID: nodeID, localPoint: localPoint, layoutIDByNodeID: layoutIDByNodeID,
      layoutStore: layoutStore, lastLayoutRect: lastLayoutRect(for: nodeID)
    )
  }

  package func textCaretRect(
    nodeID: NodeID,
    byteOffset: Int,
    caretWidth: Float = 1.5
  ) -> LayoutRect? {
    textEmitter.textCaretRect(
      nodeID: nodeID, byteOffset: byteOffset, caretWidth: caretWidth,
      layoutIDByNodeID: layoutIDByNodeID, layoutStore: layoutStore,
      lastLayoutRect: lastLayoutRect(for: nodeID)
    )
  }

  package func textSelectionRects(nodeID: NodeID, range: Range<Int>) -> [LayoutRect] {
    textEmitter.textSelectionRects(
      nodeID: nodeID, range: range, layoutIDByNodeID: layoutIDByNodeID,
      layoutStore: layoutStore, lastLayoutRect: lastLayoutRect(for: nodeID)
    )
  }

  package func textLineRange(nodeID: NodeID, caret: TextCaret) -> Range<Int>? {
    textEmitter.textLineRange(
      nodeID: nodeID, caret: caret, layoutIDByNodeID: layoutIDByNodeID,
      layoutStore: layoutStore, lastLayoutRect: lastLayoutRect(for: nodeID)
    )
  }

  package func textWordRange(nodeID: NodeID, byteOffset: Int) -> Range<Int>? {
    textEmitter.textWordRange(
      nodeID: nodeID, byteOffset: byteOffset, layoutIDByNodeID: layoutIDByNodeID
    )
  }

  package func measureNaturalContentSize(
    fitWidth: Bool,
    fitHeight: Bool,
    constrainedTo viewport: SIMD2<Float>
  ) -> SIMD2<Float>? {
    guard fitWidth || fitHeight,
      let root = lastRootMeta,
      let rootLayoutID = layoutIDByNodeID[root.id]
    else {
      return nil
    }
    let safeW = viewport.x.isFinite ? max(viewport.x, 0.0) : 0.0
    let safeH = viewport.y.isFinite ? max(viewport.y, 0.0) : 0.0
    let needsTempStyle =
      root.role == "window"
      && ((fitWidth && root.style.width != .auto) || (fitHeight && root.style.height != .auto))
    if needsTempStyle {
      var relaxed = root.style
      if fitWidth { relaxed.width = .auto }
      if fitHeight { relaxed.height = .auto }
      layoutStore.setStyle(relaxed, for: rootLayoutID)
    }
    let probeViewport = SIMD2<Float>(fitWidth ? .infinity : safeW, fitHeight ? .infinity : safeH)
    computeCommitLayout(rootLayoutID: rootLayoutID, viewport: probeViewport)
    let measured = layoutStore.layout(of: rootLayoutID)
    if needsTempStyle { layoutStore.setStyle(root.style, for: rootLayoutID) }
    computeCommitLayout(rootLayoutID: rootLayoutID, viewport: SIMD2(safeW, safeH))
    let outW = measured.width.isFinite ? max(measured.width, 0.0) : safeW
    let outH = measured.height.isFinite ? max(measured.height, 0.0) : safeH
    return SIMD2(fitWidth ? outW : safeW, fitHeight ? outH : safeH)
  }
}

extension AppSession {
  /// Work performed by the most recent layout pass, independent of scene delta assembly.
  package var lastLayoutStats: LayoutPassStats { layoutStore.lastLayoutStats }

  // MARK: - Commit Building

  package func buildCommit(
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
    subtreeCache.markPipelineCommitApplied(0)
    return buildCommitInternal(
      root: root, viewport: viewport, scale: scale, at: timestamp,
      clearColor: overrideClearColor, animateInsertions: animateInsertions,
      lowerMs: lowerMs, commitExitAnimation: commitExitAnimation,
      commitCompletionTokens: commitCompletionTokens,
      matchedGeometryLinks: matchedGeometryLinks, allowIncrementalDelta: false,
      isScrollRemount: isScrollRemount
    )
  }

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
      root: root, viewport: viewport, scale: scale, at: timestamp,
      clearColor: overrideClearColor, animateInsertions: animateInsertions,
      lowerMs: lowerMs, commitExitAnimation: commitExitAnimation,
      commitCompletionTokens: commitCompletionTokens,
      matchedGeometryLinks: matchedGeometryLinks, allowIncrementalDelta: true,
      isScrollRemount: isScrollRemount, expandSkippedSubtree: expandSkippedSubtree
    )
  }

  package func markPipelineCommitApplied(_ commitID: UInt64) {
    subtreeCache.markPipelineCommitApplied(commitID)
  }

  package func buildFullResyncCommit(root: NodeDescriptor) -> SceneCommit {
    subtreeCache.markPipelineCommitApplied(0)
    commitCount &+= 1
    let commitID = commitCount
    subtreeCache.stampActiveRootsCommitID(commitID)
    guard let context = lastCommitContext else {
      lastCommitKind = .full
      return SceneCommit(
        commitID: commitID, kind: .full, timestamp: lastCommitTimestamp,
        viewport: SIMD2(1, 1), scale: 1.0, clearColor: clearColor,
        animateInsertions: false, targets: [], nodes: [],
        atlasGlyphPages: [], atlasRevision: textEmitter.atlasRevision,
        atlasImagePages: nil, outlineStore: nil, hitEntries: []
      )
    }
    return assembleSceneCommit(
      root: root, commitID: commitID, previousCommitID: 0, context: context,
      skipReusedPayloads: false, isScrollRemount: false, forceFullAtlasSnapshot: true
    )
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
    syncRegisteredFonts()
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
      root: root, commitID: commitID, viewport: safeViewport,
      matchedGeometryLinks: matchedGeometryLinks, expandSkippedSubtree: expandSkippedSubtree
    )
    let canDelta =
      allowIncrementalDelta && !isFirstCommit
      && subtreeCache.lastPipelineAppliedCommitID == previousCommitID
      && !reconcile.hadDuplicateNodeIDs && !reconcile.reusedSubtreeRoots.isEmpty
      && matchedGeometryLinks.isEmpty && !matchedChanged
    let effectiveScrollRemount =
      isScrollRemount && !isFirstCommit && matchedGeometryLinks.isEmpty && !matchedChanged
    let context = LastCommitContext(
      timestamp: safeTimestamp, viewport: safeViewport, scale: safeScale,
      clearColor: resolvedClear, animateInsertions: shouldAnimateInsertions,
      lowerMs: resolvedLowerMs, layoutMs: layoutMs,
      reusedSubtreeRoots: reconcile.reusedSubtreeRoots,
      hadDuplicateNodeIDs: reconcile.hadDuplicateNodeIDs,
      commitExitAnimation: commitExitAnimation, commitCompletionTokens: commitCompletionTokens
    )
    lastRootMeta = (id: root.id, role: root.role, style: root.style)
    lastCommitContext = context
    cachedSnapshot = nil
    return assembleSceneCommit(
      root: root, commitID: commitID, previousCommitID: previousCommitID, context: context,
      skipReusedPayloads: canDelta, isScrollRemount: effectiveScrollRemount,
      forceFullAtlasSnapshot: false, expandSkippedSubtree: expandSkippedSubtree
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
    textEmitter.beginAtlasFrame()
    let prevMatchedEpoch = matchedGeometry.epoch
    if let rootLayoutID = reconcile.rootLayoutID {
      if reconcile.hadDuplicateNodeIDs || lastCommitContext?.hadDuplicateNodeIDs == true {
        layoutStore.invalidateAll()
      }
      computeCommitLayout(rootLayoutID: rootLayoutID, viewport: viewport)
      matchedGeometry.resolve(
        links: matchedGeometryLinks,
        reusedSubtreeRoots: reconcile.reusedSubtreeRoots,
        ownerSubtreeByNodeID: subtreeCache.ownerSubtreeByNodeID,
        layoutIDByNodeID: layoutIDByNodeID,
        layoutStore: &layoutStore,
        relayout: { store in
          self.computeCommitLayout(rootLayoutID: rootLayoutID, viewport: viewport, in: &store)
        }
      )
    } else {
      matchedGeometry.clearWhenEmptyRoot()
    }
    let layoutMs = FrameProfilerClock.elapsedMs(since: layoutStart)
    return (reconcile, layoutMs, matchedGeometry.epoch != prevMatchedEpoch)
  }

  @discardableResult
  package func syncRegisteredFonts() -> Bool {
    // Read-only measurement may already have synchronized the shaper. Retained layout
    // and scene caches must still process the same registry revision exactly once.
    _ = textEmitter.textSystem.syncRegisteredFonts()
    let generation = textEmitter.textSystem.registeredGeneration
    guard appliedFontGeneration != generation else { return false }
    appliedFontGeneration = generation
    invalidateFontDependentState()
    return true
  }

  internal func invalidateFontDependentState() {
    textEmitter.markAllTextNodesDirty(in: &layoutStore)
    subtreeCache.invalidateAllForFontChange()
  }

  internal func reportMemoryGauges() {
    let retainedBytes =
      layoutStore.estimatedArenaBytes
      &+ UInt64(snapshotMetaByLayoutSlot.capacity) &* UInt64(MemoryLayout<SnapshotNodeMeta?>.stride)
      &+ UInt64(nodeIDByLayoutSlot.capacity) &* UInt64(MemoryLayout<NodeID?>.stride)
      &+ textEmitter.estimatedRetainedTextSpecBytes
    let glyphBytes = textEmitter.glyphAtlasBytes
    let imgBytes = imageManager.currentAtlasBytes()
    let prev = reportedGauges.withLock { current -> ReportedGauges in
      let old = current
      current = ReportedGauges(
        retainedTrees: retainedBytes, glyphAtlas: glyphBytes, imageAtlas: imgBytes
      )
      return old
    }
    MemoryRegistry.shared.update(.retainedTrees, from: prev.retainedTrees, to: retainedBytes)
    MemoryRegistry.shared.update(.glyphAtlas, from: prev.glyphAtlas, to: glyphBytes)
    MemoryRegistry.shared.update(.imageAtlas, from: prev.imageAtlas, to: imgBytes)
  }
}
