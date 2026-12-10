import SerenaCore
import SerenaLayout
import SerenaText
import Synchronization

extension AppSession {
  internal func reportMemoryGauges() {
    let retainedBytes =
      layoutStore.estimatedArenaBytes
      &+ UInt64(snapshotMetaByLayoutSlot.capacity) &* UInt64(MemoryLayout<SnapshotNodeMeta?>.stride)
      &+ UInt64(nodeIDByLayoutSlot.capacity) &* UInt64(MemoryLayout<NodeID?>.stride)
      &+ UInt64(textByLayoutID.count) &* UInt64(MemoryLayout<CachedTextSpec>.stride)
    let glyphBytes = UInt64(max(textSystem.atlas.bytesUsed, 0))
    let imgBytes = currentImageAtlasBytes()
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

  /// Measures the natural layout content size of the most recently committed root tree along any
  /// unconstrained axes (`fitWidth` / `fitHeight`), restoring the viewport-constrained layout
  /// immediately afterward so retained rects remain untouched.
  public func measureNaturalContentSize(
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
    let probeViewport = SIMD2<Float>(
      fitWidth ? .infinity : safeW,
      fitHeight ? .infinity : safeH
    )
    computeCommitLayout(rootLayoutID: rootLayoutID, viewport: probeViewport)
    let measured = layoutStore.layout(of: rootLayoutID)
    if needsTempStyle {
      layoutStore.setStyle(root.style, for: rootLayoutID)
    }
    computeCommitLayout(rootLayoutID: rootLayoutID, viewport: SIMD2(safeW, safeH))
    let outW = measured.width.isFinite ? max(measured.width, 0.0) : safeW
    let outH = measured.height.isFinite ? max(measured.height, 0.0) : safeH
    return SIMD2(fitWidth ? outW : safeW, fitHeight ? outH : safeH)
  }
}
