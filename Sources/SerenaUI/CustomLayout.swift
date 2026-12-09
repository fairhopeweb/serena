private import SerenaA11y
public import SerenaCore
public import SerenaLayout
public import SerenaRuntime

// MARK: - LayoutSubview & LayoutSubviews

@AppActor
internal final class LayoutSubviewStorage {
  internal let index: Int
  internal let scope: CustomDriverScope
  internal let priority: Double
  internal let flexHorizontal: Bool
  internal let flexVertical: Bool
  internal let alignmentGuides: AlignmentGuideSpec?
  internal var wasPlaced: Bool = false

  internal init(
    index: Int,
    scope: CustomDriverScope,
    priority: Double,
    flexHorizontal: Bool,
    flexVertical: Bool,
    alignmentGuides: AlignmentGuideSpec?
  ) {
    self.index = index
    self.scope = scope
    self.priority = priority
    self.flexHorizontal = flexHorizontal
    self.flexVertical = flexVertical
    self.alignmentGuides = alignmentGuides
  }
}

/// Proxy representing one child view inside a custom `Layout` pass, supporting arbitrary
/// `sizeThatFits(_:)`, `dimensions(in:)`, and `place(at:anchor:proposal:)` directly against the
/// live `SerenaLayout.LayoutStore`.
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

  /// Measures the subview's size under `proposal` using the live `LayoutStore`.
  @AppActor
  public func sizeThatFits(_ proposal: ProposedViewSize) -> SIMD2<Float> {
    let dims = dimensions(in: proposal)
    return SIMD2(dims.width, dims.height)
  }

  /// Returns the subview's resolved `ViewDimensions` (including real typographic baselines and
  /// explicit `.alignmentGuide` overrides) for `proposal`.
  @AppActor
  public func dimensions(in proposal: ProposedViewSize) -> ViewDimensions {
    let measured = storage.scope.measureChild(
      at: storage.index,
      proposal: proposal,
      flexHorizontal: storage.flexHorizontal,
      flexVertical: storage.flexVertical
    )
    if let guides = storage.alignmentGuides {
      return guides.dimensions(from: measured)
    }
    return ViewDimensions(
      width: measured.size.x,
      height: measured.size.y,
      firstBaseline: measured.firstBaseline,
      lastBaseline: measured.lastBaseline
    )
  }

  /// Places the subview directly onto the live `LayoutStore` inside the container's content box.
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
    storage.wasPlaced = true
    storage.scope.placeChild(
      at: storage.index,
      x: topLeftX,
      y: topLeftY,
      width: safeW,
      height: safeH
    )
  }
}

/// Ordered collection of `LayoutSubview` proxies passed to `Layout` measurement and placement.
public typealias LayoutSubviews = [LayoutSubview]

// MARK: - Layout Protocol

/// Custom declarative layout container protocol supporting cached measurement and explicit
/// subview coordinate placement directly inside `LayoutStore` on Frame 0.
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

// MARK: - LayoutView (Frame-0 DisplayMode.custom)

@AppActor
private final class LayoutCacheBox<Cache> {
  var cache: Cache?
  var layoutTypeID: ObjectIdentifier
  var needsUpdate: Bool = false

  init(layoutTypeID: ObjectIdentifier) {
    self.layoutTypeID = layoutTypeID
  }
}

/// Concrete `View` container executing a custom `Layout` value directly inside `LayoutStore` on
/// Frame 0 with zero retry commits and zero ephemeral store allocations.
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
    base.layout.display = .custom
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let isRoot = session.containerDepth == 0
    let hasExplicitW = merged.layout.width != .auto
    let hasExplicitH = merged.layout.height != .auto

    let scope = CustomDriverScope()
    let (childNodes, storages) = lowerDirectSubviews(
      nodePath: nodePath,
      scope: scope,
      session: &session
    )
    let subviews: LayoutSubviews = storages.map { LayoutSubview(storage: $0) }
    let cacheBox = acquireCacheBox(nodePath: nodePath, session: &session)

    let activeLayout = layout
    let customBox = CustomLayoutBox(cacheKey: 0) { _, availW, availH, driver in
      Self.solveCustom(
        layout: activeLayout,
        cacheBox: cacheBox,
        scope: scope,
        subviews: subviews,
        storages: storages,
        isRoot: isRoot,
        hasExplicitW: hasExplicitW,
        hasExplicitH: hasExplicitH,
        availW: availW,
        availH: availH,
        driver: &driver
      )
    }

    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        customLayout: customBox,
        provenance: provenance,
        children: childNodes
      )
    ]
  }
}

extension LayoutView {
  @AppActor
  private func lowerDirectSubviews(
    nodePath: StructuralPath,
    scope: CustomDriverScope,
    session: inout LoweringSession
  ) -> (nodes: [LoweredNode], storages: [LayoutSubviewStorage]) {
    let candidates = ViewCandidateExtractor.extract(from: content, basePath: nodePath.child(0))
    var nodes: [LoweredNode] = []
    var storages: [LayoutSubviewStorage] = []
    nodes.reserveCapacity(candidates.count)
    storages.reserveCapacity(candidates.count)

    session.withParentStackAxis(nil) { s in
      s.withContainerDepth { s in
        for (idx, candidate) in candidates.enumerated() {
          let lowered = candidate.lower(&s, nil)
          guard !lowered.isEmpty else { continue }
          let childNode: LoweredNode
          if lowered.count == 1 {
            childNode = lowered[0]
          } else {
            var gp = StylePatch()
            gp.layout.display = .flex
            gp.layout.direction = .column
            gp.role = .group
            childNode = s.makeContainerNode(
              path: nodePath.child(tag: 0x27, value: UInt64(idx)),
              patch: gp,
              provenance: provenance,
              children: lowered
            )
          }
          let storageIndex = nodes.count
          nodes.append(childNode)
          storages.append(
            LayoutSubviewStorage(
              index: storageIndex,
              scope: scope,
              priority: childNode.layoutPriority,
              flexHorizontal: LayoutFlexibility.isHorizontallyFlexible(childNode),
              flexVertical: LayoutFlexibility.isVerticallyFlexible(childNode),
              alignmentGuides: childNode.alignmentGuides
            )
          )
        }
      }
    }
    return (nodes, storages)
  }

  @AppActor
  private func acquireCacheBox(
    nodePath: StructuralPath,
    session: inout LoweringSession
  ) -> LayoutCacheBox<L.Cache> {
    let statePath = nodePath.child(tag: 0x26, value: 0)
    let typeID = ObjectIdentifier(L.self)
    if session.isCommit {
      session.visitedStatePaths.insert(statePath)
      if !session.collectedStatePathsStack.isEmpty {
        session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(
          statePath
        )
      }
      if let existing = session.cache.viewStateStore.existingEntry(
        as: LayoutCacheBox<L.Cache>.self,
        at: statePath,
        slot: 0
      ) {
        if existing.layoutTypeID == typeID && existing.cache != nil {
          existing.needsUpdate = true
        } else {
          existing.layoutTypeID = typeID
          existing.cache = nil
          existing.needsUpdate = false
        }
        return existing
      }
      let created = LayoutCacheBox<L.Cache>(layoutTypeID: typeID)
      session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
      return created
    }
    return LayoutCacheBox<L.Cache>(layoutTypeID: typeID)
  }

  @AppActor
  private static func solveCustom(
    layout: L,
    cacheBox: LayoutCacheBox<L.Cache>,
    scope: CustomDriverScope,
    subviews: LayoutSubviews,
    storages: [LayoutSubviewStorage],
    isRoot: Bool,
    hasExplicitW: Bool,
    hasExplicitH: Bool,
    availW: AvailableSpace,
    availH: AvailableSpace,
    driver: inout CustomLayoutDriver
  ) -> LeafMeasurement {
    let proposedW: Float? =
      switch availW {
      case .definite(let w): w
      case .minContent: 0
      case .maxContent: nil
      }
    let proposedH: Float? =
      switch availH {
      case .definite(let h): h
      case .minContent: 0
      case .maxContent: nil
      }
    let proposal = ProposedViewSize(width: proposedW, height: proposedH)

    return scope.withDriver(&driver) {
      var cache: L.Cache
      if var existing = cacheBox.cache {
        if cacheBox.needsUpdate {
          layout.updateCache(&existing, subviews: subviews)
          cacheBox.needsUpdate = false
        }
        cache = existing
      } else {
        cache = layout.makeCache(subviews: subviews)
        cacheBox.needsUpdate = false
      }

      let rawFitted = layout.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
      let fittedW = rawFitted.x.isFinite ? max(rawFitted.x, 0) : 0
      let fittedH = rawFitted.y.isFinite ? max(rawFitted.y, 0) : 0

      if scope.isPerformingLayout {
        let boundsW = (isRoot && !hasExplicitW) ? fittedW : (availW.definiteValue ?? fittedW)
        let boundsH = (isRoot && !hasExplicitH) ? fittedH : (availH.definiteValue ?? fittedH)
        for s in storages { s.wasPlaced = false }
        let bounds = LayoutRect(x: 0, y: 0, width: boundsW, height: boundsH)
        layout.placeSubviews(
          in: bounds,
          proposal: ProposedViewSize(width: boundsW, height: boundsH),
          subviews: subviews,
          cache: &cache
        )
        for (idx, storage) in storages.enumerated() where !storage.wasPlaced {
          let ideal = subviews[idx].sizeThatFits(.unspecified)
          scope.placeChild(
            at: idx,
            x: (boundsW - ideal.x) * 0.5,
            y: (boundsH - ideal.y) * 0.5,
            width: ideal.x,
            height: ideal.y
          )
        }
      }

      cacheBox.cache = cache
      return LeafMeasurement(size: SIMD2(fittedW, fittedH))
    }
  }
}
