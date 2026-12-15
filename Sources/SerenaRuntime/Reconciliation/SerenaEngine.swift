package import SerenaCore
package import SerenaImage
package import SerenaLayout
package import SerenaMotion
import SerenaRender
package import SerenaText
import Synchronization

/// Deterministic mount/unmount node ID transitions computed on each `AppSession` commit.
package struct CommitLifecycleDiff: Sendable, Equatable {
  /// Newly mounted node IDs in deterministic pre-order traversal order.
  package let mounted: [NodeID]
  /// Newly unmounted node IDs sorted ascending by `rawValue`.
  package let unmounted: [NodeID]

  package init(mounted: [NodeID], unmounted: [NodeID]) {
    self.mounted = mounted
    self.unmounted = unmounted
  }
}

internal final class SharedTextStyle: Sendable, Equatable, Hashable {
  let value: TextStyle

  init(_ value: TextStyle) { self.value = value }

  static func == (lhs: SharedTextStyle, rhs: SharedTextStyle) -> Bool {
    lhs === rhs || lhs.value == rhs.value
  }

  func hash(into hasher: inout Hasher) { hasher.combine(value) }
}

/// Layout and glyph clusters index the source bytes, not canonically equivalent characters.
internal struct CachedTextSource: Hashable {
  let text: String

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.text.utf8.elementsEqual(rhs.text.utf8)
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(text.utf8.count)
    for byte in text.utf8 { hasher.combine(byte) }
  }
}

internal struct CachedTextSpec: Equatable {
  let source: CachedTextSource
  let sharedStyle: SharedTextStyle
  let spans: [TextSpan]

  var text: String { source.text }
  var style: TextStyle { sharedStyle.value }
}

internal struct SharedTextPoolKey: Hashable {
  let source: CachedTextSource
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

/// Borrowed by one custom solver invocation. Size probes cannot change placement visibility.
@AppActor
package struct CustomLayoutContext: ~Copyable {
  private let placementSession: AppSession?
  private let containerID: NodeID

  fileprivate init(placementSession: AppSession?, containerID: NodeID) {
    self.placementSession = placementSession
    self.containerID = containerID
    placementSession?.hiddenCustomChildNodeIDsByContainer[containerID]?.removeAll(
      keepingCapacity: true
    )
  }

  /// Excludes an unplaced child from rendering and hit testing for this container.
  package func markChildHidden(_ childLayoutID: LayoutNodeID) {
    guard let session = placementSession,
      let childNodeID = session.nodeID(forLayoutID: childLayoutID)
    else { return }
    session.hiddenCustomChildNodeIDsByContainer[containerID, default: []].insert(childNodeID)
  }
}

/// `@AppActor`-isolated application session orchestrating `LayoutStore`, `SubtreeReconcileCache`,
/// `AppTextEmitter`, `AppImageManager`, `MatchedGeometrySolver`, and linear `SceneCommit` handoff.
@AppActor
package final class AppSession {
  package let pipeline: RenderPipeline
  package internal(set) var commitCount: UInt64 = 0
  package internal(set) var lastCommitKind: CommitKind = .full
  package internal(set) var lastLifecycleDiff = CommitLifecycleDiff(mounted: [], unmounted: [])
  package var clearColor: Color
  package var glyphRenderMode: GlyphRenderMode

  internal var layoutStore: LayoutStore
  internal let subtreeCache = SubtreeReconcileCache()
  internal let textEmitter: AppTextEmitter
  internal var appliedFontGeneration: UInt64 = 0
  internal let imageManager: AppImageManager
  internal let matchedGeometry = MatchedGeometrySolver()

  internal var provisionalLayoutIDs: Set<NodeID> = []
  internal var layoutIDByNodeID: [NodeID: LayoutNodeID] = [:]
  internal var nodeIDByLayoutSlot: [NodeID?] = []
  internal var snapshotMetaByLayoutSlot: [SnapshotNodeMeta?] = []
  internal var customLayoutByLayoutID: [LayoutNodeID: CustomLayoutBox] = [:]
  internal var hiddenCustomChildNodeIDsByContainer: [NodeID: Set<NodeID>] = [:]
  internal var allHiddenCustomDirectNodeIDs: Set<NodeID> = []
  internal var scratchHiddenCustomNodeIDs: Set<NodeID> = []
  internal var hiddenCustomEpoch: UInt64 = 0
  package internal(set) var hiddenCustomNodeIDs: Set<NodeID> = []
  internal var maskWrapperLayoutIDByNodeID: [NodeID: LayoutNodeID] = [:]
  internal var gridTemplateNodeIDs: Set<NodeID> = []
  internal var lastRootMeta: (id: NodeID, role: String, style: CompactStyle)?
  internal var cachedSnapshot: RuntimeNodeSnapshot?
  internal var lastCommitContext: LastCommitContext?
  internal var lastCommitTimestamp: Double = 0.0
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

  package init(
    pipeline: RenderPipeline,
    clearColor: Color = .black,
    glyphRenderMode: GlyphRenderMode = .atlasR8,
    textCacheBudget: TextCacheBudget = TextCacheBudget(),
    imageAtlasPageSize: Int? = nil,
    imageAtlasMaxBytes: Int? = nil,
    fontResolutionPolicy: FontResolutionPolicy = .bundledOnly,
    systemFontCatalog: SystemFontCatalog = .shared
  ) {
    self.pipeline = pipeline
    self.clearColor = clearColor
    self.glyphRenderMode = glyphRenderMode
    self.layoutStore = LayoutStore(capacity: 64)
    self.textEmitter = AppTextEmitter(
      cacheBudget: textCacheBudget,
      fontResolutionPolicy: fontResolutionPolicy,
      systemFontCatalog: systemFontCatalog
    )
    self.imageManager = AppImageManager(
      pageSize: imageAtlasPageSize,
      maxBytes: imageAtlasMaxBytes
    )
  }

  /// Convenience factory spinning up a `RenderPipeline` on `@RenderActor` and binding a new
  /// `AppSession` on `@AppActor`.
  package static func start(
    width: Int = 800,
    height: Int = 600,
    clearColor: Color = .black,
    preferNativeWebGPU: Bool = true,
    glyphRenderMode: GlyphRenderMode = .atlasR8,
    traceLaunch: String = "serena",
    traceHz: Double = 120.0,
    imageAtlasPageSize: Int? = nil,
    imageAtlasMaxBytes: Int? = nil,
    fontResolutionPolicy: FontResolutionPolicy = .bundledOnly,
    systemFontCatalog: SystemFontCatalog = .shared
  ) async -> AppSession {
    let pipeline = await RenderPipeline(
      width: width, height: height, clearColor: clearColor,
      preferNativeWebGPU: preferNativeWebGPU, traceLaunch: traceLaunch, traceHz: traceHz
    )
    return AppSession(
      pipeline: pipeline, clearColor: clearColor, glyphRenderMode: glyphRenderMode,
      imageAtlasPageSize: imageAtlasPageSize, imageAtlasMaxBytes: imageAtlasMaxBytes,
      fontResolutionPolicy: fontResolutionPolicy, systemFontCatalog: systemFontCatalog
    )
  }

  package var textCacheStats: TextCacheStats { textEmitter.stats }
  package var liveLayoutNodeCount: Int { layoutStore.liveNodeCount }

  package func layoutNodeID(for nodeID: NodeID) -> LayoutNodeID? {
    layoutIDByNodeID[nodeID]
  }

  package func canReuseSubtree(nodeID: NodeID, token: UInt64) -> Bool {
    subtreeCache.canReuseSubtree(nodeID: nodeID, token: token, commitCount: commitCount)
  }

  package func explainLayout(for nodeID: NodeID) -> LayoutExplanation? {
    guard let layoutID = layoutIDByNodeID[nodeID] else { return nil }
    return layoutStore.explain(node: layoutID)
  }

  package func lastLayoutRect(for nodeID: NodeID) -> LayoutRect? {
    guard let layoutID = layoutIDByNodeID[nodeID], !hiddenCustomNodeIDs.contains(nodeID) else {
      return nil
    }
    if layoutStore.style(of: layoutID)?.display == DisplayMode.none { return .zero }
    if layoutStore.layout(of: layoutID) == .zero { return .zero }
    return layoutStore.absoluteLayout(of: layoutID)
  }

  package func firstBaseline(for nodeID: NodeID) -> Float? {
    guard let layoutID = layoutIDByNodeID[nodeID] else { return nil }
    return layoutStore.firstBaseline(of: layoutID)
  }

  package func lastBaseline(for nodeID: NodeID) -> Float? {
    guard let layoutID = layoutIDByNodeID[nodeID] else { return nil }
    return layoutStore.lastBaseline(of: layoutID)
  }

  package func isCustomChildHidden(_ nodeID: NodeID) -> Bool {
    hiddenCustomNodeIDs.contains(nodeID)
  }

  package func snapshot() -> RuntimeNodeSnapshot? {
    if let existing = cachedSnapshot { return existing }
    guard let rootMeta = lastRootMeta else { return nil }
    let built = buildSnapshot(rootID: rootMeta.id)
    cachedSnapshot = built
    return built
  }

  @discardableResult
  package func commit(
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
      root: root, viewport: viewport, scale: scale, at: timestamp,
      clearColor: overrideClearColor, animateInsertions: animateInsertions,
      lowerMs: lowerMs, commitExitAnimation: commitExitAnimation,
      commitCompletionTokens: commitCompletionTokens,
      matchedGeometryLinks: matchedGeometryLinks
    )
    let id = sceneCommit.commitID
    if await pipeline.applyIfMatchingBase(sceneCommit) {
      subtreeCache.markPipelineCommitApplied(id)
      return id
    }
    let fullCommit = buildFullResyncCommit(root: root)
    let fullID = fullCommit.commitID
    await pipeline.apply(fullCommit)
    subtreeCache.markPipelineCommitApplied(fullID)
    return fullID
  }

  internal func computeCommitLayout(
    rootLayoutID: LayoutNodeID,
    viewport: SIMD2<Float>
  ) {
    computeCommitLayout(rootLayoutID: rootLayoutID, viewport: viewport, in: &layoutStore)
  }

  internal func computeCommitLayout(
    rootLayoutID: LayoutNodeID,
    viewport: SIMD2<Float>,
    in store: inout LayoutStore
  ) {
    let hasCustomContainers = !customLayoutByLayoutID.isEmpty
    store.computeLayout(
      root: rootLayoutID,
      availableWidth: viewport.x,
      availableHeight: viewport.y,
      measureLeaf: { layoutID, availableWidth, _ in
        textEmitter.measureLeaf(layoutID: layoutID, availableWidth: availableWidth)
      },
      customContainer: hasCustomContainers
        ? { layoutID, availW, availH, driver in
          guard let box = self.customLayoutByLayoutID[layoutID],
            let nodeID = self.nodeID(forLayoutID: layoutID)
          else { return .zero }
          let context = CustomLayoutContext(
            placementSession: driver.isPerformingLayout ? self : nil,
            containerID: nodeID
          )
          return box.solver(context, availW, availH, &driver)
        }
        : nil
    )
    rebuildAllHiddenCustomNodeIDs()
  }

  internal nonisolated static func finiteNonNegative(_ value: Float) -> Float {
    value.isFinite ? max(value, 0) : 0
  }

  internal nonisolated static func intersectRect(_ a: LayoutRect, _ b: LayoutRect) -> LayoutRect {
    guard a.x.isFinite && a.y.isFinite && a.width.isFinite && a.height.isFinite,
      b.x.isFinite && b.y.isFinite && b.width.isFinite && b.height.isFinite
    else {
      return .zero
    }
    let x0 = max(a.x, b.x)
    let y0 = max(a.y, b.y)
    let x1 = min(a.x + a.width, b.x + b.width)
    let y1 = min(a.y + a.height, b.y + b.height)
    if !(x1 > x0) || !(y1 > y0) { return LayoutRect(x: x0, y: y0, width: 0, height: 0) }
    return LayoutRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }
}
