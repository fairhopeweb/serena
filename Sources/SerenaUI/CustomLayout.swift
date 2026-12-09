private import SerenaA11y
public import SerenaCore
public import SerenaLayout
public import SerenaRuntime

// MARK: - LayoutSubview & LayoutSubviews

@AppActor
internal final class LayoutSubviewStorage {
  internal let nodes: [LoweredNode]
  internal let priority: Double
  internal let cache: SubtreeCacheStore
  internal var placedFrame: LayoutRect?

  internal init(nodes: [LoweredNode], priority: Double, cache: SubtreeCacheStore) {
    self.nodes = nodes
    self.priority = priority
    self.cache = cache
  }
}

/// Proxy representing one child view inside a custom `Layout` pass, supporting arbitrary
/// `sizeThatFits(_:)` probes and explicit `place(at:anchor:proposal:)` frame assignment.
public struct LayoutSubview {
  private let storage: LayoutSubviewStorage

  @AppActor
  internal init(storage: LayoutSubviewStorage) {
    self.storage = storage
  }

  /// Layout priority attached via `.layoutPriority(_:)`, defaulting to `0.0`.
  @AppActor
  public var priority: Double {
    storage.priority
  }

  /// Measures the subview's size under `proposal` using `SerenaLayout` and `SerenaText`.
  @AppActor
  public func sizeThatFits(_ proposal: ProposedViewSize) -> SIMD2<Float> {
    SubtreeLayoutMeasurer.measure(
      nodes: storage.nodes,
      proposal: proposal,
      cache: storage.cache
    )
  }

  /// Returns the subview's resolved `(width, height)` dimensions for `proposal`.
  @AppActor
  public func dimensions(in proposal: ProposedViewSize) -> SIMD2<Float> {
    sizeThatFits(proposal)
  }

  /// Assigns the subview's placed frame relative to the layout container's coordinate space.
  @AppActor
  public func place(
    at position: SIMD2<Float>,
    anchor: UnitPoint = .topLeading,
    proposal: ProposedViewSize
  ) {
    let size = sizeThatFits(proposal)
    let safeX = position.x.isFinite ? position.x : 0
    let safeY = position.y.isFinite ? position.y : 0
    let safeW = size.x.isFinite ? max(size.x, 0) : 0
    let safeH = size.y.isFinite ? max(size.y, 0) : 0
    let topLeftX = safeX - safeW * anchor.x
    let topLeftY = safeY - safeH * anchor.y
    storage.placedFrame = LayoutRect(x: topLeftX, y: topLeftY, width: safeW, height: safeH)
  }
}

/// Ordered collection of `LayoutSubview` proxies passed to `Layout` measurement and placement.
public typealias LayoutSubviews = [LayoutSubview]

// MARK: - Layout Protocol

/// Custom declarative layout container protocol supporting cached measurement and explicit
/// subview coordinate placement.
public protocol Layout: Sendable {
  associatedtype Cache = Void

  @AppActor
  func makeCache(subviews: LayoutSubviews) -> Cache

  @AppActor
  func updateCache(_ cache: inout Cache, subviews: LayoutSubviews)

  @AppActor
  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Cache
  ) -> SIMD2<Float>

  @AppActor
  func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Cache
  )
}

extension Layout where Cache == Void {
  @AppActor
  public func makeCache(subviews: LayoutSubviews) {
    _ = subviews
  }
}

extension Layout {
  @AppActor
  public func updateCache(_ cache: inout Cache, subviews: LayoutSubviews) {
    _ = cache
    _ = subviews
  }

  /// Invokes this layout directly as a declarative container (`MyLayout() { ... }`).
  @AppActor
  public func callAsFunction<V: View>(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder _ content: () -> V
  ) -> LayoutView<Self, V> {
    LayoutView(self, fileID: fileID, line: line, column: column, content: content)
  }
}

// MARK: - LayoutView

@AppActor
private final class LayoutCacheBox<Cache> {
  var cache: Cache
  let layoutTypeID: ObjectIdentifier

  init(cache: Cache, layoutTypeID: ObjectIdentifier) {
    self.cache = cache
    self.layoutTypeID = layoutTypeID
  }
}

/// Concrete `View` container executing a custom `Layout` value over its `@ViewBuilder` children.
public struct LayoutView<L: Layout, Content: View>: PrimitiveView, ViewLowerable {
  public let layout: L
  public let content: Content
  public let provenance: SourceProvenance

  public init(
    _ layout: L,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.layout = layout
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.role = .group
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)

    let storages = lowerSubviewStorages(nodePath: nodePath, session: &session)
    let subviews: LayoutSubviews = storages.map { LayoutSubview(storage: $0) }
    let insets = Self.contentInsets(of: merged.layout)
    let resolved = Self.resolveProposal(
      merged: merged,
      nodeID: nodePath.nodeID,
      insetH: insets.horizontal,
      insetV: insets.vertical,
      session: session
    )
    let (fittedSize, placements) = executeLayout(
      subviews: subviews,
      storages: storages,
      resolved: resolved,
      insetLeft: insets.left,
      insetTop: insets.top,
      nodePath: nodePath,
      session: &session
    )

    let contentW = resolved.explicitW ?? fittedSize.x
    let contentH = resolved.explicitH ?? fittedSize.y
    if !merged.assigned.contains(.width) && !resolved.stretchesW {
      merged.layout.width = .points(contentW + insets.horizontal)
    }
    if !merged.assigned.contains(.height) && !resolved.stretchesH {
      merged.layout.height = .points(contentH + insets.vertical)
    }

    let placedChildren = Self.buildPlacedChildren(
      storages: storages,
      placements: placements,
      nodePath: nodePath,
      provenance: provenance,
      session: session
    )
    var node = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: placedChildren
    )
    if let report = resolved.geometryReport {
      node.geometryReaderReport = report
    }
    return [node]
  }
}

extension LayoutView {
  @AppActor
  private func lowerSubviewStorages(
    nodePath: StructuralPath,
    session: inout LoweringSession
  ) -> [LayoutSubviewStorage] {
    let candidates = ViewCandidateExtractor.extract(from: content, basePath: nodePath.child(0))
    var storages: [LayoutSubviewStorage] = []
    storages.reserveCapacity(candidates.count)
    session.withParentStackAxis(nil) { session in
      session.withContainerDepth { session in
        for candidate in candidates {
          let lowered = candidate.lower(&session, nil)
          guard !lowered.isEmpty else { continue }
          let priority = lowered.count == 1 ? lowered[0].layoutPriority : 0
          storages.append(
            LayoutSubviewStorage(nodes: lowered, priority: priority, cache: session.cache)
          )
        }
      }
    }
    return storages
  }

  private struct ResolvedProposal {
    let proposal: ProposedViewSize
    let explicitW: Float?
    let explicitH: Float?
    let stretchesW: Bool
    let stretchesH: Bool
    let geometryReport: GeometryReaderReport?
  }

  @AppActor
  private func executeLayout(
    subviews: LayoutSubviews,
    storages: [LayoutSubviewStorage],
    resolved: ResolvedProposal,
    insetLeft: Float,
    insetTop: Float,
    nodePath: StructuralPath,
    session: inout LoweringSession
  ) -> (fittedSize: SIMD2<Float>, placements: [LayoutRect]) {
    var (layoutCache, retainedBox) = acquireCache(
      subviews: subviews,
      nodePath: nodePath,
      session: &session
    )
    let rawFitted = layout.sizeThatFits(
      proposal: resolved.proposal,
      subviews: subviews,
      cache: &layoutCache
    )
    let fittedW = rawFitted.x.isFinite ? max(rawFitted.x, 0) : 0
    let fittedH = rawFitted.y.isFinite ? max(rawFitted.y, 0) : 0
    let boundsW =
      resolved.explicitW
      ?? (resolved.stretchesW ? (resolved.proposal.width ?? fittedW) : fittedW)
    let boundsH =
      resolved.explicitH
      ?? (resolved.stretchesH ? (resolved.proposal.height ?? fittedH) : fittedH)
    let bounds = LayoutRect(x: insetLeft, y: insetTop, width: boundsW, height: boundsH)

    layout.placeSubviews(
      in: bounds,
      proposal: ProposedViewSize(width: boundsW, height: boundsH),
      subviews: subviews,
      cache: &layoutCache
    )
    retainedBox?.cache = layoutCache

    let placements: [LayoutRect] = storages.map { storage in
      if let placed = storage.placedFrame { return placed }
      let ideal = SubtreeLayoutMeasurer.measure(
        nodes: storage.nodes,
        proposal: .unspecified,
        cache: storage.cache
      )
      return LayoutRect(x: insetLeft, y: insetTop, width: ideal.x, height: ideal.y)
    }
    return (SIMD2(fittedW, fittedH), placements)
  }

  @AppActor
  private func acquireCache(
    subviews: LayoutSubviews,
    nodePath: StructuralPath,
    session: inout LoweringSession
  ) -> (L.Cache, LayoutCacheBox<L.Cache>?) {
    let cachePath = nodePath.child(tag: 0x26, value: 0)
    let typeID = ObjectIdentifier(L.self)
    if session.isCommit {
      session.visitedStatePaths.insert(cachePath)
      if !session.collectedStatePathsStack.isEmpty {
        session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(
          cachePath
        )
      }
      if let existing = session.cache.viewStateStore.existingEntry(
        as: LayoutCacheBox<L.Cache>.self,
        at: cachePath,
        slot: 0
      ), existing.layoutTypeID == typeID {
        layout.updateCache(&existing.cache, subviews: subviews)
        return (existing.cache, existing)
      }
      let initial = layout.makeCache(subviews: subviews)
      let created = LayoutCacheBox(cache: initial, layoutTypeID: typeID)
      session.cache.viewStateStore.storeEntry(created, at: cachePath, slot: 0)
      return (initial, created)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: LayoutCacheBox<L.Cache>.self,
      at: cachePath,
      slot: 0
    ), existing.layoutTypeID == typeID {
      var copy = existing.cache
      layout.updateCache(&copy, subviews: subviews)
      return (copy, nil)
    }
    return (layout.makeCache(subviews: subviews), nil)
  }

  private static func contentInsets(
    of style: CompactStyle
  ) -> (left: Float, top: Float, horizontal: Float, vertical: Float) {
    let pL = style.padding.leading.isFinite ? max(style.padding.leading, 0) : 0
    let pR = style.padding.trailing.isFinite ? max(style.padding.trailing, 0) : 0
    let pT = style.padding.top.isFinite ? max(style.padding.top, 0) : 0
    let pB = style.padding.bottom.isFinite ? max(style.padding.bottom, 0) : 0
    let bL = style.border.leading.isFinite ? max(style.border.leading, 0) : 0
    let bR = style.border.trailing.isFinite ? max(style.border.trailing, 0) : 0
    let bT = style.border.top.isFinite ? max(style.border.top, 0) : 0
    let bB = style.border.bottom.isFinite ? max(style.border.bottom, 0) : 0
    return (pL, pT, pL + pR + bL + bR, pT + pB + bT + bB)
  }

  private static func classifyDimension(
    _ dimension: Dimension,
    inset: Float
  ) -> (explicit: Float?, isPercent: Bool) {
    switch dimension {
    case .points(let pts) where pts.isFinite:
      (max(0, max(0, pts) - inset), false)
    case .percent:
      (nil, true)
    default:
      (nil, false)
    }
  }

  @AppActor
  private static func resolveProposal(
    merged: StylePatch,
    nodeID: NodeID,
    insetH: Float,
    insetV: Float,
    session: LoweringSession
  ) -> ResolvedProposal {
    let viewport = session.environment.viewportSize
    let prevRect = session.previousLayoutRect(for: nodeID)
    let (explicitW, isPercentW) = classifyDimension(merged.layout.width, inset: insetH)
    let (explicitH, isPercentH) = classifyDimension(merged.layout.height, inset: insetV)

    let isRowParent = session.parentStackAxis == .horizontal
    let stretchesW: Bool =
      explicitW == nil
      && (isPercentW
        || (isRowParent ? merged.layout.flexGrow > 0 : merged.layout.alignSelf == .stretch))
    let stretchesH: Bool =
      explicitH == nil
      && (isPercentH
        || (isRowParent ? merged.layout.alignSelf == .stretch : merged.layout.flexGrow > 0))

    let outerW =
      explicitW.map { $0 + insetH }
      ?? prevRect?.width
      ?? merged.layout.width.resolve(against: viewport.x)
      ?? viewport.x
    let outerH =
      explicitH.map { $0 + insetV }
      ?? prevRect?.height
      ?? merged.layout.height.resolve(against: viewport.y)
      ?? viewport.y
    let availW = explicitW ?? max(0, outerW - insetH)
    let availH = explicitH ?? max(0, outerH - insetV)

    var reportAxes: Axis.Set = []
    if stretchesW { reportAxes.insert(.horizontal) }
    if stretchesH { reportAxes.insert(.vertical) }
    let report: GeometryReaderReport? =
      reportAxes.isEmpty
      ? nil
      : GeometryReaderReport(
        reportedRect: LayoutRect(x: 0, y: 0, width: max(0, outerW), height: max(0, outerH)),
        coordinateSpaces: [],
        checkedAxes: reportAxes
      )
    return ResolvedProposal(
      proposal: ProposedViewSize(width: availW, height: availH),
      explicitW: explicitW,
      explicitH: explicitH,
      stretchesW: stretchesW,
      stretchesH: stretchesH,
      geometryReport: report
    )
  }

  @AppActor
  private static func buildPlacedChildren(
    storages: [LayoutSubviewStorage],
    placements: [LayoutRect],
    nodePath: StructuralPath,
    provenance: SourceProvenance,
    session: LoweringSession
  ) -> [LoweredNode] {
    var result: [LoweredNode] = []
    result.reserveCapacity(storages.count)
    for (idx, storage) in storages.enumerated() {
      let frame = placements[idx]
      if storage.nodes.count == 1 && storage.nodes[0].descriptor.style.margin == .zero {
        var child = storage.nodes[0]
        child.descriptor.style.position = .absolute
        child.descriptor.style.insets = PositionInsets(top: frame.y, left: frame.x)
        child.descriptor.style.width = .points(frame.width)
        child.descriptor.style.height = .points(frame.height)
        result.append(child)
      } else {
        var wrapPatch = StylePatch()
        wrapPatch.layout.display = .flex
        wrapPatch.layout.direction = .column
        wrapPatch.layout.alignItems = .stretch
        wrapPatch.layout.position = .absolute
        wrapPatch.layout.insets = PositionInsets(top: frame.y, left: frame.x)
        wrapPatch.layout.width = .points(frame.width)
        wrapPatch.layout.height = .points(frame.height)
        wrapPatch.role = .generic
        result.append(
          session.makeContainerNode(
            path: nodePath.child(tag: 0x27, value: UInt64(idx)),
            patch: wrapPatch,
            provenance: provenance,
            children: storage.nodes
          )
        )
      }
    }
    return result
  }
}
