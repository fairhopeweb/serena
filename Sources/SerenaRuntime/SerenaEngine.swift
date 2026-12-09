public import SerenaCore
public import SerenaImage
public import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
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

internal struct EmittedTextCacheKey: Equatable {
  let text: String
  let style: TextStyle
  let spans: [TextSpan]
  let wrapWidthBits: UInt32
  let scaleBits: UInt32
  let glyphRenderMode: GlyphRenderMode
  let registryGeneration: UInt64
  let atlasGeneration: UInt64
  let imageAtlasGeneration: UInt64
  let imageAtlasEvictionCount: Int
}

internal struct CachedColorGlyph {
  let instanceIndex: Int
  let image: NodeImage
}

internal struct EmittedTextCacheEntry {
  let key: EmittedTextCacheKey
  let instances: [GPUInstance]
  let colorGlyphs: [CachedColorGlyph]
}

internal enum CommitImageTarget {
  case nodeBackground
  case canvasPrimitive(index: Int)
  case clipShapePrimitive(index: Int)
  case textColorGlyph(instanceIndex: Int)
  case canvasTextColorGlyph(primitiveIndex: Int, instanceIndex: Int)
  case clipShapeTextColorGlyph(primitiveIndex: Int, instanceIndex: Int)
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
  public internal(set) var lastLifecycleDiff = CommitLifecycleDiff(mounted: [], unmounted: [])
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
  internal var directLiveNodeIDs: Set<NodeID> = []
  internal var activeReconcileSubtreeRoots: Set<NodeID> = []
  internal var retainedReconcileSubtrees: [NodeID: RetainedSubtreeReconcileEntry] = [:]
  internal var ownerSubtreeByNodeID: [NodeID: NodeID] = [:]
  internal var collectSubtreeCache: [NodeID: CollectSubtreeCacheEntry] = [:]
  internal var lastEmittedDirectVisibleIDs: Set<NodeID> = []
  internal var lastEmittedCachedSubtreeRoots: Set<NodeID> = []
  internal var lastEmittedCollectEntries: [NodeID: CollectSubtreeCacheEntry] = [:]
  internal var lastPipelineAppliedCommitID: UInt64 = 0
  internal var reconcileEpoch: UInt64 = 0
  private var gridTemplateNodeIDs: Set<NodeID> = []
  internal var previousTextByNodeID: [NodeID: CachedTextSpec] = [:]
  internal var textByLayoutID: [LayoutNodeID: CachedTextSpec] = [:]
  internal var emittedTextCacheByNodeID: [NodeID: EmittedTextCacheEntry] = [:]
  internal var lastRects: [NodeID: LayoutRect] = [:]
  internal var lastCommittedRoot: NodeDescriptor?
  internal var cachedSnapshot: RuntimeNodeSnapshot?
  internal var lastCommitContext: LastCommitContext?
  private var lastCommitTimestamp: Double = 0.0
  internal var atlasRevision: UInt64 = 0
  internal var lastAtlasRasterizedCount = 0
  internal var lastAtlasGeneration: UInt64 = 0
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
    invalidateFontDependentState()
  }

  /// Registers a fallback font face on the owned `TextSystem` and invalidates retained text state.
  public func registerFallbackFont(_ face: any FontFace) {
    textSystem.registerFallbackFont(face)
    invalidateFontDependentState()
  }

  private func invalidateFontDependentState() {
    reconcileEpoch &+= 1
    for nodeID in previousTextByNodeID.keys {
      if let layoutID = layoutIDByNodeID[nodeID] {
        layoutStore.markDirty(layoutID)
      }
    }
    previousTextByNodeID.removeAll(keepingCapacity: true)
    emittedTextCacheByNodeID.removeAll(keepingCapacity: true)
    collectSubtreeCache.removeAll(keepingCapacity: true)
    lastEmittedDirectVisibleIDs.removeAll(keepingCapacity: true)
    lastEmittedCachedSubtreeRoots.removeAll(keepingCapacity: true)
    lastEmittedCollectEntries.removeAll(keepingCapacity: true)
    lastPipelineAppliedCommitID = 0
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
    if let existing = cachedSnapshot {
      return existing
    }
    guard let root = lastCommittedRoot else {
      return nil
    }
    let built = buildSnapshot(from: root)
    cachedSnapshot = built
    return built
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
    let sceneCommit = buildCommitForPipeline(
      root: root,
      viewport: viewport,
      scale: scale,
      at: timestamp,
      clearColor: overrideClearColor,
      animateInsertions: animateInsertions,
      lowerMs: lowerMs
    )
    let id = sceneCommit.commitID
    if await pipeline.applyIfMatchingBase(sceneCommit) {
      lastPipelineAppliedCommitID = id
      return id
    }
    let fullCommit = buildFullResyncCommit()
    let fullID = fullCommit.commitID
    await pipeline.apply(fullCommit)
    lastPipelineAppliedCommitID = fullID
    return fullID
  }

  /// Synchronously reconciles layout and produces a `consuming`-ready full `SceneCommit` without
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
    lastPipelineAppliedCommitID = 0
    return buildCommitInternal(
      root: root,
      viewport: viewport,
      scale: scale,
      at: timestamp,
      clearColor: overrideClearColor,
      animateInsertions: animateInsertions,
      lowerMs: lowerMs,
      allowIncrementalDelta: false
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
    lowerMs: Double? = nil
  ) -> SceneCommit {
    buildCommitInternal(
      root: root,
      viewport: viewport,
      scale: scale,
      at: timestamp,
      clearColor: overrideClearColor,
      animateInsertions: animateInsertions,
      lowerMs: lowerMs,
      allowIncrementalDelta: true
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
    allowIncrementalDelta: Bool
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
    let layoutStart = FrameProfilerClock.now()
    let reconcile = reconcileCommitTree(root, commitID: commitID)
    textSystem.atlas.beginFrame()
    if let rootLayoutID = reconcile.rootLayoutID {
      computeCommitLayout(rootLayoutID: rootLayoutID, viewport: safeViewport)
    }
    let layoutMs = FrameProfilerClock.elapsedMs(since: layoutStart)
    let canDelta =
      allowIncrementalDelta && !isFirstCommit && lastPipelineAppliedCommitID == previousCommitID
      && !reconcile.hadDuplicateNodeIDs && !reconcile.reusedSubtreeRoots.isEmpty
    let context = LastCommitContext(
      timestamp: safeTimestamp,
      viewport: safeViewport,
      scale: safeScale,
      clearColor: resolvedClear,
      animateInsertions: shouldAnimateInsertions,
      lowerMs: resolvedLowerMs,
      layoutMs: layoutMs,
      reusedSubtreeRoots: reconcile.reusedSubtreeRoots,
      hadDuplicateNodeIDs: reconcile.hadDuplicateNodeIDs
    )
    lastCommittedRoot = root
    lastCommitContext = context
    cachedSnapshot = nil
    return assembleSceneCommit(
      root: root,
      commitID: commitID,
      previousCommitID: previousCommitID,
      context: context,
      skipReusedPayloads: canDelta,
      forceFullAtlasSnapshot: false
    )
  }

  /// Re-emits a full, self-contained `SceneCommit` from the already-reconciled `lastCommittedRoot`
  /// with full glyph and image atlas snapshots, without re-running reconciliation or clobbering
  /// `lastLifecycleDiff`. Used when `RenderPipeline.applyIfMatchingBase(_:)` rejects a delta.
  package func buildFullResyncCommit() -> SceneCommit {
    lastPipelineAppliedCommitID = 0
    commitCount &+= 1
    let commitID = commitCount
    for rootID in activeReconcileSubtreeRoots {
      retainedReconcileSubtrees[rootID]?.lastCommitID = commitID
    }
    guard let root = lastCommittedRoot, let context = lastCommitContext else {
      return SceneCommit(
        commitID: commitID,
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
      forceFullAtlasSnapshot: true
    )
  }
}

extension AppSession {
  internal func snapshotAtlasIfChanged(forceFullSnapshot: Bool = false) -> ([GlyphPage], UInt64) {
    let currentRasterized = textSystem.atlas.rasterizedCount
    let currentGen = textSystem.atlas.generation
    guard currentRasterized > 0 else {
      return ([], forceFullSnapshot ? 0 : atlasRevision)
    }
    if forceFullSnapshot || currentRasterized != lastAtlasRasterizedCount
      || currentGen != lastAtlasGeneration
    {
      atlasRevision &+= 1
      lastAtlasRasterizedCount = currentRasterized
      lastAtlasGeneration = currentGen
      return (textSystem.atlas.glyphPages(), atlasRevision)
    }
    return ([], atlasRevision)
  }

  private func computeCommitLayout(
    rootLayoutID: LayoutNodeID,
    viewport: SIMD2<Float>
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

  internal func reconcileSingleDescriptor(_ node: NodeDescriptor) -> LayoutNodeID {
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
        textByLayoutID[layoutID] = spec
        layoutStore.markDirty(layoutID)
      } else if textByLayoutID[layoutID] == nil {
        textByLayoutID[layoutID] = spec
      }
    } else if previousTextByNodeID.removeValue(forKey: node.id) != nil {
      textByLayoutID.removeValue(forKey: layoutID)
      layoutStore.markDirty(layoutID)
    }
    return layoutID
  }

  internal func pruneRemovedNodes(removing staleIDs: [NodeID]) {
    guard !staleIDs.isEmpty else { return }
    for nodeID in staleIDs {
      removeMaskWrapper(for: nodeID)
      if let layoutID = layoutIDByNodeID.removeValue(forKey: nodeID) {
        textByLayoutID.removeValue(forKey: layoutID)
        layoutStore.removeNode(layoutID)
      }
      gridTemplateNodeIDs.remove(nodeID)
      previousTextByNodeID.removeValue(forKey: nodeID)
      emittedTextCacheByNodeID.removeValue(forKey: nodeID)
      lastRects.removeValue(forKey: nodeID)
      collectSubtreeCache.removeValue(forKey: nodeID)
      retainedReconcileSubtrees.removeValue(forKey: nodeID)
      ownerSubtreeByNodeID.removeValue(forKey: nodeID)
    }
  }
}
