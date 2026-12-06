public import SerenaCore
public import SerenaImage
public import SerenaLayout
import SerenaMotion
import SerenaRef
public import SerenaText

internal struct CachedTextSpec: Equatable {
  let text: String
  let style: TextStyle
  let spans: [TextSpan]
}

internal struct CommitImageRecord {
  let payloadIndex: Int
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
  private var layoutIDByNodeID: [NodeID: LayoutNodeID] = [:]
  private var gridTemplateNodeIDs: Set<NodeID> = []
  internal var previousTextByNodeID: [NodeID: CachedTextSpec] = [:]
  private var lastRects: [NodeID: LayoutRect] = [:]
  private var lastSnapshot: RuntimeNodeSnapshot?
  private var lastCommitTimestamp: Double = 0.0
  private var atlasRevision: UInt64 = 0
  private var lastAtlasRasterizedCount: Int = 0
  private var lastAtlasGeneration: UInt64 = 0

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
    animateInsertions: Bool? = nil
  ) async -> UInt64 {
    let sceneCommit = buildCommit(
      root: root,
      viewport: viewport,
      scale: scale,
      at: timestamp,
      clearColor: overrideClearColor,
      animateInsertions: animateInsertions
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
    animateInsertions: Bool? = nil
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

    var seenNodeIDs: Set<NodeID> = []
    var textByLayoutID: [LayoutNodeID: CachedTextSpec] = [:]
    let rootLayoutID = reconcileNode(
      root, seenNodeIDs: &seenNodeIDs, textByLayoutID: &textByLayoutID
    )
    pruneRemovedNodes(keeping: seenNodeIDs)

    textSystem.atlas.beginFrame()
    if let rootLayoutID {
      layoutStore.computeLayout(
        root: rootLayoutID,
        availableWidth: safeViewport.x,
        availableHeight: safeViewport.y
      ) { layoutID, availableWidth, _ in
        guard let spec = textByLayoutID[layoutID] else {
          return .zero
        }
        if spec.spans.isEmpty {
          return textSystem.measure(
            text: spec.text,
            style: spec.style,
            maxWidth: availableWidth
          )
        }
        return textSystem.measure(
          text: spec.text,
          style: spec.style,
          maxWidth: availableWidth,
          spans: spec.spans
        )
      }
    }

    lastRects.removeAll(keepingCapacity: true)
    var builder = CommitBuilderState()
    var emittedNodeIDs: Set<NodeID> = []
    let viewportClip = LayoutRect(x: 0, y: 0, width: safeViewport.x, height: safeViewport.y)
    lastSnapshot = collectSubtree(
      node: root,
      parentID: nil,
      inheritedClip: viewportClip,
      scale: safeScale,
      hiddenByDisplayNone: false,
      emittedNodeIDs: &emittedNodeIDs,
      into: &builder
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
      hitEntries: builder.hitEntries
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

  private func reconcileNode(
    _ node: NodeDescriptor,
    seenNodeIDs: inout Set<NodeID>,
    textByLayoutID: inout [LayoutNodeID: CachedTextSpec]
  ) -> LayoutNodeID? {
    guard seenNodeIDs.insert(node.id).inserted else {
      return nil
    }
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

    var childLayoutIDs: [LayoutNodeID] = []
    childLayoutIDs.reserveCapacity(node.children.count)
    for child in node.children {
      if let childID = reconcileNode(
        child, seenNodeIDs: &seenNodeIDs, textByLayoutID: &textByLayoutID
      ) {
        childLayoutIDs.append(childID)
      }
    }
    layoutStore.setChildren(childLayoutIDs, for: layoutID)
    return layoutID
  }

  private func pruneRemovedNodes(keeping seenNodeIDs: Set<NodeID>) {
    let staleIDs = layoutIDByNodeID.keys.filter { !seenNodeIDs.contains($0) }
    for nodeID in staleIDs {
      if let layoutID = layoutIDByNodeID.removeValue(forKey: nodeID) {
        layoutStore.removeNode(layoutID)
      }
      gridTemplateNodeIDs.remove(nodeID)
      previousTextByNodeID.removeValue(forKey: nodeID)
      lastRects.removeValue(forKey: nodeID)
    }
  }

  private func collectSubtree(
    node: NodeDescriptor,
    parentID: NodeID?,
    inheritedClip: LayoutRect,
    scale: Float,
    hiddenByDisplayNone: Bool,
    emittedNodeIDs: inout Set<NodeID>,
    into builder: inout CommitBuilderState
  ) -> RuntimeNodeSnapshot? {
    guard emittedNodeIDs.insert(node.id).inserted else {
      return nil
    }
    let layoutID = layoutIDByNodeID[node.id] ?? LayoutNodeID(rawValue: 0)
    let isHidden = hiddenByDisplayNone || node.style.display == .none
    let absRect = isHidden ? LayoutRect.zero : layoutStore.absoluteLayout(of: layoutID)
    lastRects[node.id] = absRect

    var payloadIndex: Int?
    let childClip: LayoutRect
    if !isHidden {
      payloadIndex = appendVisibleNode(
        node: node,
        parentID: parentID,
        absRect: absRect,
        inheritedClip: inheritedClip,
        scale: scale,
        into: &builder
      )
      let clipsChildren = node.visual.clipToBounds || node.scrollEnabled
      childClip = clipsChildren ? Self.intersectRect(inheritedClip, absRect) : inheritedClip
    } else {
      childClip = .zero
    }

    var childSnapshots: [RuntimeNodeSnapshot] = []
    var visibleChildIDs: [NodeID] = []
    childSnapshots.reserveCapacity(node.children.count)
    for child in node.children {
      guard
        let childSnap = collectSubtree(
          node: child,
          parentID: node.id,
          inheritedClip: childClip,
          scale: scale,
          hiddenByDisplayNone: isHidden,
          emittedNodeIDs: &emittedNodeIDs,
          into: &builder
        )
      else {
        continue
      }
      childSnapshots.append(childSnap)
      if !isHidden && child.style.display != .none {
        visibleChildIDs.append(child.id)
      }
    }
    if let payloadIndex {
      builder.nodes[payloadIndex].childIDs = visibleChildIDs
    }

    return RuntimeNodeSnapshot(
      nodeID: node.id,
      layoutNodeID: layoutID,
      key: node.key,
      role: node.role,
      label: node.label,
      text: node.text?.0,
      rect: absRect,
      provenance: node.provenance,
      scrollEnabled: node.scrollEnabled,
      children: childSnapshots
    )
  }

  private func appendVisibleNode(
    node: NodeDescriptor,
    parentID: NodeID?,
    absRect: LayoutRect,
    inheritedClip: LayoutRect,
    scale: Float,
    into builder: inout CommitBuilderState
  ) -> Int {
    let contentInset = SIMD2<Float>(
      Self.finiteNonNegative(node.style.padding.left)
        + Self.finiteNonNegative(node.style.border.left),
      Self.finiteNonNegative(node.style.padding.top)
        + Self.finiteNonNegative(node.style.border.top)
    )
    let payloadIndex = builder.nodes.count
    let resolvedImage = node.visual.image.flatMap { image in
      stageNodeImage(image, payloadIndex: payloadIndex, into: &builder)
    }
    let textInstances = emitLocalTextInstances(for: node, rect: absRect, scale: scale)
    let scrollSpec = makeScrollSpec(for: node, rect: absRect)
    builder.targets.append(makeMotionTarget(for: node, rect: absRect))

    var strippedVisual = node.visual
    strippedVisual.image = nil
    builder.nodes.append(
      PresentedNodePayload(
        nodeID: node.id,
        parentID: parentID,
        childIDs: [],
        key: node.key,
        role: node.role,
        label: node.label,
        layoutRect: absRect,
        contentInsetOrigin: contentInset,
        visual: strippedVisual,
        resolvedImage: resolvedImage,
        textInstances: textInstances,
        scrollSpec: scrollSpec,
        provenance: node.provenance
      )
    )
    builder.hitEntries.append(
      HitEntry(
        nodeID: node.id,
        key: node.key,
        role: node.role,
        label: node.label,
        rect: absRect,
        clipRect: inheritedClip,
        instanceRange: 0..<0,
        provenance: node.provenance
      )
    )
    return payloadIndex
  }

  private func makeScrollSpec(for node: NodeDescriptor, rect: LayoutRect) -> ScrollSpec? {
    guard node.scrollEnabled else {
      return nil
    }
    var maxRight = Double(Self.finiteNonNegative(rect.width))
    var maxBottom = Double(Self.finiteNonNegative(rect.height))
    let padRight = Double(
      Self.finiteNonNegative(node.style.padding.right)
        + Self.finiteNonNegative(node.style.border.right)
    )
    let padBottom = Double(
      Self.finiteNonNegative(node.style.padding.bottom)
        + Self.finiteNonNegative(node.style.border.bottom)
    )
    for child in node.children where child.style.display != .none {
      guard let childLayoutID = layoutIDByNodeID[child.id] else {
        continue
      }
      let childRect = layoutStore.absoluteLayout(of: childLayoutID)
      let relRight =
        Double(childRect.x + childRect.width - rect.x)
        + Double(Self.finiteNonNegative(child.style.margin.right)) + padRight
      let relBottom =
        Double(childRect.y + childRect.height - rect.y)
        + Double(Self.finiteNonNegative(child.style.margin.bottom)) + padBottom
      if relRight.isFinite {
        maxRight = max(maxRight, relRight)
      }
      if relBottom.isFinite {
        maxBottom = max(maxBottom, relBottom)
      }
    }
    return ScrollSpec(
      contentSize: SIMD2(max(maxRight, 0.0), max(maxBottom, 0.0)),
      viewportSize: SIMD2(
        Double(Self.finiteNonNegative(rect.width)),
        Double(Self.finiteNonNegative(rect.height))
      ),
      axisLock: node.scrollAxisLock
    )
  }

  private func makeMotionTarget(for node: NodeDescriptor, rect: LayoutRect) -> SceneTargetNode {
    let targetOpacity: Double =
      node.visual.liveOpacity == nil ? Double(node.visual.opacity) : 1.0
    return SceneTargetNode(
      id: node.id.motionID,
      rect: rect,
      opacity: targetOpacity,
      scale: 1.0,
      rotation: 0.0,
      cornerRadius: Double(abs(node.visual.cornerRadii.x)),
      blur: Double(node.visual.layerBlurSigma),
      fill: node.visual.background,
      transition: node.transition ?? .identity,
      layoutCurve: node.motion ?? .instant
    )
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
    if !(x1 > x0) || !(y1 > y0) {
      return LayoutRect(x: x0, y: y0, width: 0, height: 0)
    }
    return LayoutRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }
}
