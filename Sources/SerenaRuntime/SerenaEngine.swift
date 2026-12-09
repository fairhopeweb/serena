public import SerenaCore
public import SerenaImage
public import SerenaLayout
import SerenaMotion
import SerenaRef
public import SerenaText

/// Deterministic mount/unmount node ID transitions computed on each `AppSession` commit.
public struct CommitLifecycleDiff: Sendable, Equatable {
  /// Newly mounted node IDs in deterministic pre-order traversal order.
  public let mounted: [NodeID]
  /// Newly unmounted node IDs sorted ascending by `rawValue`.
  public let unmounted: [NodeID]

  public init(mounted: [NodeID], unmounted: [NodeID]) {
    self.mounted = mounted
    self.unmounted = unmounted
  }
}

internal struct CachedTextSpec: Equatable {
  let text: String
  let style: TextStyle
  let spans: [TextSpan]
}

internal enum CommitImageTarget {
  case nodeBackground
  case canvasPrimitive(index: Int)
  case clipShapePrimitive(index: Int)
}

internal struct CommitImageRecord {
  let payloadIndex: Int
  let target: CommitImageTarget
  let image: NodeImage
  let allocation: ImageAtlasAllocation?
}

internal struct CommitBuilderState {
  var targets: [SceneTargetNode] = []
  var nodes: [PresentedNodePayload] = []
  var hitEntries: [HitEntry] = []
  var imageRecords: [CommitImageRecord] = []
}

/// `@AppActor`-isolated application session owning retained layout (`LayoutStore`), text shaping
/// and glyph caching (`TextSystem`), layout explanations, and linear `SceneCommit` production.
@AppActor
public final class AppSession {
  public let pipeline: RenderPipeline
  public private(set) var commitCount: UInt64 = 0
  public private(set) var lastLifecycleDiff = CommitLifecycleDiff(mounted: [], unmounted: [])
  public var clearColor: Color
  public var glyphRenderMode: GlyphRenderMode

  internal var layoutStore: LayoutStore
  internal var textSystem: TextSystem
  internal var imageAtlas: ImageAtlas?
  internal let imageAtlasPageSize: Int
  internal let imageAtlasMaxBytes: Int
  internal var lastImageAtlasGeneration: UInt64 = 0
  internal var lastImageAtlasPageCount = 0
  internal var hasUploadedImageAtlas = false
  internal var lastStandaloneImageKeys: [ImageKey] = []
  internal var layoutIDByNodeID: [NodeID: LayoutNodeID] = [:]
  internal var maskWrapperLayoutIDByNodeID: [NodeID: LayoutNodeID] = [:]
  private var lastMountedNodeIDs: Set<NodeID> = []
  private var gridTemplateNodeIDs: Set<NodeID> = []
  internal var previousTextByNodeID: [NodeID: CachedTextSpec] = [:]
  internal var lastRects: [NodeID: LayoutRect] = [:]
  private var lastSnapshot: RuntimeNodeSnapshot?
  private var lastCommitTimestamp: Double = 0.0
  private var atlasRevision: UInt64 = 0
  private var lastAtlasRasterizedCount = 0
  private var lastAtlasGeneration: UInt64 = 0
  internal var pendingLowerMs = 0.0

  public init(
    pipeline: RenderPipeline,
    clearColor: Color = .black,
    glyphRenderMode: GlyphRenderMode = .atlasR8,
    textCacheBudget: TextCacheBudget = TextCacheBudget(),
    imageAtlasPageSize: Int = ImageAtlas.defaultPageSize,
    imageAtlasMaxBytes: Int = ImageAtlas.defaultMaxBytes
  ) {
    self.pipeline = pipeline
    self.clearColor = clearColor
    self.glyphRenderMode = glyphRenderMode
    self.layoutStore = LayoutStore(capacity: 64)
    self.textSystem = TextSystem(cacheBudget: textCacheBudget)
    self.imageAtlas = nil
    self.imageAtlasPageSize = min(max(imageAtlasPageSize, 4), Self.maxImageDimension)
    self.imageAtlasMaxBytes = max(imageAtlasMaxBytes, 64)
  }

  /// Convenience factory spinning up a `RenderPipeline` on `@RenderActor` and binding a new
  /// `AppSession` on `@AppActor`.
  public static func start(
    width: Int = 800,
    height: Int = 600,
    clearColor: Color = .black,
    preferNativeWebGPU: Bool = true,
    glyphRenderMode: GlyphRenderMode = .atlasR8,
    traceLaunch: String = "serena",
    traceHz: Double = 120.0,
    imageAtlasPageSize: Int = ImageAtlas.defaultPageSize,
    imageAtlasMaxBytes: Int = ImageAtlas.defaultMaxBytes
  ) async -> AppSession {
    let pipeline = await RenderPipeline(
      width: width,
      height: height,
      clearColor: clearColor,
      preferNativeWebGPU: preferNativeWebGPU,
      traceLaunch: traceLaunch,
      traceHz: traceHz
    )
    return AppSession(
      pipeline: pipeline,
      clearColor: clearColor,
      glyphRenderMode: glyphRenderMode,
      imageAtlasPageSize: imageAtlasPageSize,
      imageAtlasMaxBytes: imageAtlasMaxBytes
    )
  }

  /// Registers an additional font face on the owned `TextSystem` and dirties retained text nodes
  /// so the next commit re-measures text leaves against the updated font set.
  public func registerFont(_ face: any FontFace) {
    textSystem.registerFont(face)
    for nodeID in previousTextByNodeID.keys {
      if let layoutID = layoutIDByNodeID[nodeID] {
        layoutStore.markDirty(layoutID)
      }
    }
    previousTextByNodeID.removeAll(keepingCapacity: true)
  }

  /// Current two-tier Shape & Rewrap cache telemetry.
  public var textCacheStats: TextCacheStats {
    textSystem.stats
  }

  /// Number of live nodes currently retained in `LayoutStore`.
  public var liveLayoutNodeCount: Int {
    layoutStore.liveNodeCount
  }

  /// Returns the layout arena handle associated with `nodeID`, if mounted.
  public func layoutNodeID(for nodeID: NodeID) -> LayoutNodeID? {
    layoutIDByNodeID[nodeID]
  }

  /// Returns a structured `LayoutExplanation` describing why `nodeID` received its rect.
  public func explainLayout(for nodeID: NodeID) -> LayoutExplanation? {
    guard let layoutID = layoutIDByNodeID[nodeID] else {
      return nil
    }
    return layoutStore.explain(node: layoutID)
  }

  /// Returns the most recently committed absolute layout rect for `nodeID` in logical points.
  public func lastLayoutRect(for nodeID: NodeID) -> LayoutRect? {
    lastRects[nodeID]
  }

  /// Returns the structured node tree summary from the most recent commit, with `SourceProvenance`.
  public func snapshot() -> RuntimeNodeSnapshot? {
    lastSnapshot
  }

  /// Reconciles `root` in `LayoutStore`, measures text leaves via `TextSystem.measure`, constructs
  /// a linear `SceneCommit`, and transfers it (`consuming`) to `@RenderActor`.
  @discardableResult
  public func commit(
    root: NodeDescriptor,
    viewport: SIMD2<Float>,
    scale: Float = 1.0,
    at timestamp: Double,
    clearColor overrideClearColor: Color? = nil,
    animateInsertions: Bool? = nil,
    lowerMs: Double? = nil
  ) async -> UInt64 {
    let sceneCommit = buildCommit(
      root: root,
      viewport: viewport,
      scale: scale,
      at: timestamp,
      clearColor: overrideClearColor,
      animateInsertions: animateInsertions,
      lowerMs: lowerMs
    )
    let id = sceneCommit.commitID
    await pipeline.apply(sceneCommit)
    return id
  }

  /// Synchronously reconciles layout and produces a `consuming`-ready `SceneCommit` without
  /// sending it to `pipeline` yet.
  public func buildCommit(
    root: NodeDescriptor,
    viewport: SIMD2<Float>,
    scale: Float = 1.0,
    at timestamp: Double,
    clearColor overrideClearColor: Color? = nil,
    animateInsertions: Bool? = nil,
    lowerMs: Double? = nil
  ) -> SceneCommit {
    let isFirstCommit = commitCount == 0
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
    let layoutStart = FrameProfilerClock.now()
    var seenNodeIDs: Set<NodeID> = []
    var preOrderNodeIDs: [NodeID] = []
    var textByLayoutID: [LayoutNodeID: CachedTextSpec] = [:]
    let rootLayoutID = reconcileNode(
      root, seenNodeIDs: &seenNodeIDs, preOrderNodeIDs: &preOrderNodeIDs,
      textByLayoutID: &textByLayoutID
    )
    updateLifecycleDiff(preOrder: preOrderNodeIDs, seen: seenNodeIDs)
    pruneRemovedNodes(keeping: seenNodeIDs)
    textSystem.atlas.beginFrame()
    if let rootLayoutID {
      computeCommitLayout(
        rootLayoutID: rootLayoutID, viewport: safeViewport, textByLayoutID: textByLayoutID
      )
    }
    let layoutMs = FrameProfilerClock.elapsedMs(since: layoutStart)
    lastRects.removeAll(keepingCapacity: true)
    var builder = CommitBuilderState()
    var emittedNodeIDs: Set<NodeID> = []
    let viewportClip = LayoutRect(x: 0, y: 0, width: safeViewport.x, height: safeViewport.y)
    lastSnapshot = collectSubtree(
      node: root, parentID: nil, context: .root(clip: viewportClip), scale: safeScale,
      emittedNodeIDs: &emittedNodeIDs, into: &builder
    )

    let (glyphPages, revision) = snapshotAtlasIfChanged()
    let imagePages = finalizeCommitImages(in: &builder)
    let outlineSnapshot: WindfoilOutlineStore? =
      textSystem.outlineStore.records.isEmpty ? nil : textSystem.outlineStore

    return SceneCommit(
      commitID: commitID,
      timestamp: safeTimestamp,
      viewport: safeViewport,
      scale: safeScale,
      clearColor: resolvedClear,
      animateInsertions: shouldAnimateInsertions,
      targets: builder.targets,
      nodes: builder.nodes,
      atlasGlyphPages: glyphPages,
      atlasRevision: revision,
      atlasImagePages: imagePages,
      outlineStore: outlineSnapshot,
      hitEntries: builder.hitEntries,
      lowerMs: resolvedLowerMs,
      layoutMs: layoutMs
    )
  }
}

extension AppSession {
  private func snapshotAtlasIfChanged() -> ([GlyphPage], UInt64) {
    let currentRasterized = textSystem.atlas.rasterizedCount
    let currentGen = textSystem.atlas.generation
    guard currentRasterized > 0 else {
      return ([], atlasRevision)
    }
    if currentRasterized != lastAtlasRasterizedCount || currentGen != lastAtlasGeneration {
      atlasRevision &+= 1
      lastAtlasRasterizedCount = currentRasterized
      lastAtlasGeneration = currentGen
      return (textSystem.atlas.glyphPages(), atlasRevision)
    }
    return ([], atlasRevision)
  }

  private func computeCommitLayout(
    rootLayoutID: LayoutNodeID,
    viewport: SIMD2<Float>,
    textByLayoutID: [LayoutNodeID: CachedTextSpec]
  ) {
    layoutStore.computeLayout(
      root: rootLayoutID,
      availableWidth: viewport.x,
      availableHeight: viewport.y
    ) { layoutID, availableWidth, _ in
      guard let spec = textByLayoutID[layoutID] else {
        return .zero
      }
      if spec.spans.isEmpty {
        return textSystem.measure(text: spec.text, style: spec.style, maxWidth: availableWidth)
      }
      return textSystem.measure(
        text: spec.text,
        style: spec.style,
        maxWidth: availableWidth,
        spans: spec.spans
      )
    }
  }

  private func updateLifecycleDiff(preOrder: [NodeID], seen: Set<NodeID>) {
    let mounted = preOrder.filter { !lastMountedNodeIDs.contains($0) }
    let unmounted =
      lastMountedNodeIDs
      .filter { !seen.contains($0) }
      .sorted { $0.rawValue < $1.rawValue }
    lastMountedNodeIDs = seen
    lastLifecycleDiff = CommitLifecycleDiff(mounted: mounted, unmounted: unmounted)
  }

  private struct ReconcileFrame {
    let node: NodeDescriptor
    let layoutID: LayoutNodeID
    let isMaskChild: Bool
    var nextChildIndex: Int = 0
    var nextMaskIndex: Int = 0
    var childLayoutIDs: [LayoutNodeID] = []
    var maskLayoutIDs: [LayoutNodeID] = []
  }

  private func reconcileNode(
    _ root: NodeDescriptor,
    seenNodeIDs: inout Set<NodeID>,
    preOrderNodeIDs: inout [NodeID],
    textByLayoutID: inout [LayoutNodeID: CachedTextSpec]
  ) -> LayoutNodeID? {
    guard
      let rootFrame = enterReconcileFrame(
        root, isMaskChild: false,
        seenNodeIDs: &seenNodeIDs, preOrderNodeIDs: &preOrderNodeIDs,
        textByLayoutID: &textByLayoutID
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
        let child = stack[topIdx].node.children[idx]
        if let frame = enterReconcileFrame(
          child, isMaskChild: false,
          seenNodeIDs: &seenNodeIDs, preOrderNodeIDs: &preOrderNodeIDs,
          textByLayoutID: &textByLayoutID
        ) {
          stack.append(frame)
        }
      } else if stack[topIdx].nextMaskIndex < stack[topIdx].node.maskDescriptor.count {
        let idx = stack[topIdx].nextMaskIndex
        stack[topIdx].nextMaskIndex = idx + 1
        let maskChild = stack[topIdx].node.maskDescriptor[idx]
        if let frame = enterReconcileFrame(
          maskChild, isMaskChild: true,
          seenNodeIDs: &seenNodeIDs, preOrderNodeIDs: &preOrderNodeIDs,
          textByLayoutID: &textByLayoutID
        ) {
          stack.append(frame)
        }
      } else {
        var finished = stack.removeLast()
        if let wrapperID = reconcileMaskWrapper(
          for: finished.node.id, maskLayoutIDs: finished.maskLayoutIDs
        ) {
          finished.childLayoutIDs.append(wrapperID)
        }
        layoutStore.setChildren(finished.childLayoutIDs, for: finished.layoutID)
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
    return rootLayoutID
  }

  private func enterReconcileFrame(
    _ node: NodeDescriptor,
    isMaskChild: Bool,
    seenNodeIDs: inout Set<NodeID>,
    preOrderNodeIDs: inout [NodeID],
    textByLayoutID: inout [LayoutNodeID: CachedTextSpec]
  ) -> ReconcileFrame? {
    guard seenNodeIDs.insert(node.id).inserted else {
      return nil
    }
    preOrderNodeIDs.append(node.id)
    let layoutID: LayoutNodeID
    if let existing = layoutIDByNodeID[node.id] {
      layoutID = existing
      layoutStore.setStyle(node.style, for: layoutID)
    } else {
      layoutID = layoutStore.addNode(style: node.style)
      layoutIDByNodeID[node.id] = layoutID
    }
    if !node.gridColumns.isEmpty || !node.gridRows.isEmpty {
      layoutStore.setGridTemplate(columns: node.gridColumns, rows: node.gridRows, for: layoutID)
      gridTemplateNodeIDs.insert(node.id)
    } else if gridTemplateNodeIDs.remove(node.id) != nil {
      layoutStore.setGridTemplate(columns: [], rows: [], for: layoutID)
    }
    if let (text, textStyle) = node.text {
      let spec = CachedTextSpec(text: text, style: textStyle, spans: node.textSpans)
      if previousTextByNodeID[node.id] != spec {
        previousTextByNodeID[node.id] = spec
        layoutStore.markDirty(layoutID)
      }
      textByLayoutID[layoutID] = spec
    } else if previousTextByNodeID.removeValue(forKey: node.id) != nil {
      layoutStore.markDirty(layoutID)
    }
    var frame = ReconcileFrame(node: node, layoutID: layoutID, isMaskChild: isMaskChild)
    frame.childLayoutIDs.reserveCapacity(
      node.children.count + (node.maskDescriptor.isEmpty ? 0 : 1)
    )
    frame.maskLayoutIDs.reserveCapacity(node.maskDescriptor.count)
    return frame
  }

  private func pruneRemovedNodes(keeping seenNodeIDs: Set<NodeID>) {
    let staleIDs = layoutIDByNodeID.keys.filter { !seenNodeIDs.contains($0) }
    for nodeID in staleIDs {
      removeMaskWrapper(for: nodeID)
      if let layoutID = layoutIDByNodeID.removeValue(forKey: nodeID) {
        layoutStore.removeNode(layoutID)
      }
      gridTemplateNodeIDs.remove(nodeID)
      previousTextByNodeID.removeValue(forKey: nodeID)
      lastRects.removeValue(forKey: nodeID)
    }
  }
}
