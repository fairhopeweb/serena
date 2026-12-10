public import SerenaCore
public import SerenaImage
public import SerenaLayout
public import SerenaMotion
import SerenaRef
import SerenaRender
public import SerenaText
import Synchronization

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

internal final class SharedTextStyle: Sendable, Equatable, Hashable {
  let value: TextStyle

  init(_ value: TextStyle) {
    self.value = value
  }

  static func == (lhs: SharedTextStyle, rhs: SharedTextStyle) -> Bool {
    lhs === rhs || lhs.value == rhs.value
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(value)
  }
}

internal struct CachedTextSpec: Equatable {
  let text: String
  let sharedStyle: SharedTextStyle
  let spans: [TextSpan]

  var style: TextStyle { sharedStyle.value }
}

internal struct SharedTextPoolKey: Hashable {
  let text: String
  let style: SharedTextStyle
  let wrapWidthBits: UInt32
  let scaleBits: UInt32
  let glyphRenderMode: GlyphRenderMode
}

internal struct SnapshotNodeMeta {
  let key: String?
  let role: String
  let label: String?
  let provenance: SourceProvenance
  let scrollEnabled: Bool
}

internal struct EmittedTextCacheKey: Equatable {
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
  let sharedInstances: SharedGlyphInstances
  let colorGlyphs: [CachedColorGlyph]
}

internal enum CommitImageTarget {
  case nodeBackground
  case canvasPrimitive(index: Int)
  case clipShapePrimitive(index: Int)
  case textColorGlyph(instanceIndex: Int)
  case canvasTextColorGlyph(primitiveIndex: Int, instanceIndex: Int)
  case clipShapeTextColorGlyph(primitiveIndex: Int, instanceIndex: Int)
  case textTransitionStaticColorGlyph(instanceIndex: Int)
  case textTransitionOutgoingColorGlyph(instanceIndex: Int)
  case textTransitionIncomingColorGlyph(instanceIndex: Int)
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
  var loopAttachments: [(nodeID: MotionNodeID, specs: [LoopSpec])] = []
}

/// `@AppActor`-isolated application session owning retained layout (`LayoutStore`), text shaping
/// and glyph caching (`TextSystem`), layout explanations, and linear `SceneCommit` production.
@AppActor
public final class AppSession {
  public let pipeline: RenderPipeline
  public internal(set) var commitCount: UInt64 = 0
  public internal(set) var lastCommitKind: CommitKind = .full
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
  internal var nodeIDByLayoutSlot: [NodeID?] = []
  internal var customLayoutByLayoutID: [LayoutNodeID: CustomLayoutBox] = [:]
  internal var hiddenCustomChildNodeIDsByContainer: [NodeID: Set<NodeID>] = [:]
  internal var allHiddenCustomDirectNodeIDs: Set<NodeID> = []
  internal var scratchHiddenCustomNodeIDs: Set<NodeID> = []
  internal var hiddenCustomEpoch: UInt64 = 0
  public internal(set) var hiddenCustomNodeIDs: Set<NodeID> = []
  internal var readOnlySelectionHighlights: [NodeID: (range: Range<Int>, color: Color)] = [:]
  internal var selectionHighlightEpoch: UInt64 = 0
  internal static var activeLayoutSession: AppSession?
  internal var maskWrapperLayoutIDByNodeID: [NodeID: LayoutNodeID] = [:]
  internal var directLiveNodeIDs: Set<NodeID> = []
  internal var activeReconcileSubtreeRoots: Set<NodeID> = []
  internal var retainedReconcileSubtrees: [NodeID: RetainedSubtreeReconcileEntry] = [:]
  internal var ownerSubtreeByNodeID: [NodeID: NodeID] = [:]
  internal var collectSubtreeCache: [NodeID: CollectSubtreeCacheEntry] = [:]
  internal var lastEmittedDirectVisibleIDs: Set<NodeID> = []
  internal var lastEmittedCachedSubtreeRoots: Set<NodeID> = []
  internal var lastEmittedSubtreeVisibleIDs: [NodeID: [NodeID]] = [:]
  internal var lastPipelineAppliedCommitID: UInt64 = 0
  internal var reconcileEpoch: UInt64 = 0
  private var gridTemplateNodeIDs: Set<NodeID> = []
  internal var previousTextTransitionByNodeID: [NodeID: PreviousTextTransitionState] = [:]
  internal var resolvedMatchedFollowerOffsets: [NodeID: SIMD2<Float>] = [:]
  internal var matchedFollowerOriginalSizes: [NodeID: (width: Dimension, height: Dimension)] = [:]
  internal var matchedGeometryEpoch: UInt64 = 0
  internal var textByLayoutID: [LayoutNodeID: CachedTextSpec] = [:]
  internal var internedTextStyles: [TextStyle: SharedTextStyle] = [:]
  internal var emittedTextCacheByNodeID: [NodeID: EmittedTextCacheEntry] = [:]
  internal var sharedTextPool: [SharedTextPoolKey: SharedGlyphInstances] = [:]
  internal var sharedTextPoolAtlasGen: UInt64 = 0
  internal var sharedTextPoolRegistryGen: UInt64 = 0
  internal var snapshotMetaByLayoutSlot: [SnapshotNodeMeta?] = []
  internal var lastRootMeta: (id: NodeID, role: String, style: CompactStyle)?
  internal var cachedSnapshot: RuntimeNodeSnapshot?
  internal var lastCommitContext: LastCommitContext?
  internal var lastCommitTimestamp: Double = 0.0
  internal var atlasRevision: UInt64 = 0
  internal var lastAtlasRasterizedCount = 0
  internal var lastAtlasGeneration: UInt64 = 0
  internal var pendingLowerMs = 0.0

  internal struct ReportedGauges: Sendable {
    var retainedTrees: UInt64 = 0
    var glyphAtlas: UInt64 = 0
    var imageAtlas: UInt64 = 0
  }
  internal nonisolated let reportedGauges = Mutex(ReportedGauges())

  deinit {
    let prev = reportedGauges.withLock { current -> ReportedGauges in
      let old = current
      current = ReportedGauges()
      return old
    }
    MemoryRegistry.shared.subtract(.retainedTrees, bytes: prev.retainedTrees)
    MemoryRegistry.shared.subtract(.glyphAtlas, bytes: prev.glyphAtlas)
    MemoryRegistry.shared.subtract(.imageAtlas, bytes: prev.imageAtlas)
  }

  public init(
    pipeline: RenderPipeline,
    clearColor: Color = .black,
    glyphRenderMode: GlyphRenderMode = .atlasR8,
    textCacheBudget: TextCacheBudget = TextCacheBudget(),
    imageAtlasPageSize: Int = ImageAtlas.defaultPageSize,
    imageAtlasMaxBytes: Int = ImageAtlas.defaultMaxBytes,
    fontResolutionPolicy: FontResolutionPolicy = .bundledOnly,
    systemFontCatalog: SystemFontCatalog = .shared
  ) {
    self.pipeline = pipeline
    self.clearColor = clearColor
    self.glyphRenderMode = glyphRenderMode
    self.layoutStore = LayoutStore(capacity: 64)
    self.textSystem = TextSystem(
      cacheBudget: textCacheBudget,
      fontResolutionPolicy: fontResolutionPolicy,
      systemFontCatalog: systemFontCatalog
    )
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
    imageAtlasMaxBytes: Int = ImageAtlas.defaultMaxBytes,
    fontResolutionPolicy: FontResolutionPolicy = .bundledOnly,
    systemFontCatalog: SystemFontCatalog = .shared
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
      imageAtlasMaxBytes: imageAtlasMaxBytes,
      fontResolutionPolicy: fontResolutionPolicy,
      systemFontCatalog: systemFontCatalog
    )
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

  /// Returns whether `nodeID` with `token` is already retained and eligible to skip full
  /// descriptor child materialization during commit.
  package func canReuseSubtree(nodeID: NodeID, token: UInt64) -> Bool {
    guard token != 0,
      commitCount > 0,
      lastPipelineAppliedCommitID == commitCount,
      activeReconcileSubtreeRoots.contains(nodeID),
      let cached = retainedReconcileSubtrees[nodeID],
      cached.token == token,
      cached.lastCommitID == commitCount,
      cached.reconcileEpoch == reconcileEpoch
    else {
      return false
    }
    return true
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
    guard let layoutID = layoutIDByNodeID[nodeID], !hiddenCustomNodeIDs.contains(nodeID) else {
      return nil
    }
    if layoutStore.style(of: layoutID)?.display == DisplayMode.none {
      return .zero
    }
    let local = layoutStore.layout(of: layoutID)
    if local == .zero {
      return .zero
    }
    return layoutStore.absoluteLayout(of: layoutID)
  }

  internal func nodeID(forLayoutID layoutID: LayoutNodeID) -> NodeID? {
    let idx = Int(layoutID.rawValue)
    guard idx >= 0 && idx < nodeIDByLayoutSlot.count else { return nil }
    return nodeIDByLayoutSlot[idx]
  }

  internal func setLayoutSlotMeta(
    layoutID: LayoutNodeID,
    nodeID: NodeID,
    meta: SnapshotNodeMeta
  ) {
    let idx = Int(layoutID.rawValue)
    if idx >= nodeIDByLayoutSlot.count {
      let growTo = idx + 1
      let addCount = growTo - nodeIDByLayoutSlot.count
      nodeIDByLayoutSlot.append(contentsOf: repeatElement(nil, count: addCount))
      snapshotMetaByLayoutSlot.append(
        contentsOf: repeatElement(nil, count: growTo - snapshotMetaByLayoutSlot.count)
      )
    }
    nodeIDByLayoutSlot[idx] = nodeID
    snapshotMetaByLayoutSlot[idx] = meta
  }

  internal func clearLayoutSlotMeta(layoutID: LayoutNodeID) {
    let idx = Int(layoutID.rawValue)
    if idx >= 0 && idx < nodeIDByLayoutSlot.count {
      nodeIDByLayoutSlot[idx] = nil
      snapshotMetaByLayoutSlot[idx] = nil
    }
  }

  /// Returns the structured node tree summary from the most recent commit, with `SourceProvenance`.
  public func snapshot() -> RuntimeNodeSnapshot? {
    if let existing = cachedSnapshot {
      return existing
    }
    guard let rootMeta = lastRootMeta else {
      return nil
    }
    let built = buildSnapshot(rootID: rootMeta.id)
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
    lowerMs: Double? = nil,
    commitExitAnimation: MotionAnimationSpec? = nil,
    commitCompletionTokens: [UInt64] = [],
    matchedGeometryLinks: [NodeID: MatchedGeometryFollowerLink] = [:]
  ) async -> UInt64 {
    let sceneCommit = buildCommitForPipeline(
      root: root,
      viewport: viewport,
      scale: scale,
      at: timestamp,
      clearColor: overrideClearColor,
      animateInsertions: animateInsertions,
      lowerMs: lowerMs,
      commitExitAnimation: commitExitAnimation,
      commitCompletionTokens: commitCompletionTokens,
      matchedGeometryLinks: matchedGeometryLinks
    )
    let id = sceneCommit.commitID
    if await pipeline.applyIfMatchingBase(sceneCommit) {
      lastPipelineAppliedCommitID = id
      return id
    }
    let fullCommit = buildFullResyncCommit(root: root)
    let fullID = fullCommit.commitID
    await pipeline.apply(fullCommit)
    lastPipelineAppliedCommitID = fullID
    return fullID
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

  internal func computeCommitLayout(
    rootLayoutID: LayoutNodeID,
    viewport: SIMD2<Float>
  ) {
    let previousActive = Self.activeLayoutSession
    Self.activeLayoutSession = self
    defer { Self.activeLayoutSession = previousActive }

    let hasCustomContainers = !customLayoutByLayoutID.isEmpty
    layoutStore.computeLayout(
      root: rootLayoutID,
      availableWidth: viewport.x,
      availableHeight: viewport.y,
      measureLeaf: { layoutID, availableWidth, _ in
        guard let spec = textByLayoutID[layoutID] else {
          return .zero
        }
        let maxWidth: Float? =
          switch availableWidth {
          case .definite(let width): width
          case .minContent: 0
          case .maxContent: nil
          }
        let measured = textSystem.measureWithBaselines(
          text: spec.text,
          spans: spec.spans,
          style: spec.style,
          maxWidth: maxWidth
        )
        return LeafMeasurement(
          size: measured.size,
          firstBaseline: measured.firstBaseline,
          lastBaseline: measured.lastBaseline
        )
      },
      customContainer: hasCustomContainers
        ? { layoutID, availW, availH, driver in
          guard let box = self.customLayoutByLayoutID[layoutID],
            let nodeID = self.nodeID(forLayoutID: layoutID)
          else {
            return .zero
          }
          if driver.isPerformingLayout {
            self.hiddenCustomChildNodeIDsByContainer[nodeID]?.removeAll(keepingCapacity: true)
          }
          return box.solver(nodeID, availW, availH, &driver)
        }
        : nil
    )
    rebuildAllHiddenCustomNodeIDs()
  }

  internal func internTextStyle(_ style: TextStyle) -> SharedTextStyle {
    if let existing = internedTextStyles[style] {
      return existing
    }
    if internedTextStyles.count >= 512 {
      internedTextStyles.removeAll(keepingCapacity: true)
    }
    let created = SharedTextStyle(style)
    internedTextStyles[style] = created
    return created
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
    setLayoutSlotMeta(
      layoutID: layoutID,
      nodeID: node.id,
      meta: SnapshotNodeMeta(
        key: node.key,
        role: node.role,
        label: node.label,
        provenance: node.provenance,
        scrollEnabled: node.scrollEnabled
      )
    )
    reconcileCustomLayout(node.customLayout, nodeID: node.id, layoutID: layoutID)
    if !node.gridColumns.isEmpty || !node.gridRows.isEmpty {
      layoutStore.setGridTemplate(columns: node.gridColumns, rows: node.gridRows, for: layoutID)
      gridTemplateNodeIDs.insert(node.id)
    } else if gridTemplateNodeIDs.remove(node.id) != nil {
      layoutStore.setGridTemplate(columns: [], rows: [], for: layoutID)
    }
    if let (text, textStyle) = node.text {
      let spec = CachedTextSpec(
        text: text, sharedStyle: internTextStyle(textStyle), spans: node.textSpans
      )
      if textByLayoutID[layoutID] != spec {
        textByLayoutID[layoutID] = spec
        emittedTextCacheByNodeID.removeValue(forKey: node.id)
        layoutStore.markDirty(layoutID)
      }
    } else if textByLayoutID.removeValue(forKey: layoutID) != nil {
      emittedTextCacheByNodeID.removeValue(forKey: node.id)
      layoutStore.markDirty(layoutID)
    }
    return layoutID
  }

  internal func pruneRemovedNodes(removing staleIDs: [NodeID]) {
    guard !staleIDs.isEmpty else { return }
    for nodeID in staleIDs {
      removeMaskWrapper(for: nodeID)
      if let layoutID = layoutIDByNodeID.removeValue(forKey: nodeID) {
        clearLayoutSlotMeta(layoutID: layoutID)
        customLayoutByLayoutID.removeValue(forKey: layoutID)
        textByLayoutID.removeValue(forKey: layoutID)
        layoutStore.removeNode(layoutID)
      }
      hiddenCustomChildNodeIDsByContainer.removeValue(forKey: nodeID)
      hiddenCustomNodeIDs.remove(nodeID)
      readOnlySelectionHighlights.removeValue(forKey: nodeID)
      gridTemplateNodeIDs.remove(nodeID)
      previousTextTransitionByNodeID.removeValue(forKey: nodeID)
      matchedFollowerOriginalSizes.removeValue(forKey: nodeID)
      resolvedMatchedFollowerOffsets.removeValue(forKey: nodeID)
      emittedTextCacheByNodeID.removeValue(forKey: nodeID)
      collectSubtreeCache.removeValue(forKey: nodeID)
      retainedReconcileSubtrees.removeValue(forKey: nodeID)
      ownerSubtreeByNodeID.removeValue(forKey: nodeID)
    }
    if !hiddenCustomChildNodeIDsByContainer.isEmpty {
      let staleSet = Set(staleIDs)
      for containerID in Array(hiddenCustomChildNodeIDsByContainer.keys) {
        hiddenCustomChildNodeIDsByContainer[containerID]?.subtract(staleSet)
      }
      rebuildAllHiddenCustomNodeIDs()
    }
  }
}
