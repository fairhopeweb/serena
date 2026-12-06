internal import SerenaA11y
private import SerenaCore
internal import SerenaLayout
public import SerenaRuntime

// MARK: - LazyVStack & LazyHStack

/// Variable-height lazy vertical stack materializing only visible + overscan items in O(1) nodes.
public struct LazyVStack<ItemContent: View>: PrimitiveView, ViewLowerable {
  internal var cfg: LazyLinearConfig<ItemContent>

  public init(
    count: Int,
    controller: ListController? = nil,
    estimatedItemHeight: Double = 44.0,
    spacing: Float = 0,
    overscan: Int = 4,
    @ViewBuilder content: @escaping @AppActor (Int) -> ItemContent
  ) {
    self.cfg = .init(false, count, controller, estimatedItemHeight, spacing, overscan, content)
  }

  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    controller: ListController? = nil,
    estimatedItemHeight: Double = 44.0,
    spacing: Float = 0,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) {
    self.init(
      count: data.count,
      controller: controller,
      estimatedItemHeight: estimatedItemHeight,
      spacing: spacing
    ) { content(data[data.index(data.startIndex, offsetBy: $0)]) }
    self.cfg.idResolver = LazyStackHelpers.makeCollectionIDResolver(data: data, id: id)
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    _ data: Data,
    controller: ListController? = nil,
    estimatedItemHeight: Double = 44.0,
    spacing: Float = 0,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) where Data.Element: Identifiable {
    self.init(
      data,
      id: \.id,
      controller: controller,
      estimatedItemHeight: estimatedItemHeight,
      spacing: spacing,
      content: content
    )
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    LazyStackHelpers.lowerLinearStack(cfg, in: &session, path: path, overlayPatch: overlayPatch)
  }
}

/// Variable-width lazy horizontal stack backed by `VariableHeightIndex` along the X axis.
public struct LazyHStack<ItemContent: View>: PrimitiveView, ViewLowerable {
  internal var cfg: LazyLinearConfig<ItemContent>

  public init(
    count: Int,
    controller: ListController? = nil,
    estimatedItemWidth: Double = 100.0,
    spacing: Float = 0,
    overscan: Int = 4,
    @ViewBuilder content: @escaping @AppActor (Int) -> ItemContent
  ) {
    self.cfg = .init(true, count, controller, estimatedItemWidth, spacing, overscan, content)
  }

  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    controller: ListController? = nil,
    estimatedItemWidth: Double = 100.0,
    spacing: Float = 0,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) {
    self.init(
      count: data.count,
      controller: controller,
      estimatedItemWidth: estimatedItemWidth,
      spacing: spacing
    ) { content(data[data.index(data.startIndex, offsetBy: $0)]) }
    self.cfg.idResolver = LazyStackHelpers.makeCollectionIDResolver(data: data, id: id)
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    _ data: Data,
    controller: ListController? = nil,
    estimatedItemWidth: Double = 100.0,
    spacing: Float = 0,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) where Data.Element: Identifiable {
    self.init(
      data,
      id: \.id,
      controller: controller,
      estimatedItemWidth: estimatedItemWidth,
      spacing: spacing,
      content: content
    )
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    LazyStackHelpers.lowerLinearStack(cfg, in: &session, path: path, overlayPatch: overlayPatch)
  }
}

// MARK: - LazyVGrid

/// Virtualized vertical grid materializing only visible grid rows x column count in O(1) nodes.
public struct LazyVGrid<ItemContent: View>: PrimitiveView, ViewLowerable {
  public let columns: [GridColumnSpec]
  public let count: Int
  public let controller: ListController?
  public let estimatedRowHeight: Double
  public let spacing: Float
  public let columnSpacing: Float
  public let overscan: Int
  internal let itemBuilder: @AppActor (Int) -> ItemContent
  internal var idResolver: (@AppActor (AnyHashable) -> Int?)?

  public init(
    columns: [GridColumnSpec],
    count: Int,
    controller: ListController? = nil,
    estimatedRowHeight: Double = 80.0,
    spacing: Float = 8,
    columnSpacing: Float? = nil,
    overscan: Int = 2,
    @ViewBuilder content: @escaping @AppActor (Int) -> ItemContent
  ) {
    let s = spacing.isFinite ? max(spacing, 0) : 0
    self.columns = columns
    self.count = max(0, count)
    self.controller = controller
    self.estimatedRowHeight = estimatedRowHeight
    self.spacing = s
    self.columnSpacing = columnSpacing.flatMap { $0.isFinite ? max($0, 0) : nil } ?? s
    self.overscan = max(0, overscan)
    self.itemBuilder = content
  }

  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    columns: [GridColumnSpec],
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    controller: ListController? = nil,
    estimatedRowHeight: Double = 80.0,
    spacing: Float = 8,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) {
    self.init(
      columns: columns,
      count: data.count,
      controller: controller,
      estimatedRowHeight: estimatedRowHeight,
      spacing: spacing
    ) { content(data[data.index(data.startIndex, offsetBy: $0)]) }
    self.idResolver = LazyStackHelpers.makeCollectionIDResolver(data: data, id: id)
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    columns: [GridColumnSpec],
    _ data: Data,
    controller: ListController? = nil,
    estimatedRowHeight: Double = 80.0,
    spacing: Float = 8,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) where Data.Element: Identifiable {
    self.init(
      columns: columns,
      data,
      id: \.id,
      controller: controller,
      estimatedRowHeight: estimatedRowHeight,
      spacing: spacing,
      content: content
    )
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let base = LazyStackHelpers.basePatch(isHorizontal: false, count: count)
    let patch = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: patch.id)
    let id = nodePath.nodeID
    let w = Float(LazyStackHelpers.resolveExtent(id, patch.layout.width, nil, true, session))
    let cols = GridColumnSpec.resolve(columns, availableWidth: w, columnSpacing: columnSpacing)
    let colCount = max(1, cols.count)
    let rowCount = count > 0 ? (count + colCount - 1) / colCount : 0
    let rows = LazyStackHelpers.prepare(
      controller,
      id,
      (rowCount, estimatedRowHeight, Double(spacing), overscan, false),
      patch.layout.height,
      session
    )
    let resolver = idResolver
    let gridID: @AppActor (AnyHashable) -> Int? = {
      guard let i = resolver?($0) ?? ($0.base as? Int), i >= 0 && i < count else { return nil }
      return i / colCount
    }
    let boundPos = LazyStackHelpers.connect(id, rows, false, [], gridID, session)
    let loRow = min(max(0, rows.materializedRange.lowerBound), rowCount)
    let hiRow = min(max(loRow, rows.materializedRange.upperBound), rowCount)
    var children: [LoweredNode] = []
    children.reserveCapacity((hiRow - loRow) * colCount)
    for r in loRow..<hiRow {
      let y = Float(rows.index.offset(of: r) - rows.scrollOffset)
      let rowH = Float(rows.index.height(at: r))
      for c in 0..<colCount {
        let idx = r * colCount + c
        guard idx < count else { break }
        let p = nodePath.child(tag: 0x24, value: UInt64(bitPattern: Int64(idx)))
        let lowered = session.withContainerDepth {
          $0.lowerView(itemBuilder(idx), path: p, overlayPatch: nil)
        }
        let insets = PositionInsets(top: y, left: cols[c].x)
        let sz: (Dimension?, Dimension?) = (.points(cols[c].width), .points(rowH))
        let meta = (idx, count, SemanticRole.cell)
        children.append(LazyStackHelpers.position(lowered, insets, sz, meta, p, session))
      }
    }
    return [LazyStackHelpers.finish(nodePath, patch, children, rows, false, boundPos, session)]
  }
}

// MARK: - Shared Lazy Stack Helpers

internal struct LazyLinearConfig<ItemContent: View> {
  let isHorizontal: Bool
  let count: Int
  let controller: ListController?
  let extent: Double
  let spacing: Float
  let overscan: Int
  let itemBuilder: @AppActor (Int) -> ItemContent
  var idResolver: (@AppActor (AnyHashable) -> Int?)?

  init(
    _ isHorizontal: Bool,
    _ count: Int,
    _ controller: ListController?,
    _ extent: Double,
    _ spacing: Float,
    _ overscan: Int,
    _ itemBuilder: @escaping @AppActor (Int) -> ItemContent
  ) {
    self.isHorizontal = isHorizontal
    self.count = max(0, count)
    self.controller = controller
    self.extent = extent
    self.spacing = spacing.isFinite ? max(spacing, 0) : 0
    self.overscan = max(0, overscan)
    self.itemBuilder = itemBuilder
  }
}

@AppActor
internal enum LazyStackHelpers {
  internal static func basePatch(isHorizontal: Bool, count: Int) -> StylePatch {
    var p = StylePatch()
    p.layout.display = .flex
    p.layout.direction = isHorizontal ? .row : .column
    if isHorizontal { p.layout.height = .percent(1.0) } else { p.layout.width = .percent(1.0) }
    p.visual.clipToBounds = true
    p.role = .group
    p.setSize = count
    return p
  }

  internal static func wrapNodes(
    _ nodes: [LoweredNode],
    path: StructuralPath,
    role: SemanticRole,
    session: LoweringSession
  ) -> LoweredNode {
    let style = CompactStyle(display: .flex, direction: .column, flexShrink: 0)
    let p = StylePatch(layout: style, role: role)
    let pr = SourceProvenance()
    return session.makeContainerNode(path: path, patch: p, provenance: pr, children: nodes)
  }

  internal static func resolveExtent(
    _ id: NodeID,
    _ dim: Dimension,
    _ explicit: ListController?,
    _ horiz: Bool,
    _ session: LoweringSession
  ) -> Double {
    if case .points(let pts) = dim, pts.isFinite && pts >= 0 { return Double(pts) }
    if let r = session.previousLayoutRect(for: id) {
      let m = horiz ? r.width : r.height
      if m.isFinite && m >= 0 { return Double(m) }
    }
    if let explicit, explicit.viewportExtent >= 0 { return explicit.viewportExtent }
    let fb = horiz ? session.environment.viewportSize.x : session.environment.viewportSize.y
    return Double(fb.isFinite ? max(fb, 0) : 600)
  }

  internal static func prepare(
    _ explicit: ListController?,
    _ nodeID: NodeID,
    _ spec: (count: Int, extent: Double, spacing: Double, overscan: Int, horiz: Bool),
    _ dimension: Dimension,
    _ session: LoweringSession
  ) -> ListController {
    let view = Self.resolveExtent(nodeID, dimension, explicit, spec.horiz, session)
    if let explicit {
      if explicit.count != spec.count { explicit.reset(count: spec.count) }
      explicit.updateViewportExtent(view)
      return explicit
    }
    let bucket = ScrollHostStore.bucket(for: session.cache)
    if let existing = bucket.retainedControllers[nodeID] {
      if existing.count != spec.count { existing.reset(count: spec.count) }
      existing.updateViewportExtent(view)
      return existing
    }
    let c = ListController(
      count: spec.count,
      estimatedRowHeight: spec.extent,
      spacing: spec.spacing,
      viewportExtent: view,
      overscan: spec.overscan
    )
    bucket.retainedControllers[nodeID] = c
    return c
  }

  @discardableResult
  internal static func connect(
    _ nodeID: NodeID,
    _ controller: ListController,
    _ isHorizontal: Bool,
    _ sections: [ListSectionDescriptor],
    _ idResolver: (@AppActor (AnyHashable) -> Int?)?,
    _ session: LoweringSession
  ) -> ScrollPosition? {
    let token = session.environment.values[ScrollPositionTokenKey.self].id
    let pos = ScrollPositionTokenStore.position(forToken: token)
    let resolveRow: @AppActor (AnyHashable) -> Int? = { t in
      if let idx = idResolver?(t) { return idx }
      if let i = t.base as? Int, i >= 0 && i < controller.count { return i }
      return (t.base as? String).flatMap { key in sections.first { $0.id == key }?.startIndex }
    }
    let setAxis: @AppActor (Double, SIMD2<Double>) -> SIMD2<Double> = {
      isHorizontal ? SIMD2($0, $1.y) : SIMD2($1.x, $0)
    }
    if let reg = ScrollLayoutHelpers.activeProxyRegistry(in: session) {
      reg.registerResolver(key: nodeID) { [weak pos] id, anchor, _ in
        guard let row = resolveRow(id) else { return false }
        let off = controller.scrollTo(rowIndex: row, anchor: anchor)
        if let pos { pos.offset = setAxis(off, pos.offset) }
        return true
      }
    }
    guard let pos else { return nil }
    let bucket = ScrollHostStore.bucket(for: session.cache)
    pos.commandOwner = (bucket.hostID, nodeID)
    pos.lastKnownContentSize = setAxis(controller.totalContentExtent, pos.lastKnownContentSize)
    pos.lastKnownContainerSize = setAxis(controller.viewportExtent, pos.lastKnownContainerSize)
    pos.onResolveID = { id, anchor, _, curOffset in
      resolveRow(id).map { setAxis(controller.scrollTo(rowIndex: $0, anchor: anchor), curOffset) }
    }
    pos.onCommand = { p in
      if let edge = p.targetEdge {
        let edgeTarget: Double? =
          switch (isHorizontal, edge) {
          case (true, .leading), (false, .top): 0.0
          case (true, .trailing), (false, .bottom): controller.maxScrollOffset
          default: nil
          }
        if let edgeTarget { controller.updateScrollOffset(edgeTarget) }
      } else if p.targetID == nil {
        controller.updateScrollOffset(isHorizontal ? p.offset.x : p.offset.y)
      }
      let clamped = setAxis(controller.scrollOffset, p.offset)
      if p.offset != clamped { p.offset = clamped }
    }
    return pos
  }

  internal static func lowerLinearStack<ItemContent: View>(
    _ cfg: LazyLinearConfig<ItemContent>,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let h = cfg.isHorizontal
    let base = Self.basePatch(isHorizontal: h, count: cfg.count)
    let patch = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: patch.id)
    let id = nodePath.nodeID
    let dim = h ? patch.layout.width : patch.layout.height
    let spec = (cfg.count, cfg.extent, Double(cfg.spacing), cfg.overscan, h)
    let active = Self.prepare(cfg.controller, id, spec, dim, session)
    let boundPos = Self.connect(id, active, h, [], cfg.idResolver, session)
    let lo = min(max(0, active.materializedRange.lowerBound), cfg.count)
    let hi = min(max(lo, active.materializedRange.upperBound), cfg.count)
    let children = (lo..<hi).map { index -> LoweredNode in
      let p = nodePath.child(tag: h ? 0x25 : 0x23, value: UInt64(bitPattern: Int64(index)))
      let lowered = session.withContainerDepth {
        $0.lowerView(cfg.itemBuilder(index), path: p, overlayPatch: nil)
      }
      let pos = Float(active.index.offset(of: index) - active.scrollOffset)
      let ext = Float(active.index.height(at: index))
      let insets =
        h
        ? PositionInsets(top: 0, bottom: 0, left: pos) : PositionInsets(top: pos, right: 0, left: 0)
      let sz: (Dimension?, Dimension?) = h ? (.points(ext), nil) : (nil, .points(ext))
      return Self.position(lowered, insets, sz, (index, active.count, .generic), p, session)
    }
    return [Self.finish(nodePath, patch, children, active, h, boundPos, session)]
  }

  internal static func finish(
    _ np: StructuralPath,
    _ rawPatch: StylePatch,
    _ kids: [LoweredNode],
    _ controller: ListController,
    _ isHorizontal: Bool,
    _ boundPosition: ScrollPosition?,
    _ session: LoweringSession
  ) -> LoweredNode {
    var patch = rawPatch
    if isHorizontal && !patch.assigned.contains(.width) && patch.layout.width == .auto {
      patch.layout.width = .points(Float(controller.viewportExtent))
    } else if !isHorizontal && !patch.assigned.contains(.height) && patch.layout.height == .auto {
      patch.layout.height = .points(Float(controller.viewportExtent))
    }
    let id = np.nodeID
    let pr = SourceProvenance()
    var container = session.makeContainerNode(
      path: np,
      patch: patch,
      provenance: pr,
      children: kids
    )
    session.attachScrollCallback(
      { controller.updateScrollOffset(controller.scrollOffset + Double($0)) },
      to: id,
      into: &container
    )
    let bucket = ScrollHostStore.bucket(for: session.cache)
    let hostID = bucket.hostID
    let token = session.environment.values[ScrollReaderTokenKey.self]
    var spec = container.lifecycle ?? NodeLifecycleSpec()
    spec.onDisappearHandlers.append { [weak bucket, weak boundPosition] in
      if let bucket {
        bucket.retainedControllers.removeValue(forKey: id)
        bucket.selectionCursors.removeValue(forKey: id)
        if token != 0 { bucket.proxyRegistries[token]?.unregisterResolver(key: id) }
      }
      if let pos = boundPosition, let owner = pos.commandOwner,
        owner.host == hostID && owner.nodeID == id
      {
        pos.onResolveID = nil
        pos.onCommand = nil
        pos.commandOwner = nil
      }
    }
    container.lifecycle = spec
    return container
  }

  internal static func position(
    _ lowered: [LoweredNode],
    _ insets: PositionInsets,
    _ size: (Dimension?, Dimension?),
    _ meta: (index: Int, count: Int, role: SemanticRole),
    _ path: StructuralPath,
    _ session: LoweringSession
  ) -> LoweredNode {
    let pr = SourceProvenance()
    let empty = StylePatch()
    var node =
      lowered.count == 1
      ? lowered[0]
      : session.makeContainerNode(path: path, patch: empty, provenance: pr, children: lowered)
    node.descriptor.style.position = .absolute
    node.descriptor.style.insets = insets
    if let w = size.0 { node.descriptor.style.width = w }
    if let h = size.1 { node.descriptor.style.height = h }
    if meta.role != .generic && (node.semantic.role == .generic || node.semantic.role == .group) {
      node.semantic.role = meta.role
      node.descriptor.role = meta.role.jsonName
    }
    node.semantic.setIndex = meta.index
    node.semantic.setSize = meta.count
    return node
  }

  internal static func makeCollectionIDResolver<Data: RandomAccessCollection, ID: Hashable>(
    data: Data,
    id: KeyPath<Data.Element, ID>
  ) -> @AppActor (AnyHashable) -> Int? {
    { target in
      guard let typed = target.base as? ID else { return nil }
      return data.enumerated().first { $0.element[keyPath: id] == typed }?.offset
    }
  }
}
