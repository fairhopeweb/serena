internal import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
internal import SerenaMotion
internal import SerenaRuntime

// MARK: - Shared Lazy Stack & Virtualized Grid Helpers

internal struct LazyLinearConfig<ItemContent: View> {
  let isHorizontal: Bool
  let count: Int
  let controller: ListController?
  let extent: Double
  let spacing: Float
  let overscan: Int
  let itemBuilder: @AppActor (Int) -> ItemContent
  var idResolver: (@AppActor (AnyHashable) -> Int?)?
  var rowKeyProvider: (@AppActor (Int) -> AnyHashable)?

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
  internal struct PrepareSpec {
    let count: Int
    let extent: Double
    let spacing: Double
    let overscan: Int
    let isHorizontal: Bool
    let explicitScrollOffset: Double?
  }

  internal struct FinishSpec {
    let controller: ListController
    let isHorizontal: Bool
    let onScroll: (@AppActor (Float) -> Void)?
  }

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
    _ spec: PrepareSpec,
    _ dimension: Dimension,
    _ session: LoweringSession
  ) -> ListController {
    let view = Self.resolveExtent(nodeID, dimension, explicit, spec.isHorizontal, session)
    if let explicit {
      if session.isCommit {
        if explicit.count != spec.count { explicit.reset(count: spec.count) }
        explicit.updateViewportExtent(view)
        if let targetOff = spec.explicitScrollOffset {
          let clamped = explicit.clampOffset(targetOff)
          if abs(explicit.scrollOffset - clamped) > 1e-9 {
            explicit.updateScrollOffset(clamped)
          }
        }
      } else if let targetOff = spec.explicitScrollOffset {
        return ListController(
          count: spec.count,
          estimatedRowHeight: explicit.index.estimatedRowHeight,
          spacing: explicit.index.spacing,
          viewportExtent: view,
          overscan: explicit.overscan,
          initialScrollOffset: targetOff
        )
      }
      return explicit
    }
    let bucket = session.scrollHost
    let safeEst = (spec.extent.isFinite && spec.extent > 0.0) ? spec.extent : 44.0
    let safeSpacing = (spec.spacing.isFinite && spec.spacing >= 0.0) ? spec.spacing : 0.0
    if let existing = bucket.retainedControllers[nodeID],
      abs(existing.index.estimatedRowHeight - safeEst) < 1e-6,
      abs(existing.index.spacing - safeSpacing) < 1e-6
    {
      if session.isCommit {
        if existing.count != spec.count { existing.reset(count: spec.count) }
        if existing.overscan != spec.overscan { existing.overscan = spec.overscan }
        existing.updateViewportExtent(view)
        if let targetOff = spec.explicitScrollOffset {
          let clamped = existing.clampOffset(targetOff)
          if abs(existing.scrollOffset - clamped) > 1e-9 {
            existing.updateScrollOffset(clamped)
          }
        }
        return existing
      }
      if let targetOff = spec.explicitScrollOffset {
        return ListController(
          count: spec.count,
          estimatedRowHeight: safeEst,
          spacing: safeSpacing,
          viewportExtent: view,
          overscan: spec.overscan,
          initialScrollOffset: targetOff
        )
      }
      return existing
    }
    let initialOff =
      spec.explicitScrollOffset
      ?? bucket.retainedControllers[nodeID]?.scrollOffset
      ?? 0.0
    let created = ListController(
      count: spec.count,
      estimatedRowHeight: safeEst,
      spacing: safeSpacing,
      viewportExtent: view,
      overscan: spec.overscan,
      initialScrollOffset: initialOff
    )
    if session.isCommit {
      bucket.retainedControllers[nodeID] = created
    }
    return created
  }

  internal static func connect(
    _ nodeID: NodeID,
    _ controller: ListController,
    _ isHorizontal: Bool,
    _ sections: [ListSectionDescriptor],
    _ idResolver: (@AppActor (AnyHashable) -> Int?)?,
    _ session: LoweringSession
  ) {
    let posBinding = session.environment[ScrollPositionBindingKey.self]
    if let posBinding {
      let current = posBinding.wrappedValue
      _ = current.commandRevision
      _ = current.point
      _ = current.edge
      _ = current.id
    }
    guard session.isCommit else { return }
    let resolveRow: @AppActor (AnyHashable) -> Int? = { t in
      if let idx = idResolver?(t) { return idx }
      if let i = t.base as? Int, i >= 0 && i < controller.count { return i }
      return (t.base as? String).flatMap { key in sections.first { $0.id == key }?.startIndex }
    }
    let applyCommand: @AppActor (ScrollPosition) -> SIMD2<Double>? = { pos in
      let curPoint = pos.point ?? .zero
      if let edge = pos.edge {
        let target: Double? =
          switch (isHorizontal, edge) {
          case (true, .leading), (false, .top): 0.0
          case (true, .trailing), (false, .bottom): controller.maxScrollOffset
          default: nil
          }
        if let target { controller.updateScrollOffset(target) }
      } else if let targetID = pos.id {
        if let row = resolveRow(AnyHashable(targetID.base)) {
          _ = controller.scrollTo(rowIndex: row, anchor: pos.anchor)
        }
      } else if let pt = pos.point {
        controller.updateScrollOffset(isHorizontal ? pt.x : pt.y)
      }
      return isHorizontal
        ? SIMD2(controller.scrollOffset, curPoint.y)
        : SIMD2(curPoint.x, controller.scrollOffset)
    }

    let bucket = session.scrollHost
    if let reg = ScrollLayoutHelpers.activeProxyRegistry(in: session) {
      reg.registerResolver(key: nodeID) { id, anchor, _ in
        guard let row = resolveRow(id) else { return false }
        _ = controller.scrollTo(rowIndex: row, anchor: anchor)
        return true
      }
    }

    let defaultAxis: ScrollAxisLock = isHorizontal ? .horizontal : .vertical
    let axis = session.environment[ScrollGestureAxisLockKey.self] ?? defaultAxis
    let behavior = session.environment.scrollTargetBehavior
    ScrollRuntimeCoordinator.registerIndexedList(
      in: bucket,
      id: nodeID,
      axis: axis,
      position: posBinding,
      targetBehavior: behavior,
      onListCommand: applyCommand
    )
    if let posBinding, var reg = bucket.scrollRegistrations[nodeID] {
      let current = posBinding.wrappedValue
      if ScrollRuntimeCoordinator.needsProgrammaticApply(current, reg) {
        _ = applyCommand(current)
        reg.hasAppliedInitialPosition = true
        reg.lastAppliedRevision = current.commandRevision
        reg.lastAppliedSnapshot = current
        bucket.scrollRegistrations[nodeID] = reg
      } else if !reg.hasAppliedInitialPosition {
        reg.hasAppliedInitialPosition = true
        reg.lastAppliedSnapshot = current
        bucket.scrollRegistrations[nodeID] = reg
      }
    }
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
    let prep = PrepareSpec(
      count: cfg.count,
      extent: cfg.extent,
      spacing: Double(cfg.spacing),
      overscan: cfg.overscan,
      isHorizontal: h,
      explicitScrollOffset: nil
    )
    let active = Self.prepare(cfg.controller, id, prep, dim, session)
    Self.connect(id, active, h, [], cfg.idResolver, session)
    let lo = min(max(0, active.materializedRange.lowerBound), cfg.count)
    let hi = min(max(lo, active.materializedRange.upperBound), cfg.count)
    let children = session.withIsolatedScrollChildEnvironment { s in
      (lo..<hi).map { index -> LoweredNode in
        let p = Self.itemPath(
          nodePath, tag: h ? 0x25 : 0x23, idx: index, key: cfg.rowKeyProvider?(index)
        )
        let lowered = s.withContainerDepth {
          $0.lowerView(cfg.itemBuilder(index), path: p, overlayPatch: nil)
        }
        let pos = Float(active.index.offset(of: index) - active.scrollOffset)
        let ext = Float(active.index.height(at: index))
        let insets =
          h
          ? PositionInsets(top: 0, bottom: 0, left: pos)
          : PositionInsets(top: pos, right: 0, left: 0)
        let sz: (Dimension?, Dimension?) = h ? (.points(ext), nil) : (nil, .points(ext))
        return Self.position(lowered, insets, sz, (index, active.count, .generic), p, s)
      }
    }
    if session.isCommit {
      session.scrollHost.recordVirtualListIdentity(
        id: id, count: cfg.count, range: lo..<hi, keyProvider: cfg.rowKeyProvider,
        children: children
      )
    }
    let fin = FinishSpec(controller: active, isHorizontal: h, onScroll: nil)
    return [Self.finish(nodePath, patch, children, fin, session)]
  }
}

extension LazyStackHelpers {
  internal static func lowerIndexedVGrid<ItemContent: View>(
    _ spec: LazyVGrid<ItemContent>.IndexedSpec,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let base = Self.basePatch(isHorizontal: false, count: spec.count)
    let patch = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: patch.id)
    let id = nodePath.nodeID
    let w = Float(Self.resolveExtent(id, patch.layout.width, nil, true, session))
    let cols = GridItem.resolve(
      spec.columns, availableExtent: w, defaultSpacing: spec.columnSpacing)
    let colCount = max(1, cols.count)
    let rowCount = spec.count > 0 ? (spec.count + colCount - 1) / colCount : 0
    let prep = PrepareSpec(
      count: rowCount,
      extent: spec.estimatedRowHeight,
      spacing: Double(spec.spacing),
      overscan: spec.overscan,
      isHorizontal: false,
      explicitScrollOffset: nil
    )
    let rows = Self.prepare(spec.controller, id, prep, patch.layout.height, session)
    let resolver = spec.idResolver
    let total = spec.count
    let gridID: @AppActor (AnyHashable) -> Int? = {
      guard let i = resolver?($0) ?? ($0.base as? Int), i >= 0 && i < total else { return nil }
      return i / colCount
    }
    Self.connect(id, rows, false, [], gridID, session)
    let loRow = min(max(0, rows.materializedRange.lowerBound), rowCount)
    let hiRow = min(max(loRow, rows.materializedRange.upperBound), rowCount)
    var children: [LoweredNode] = []
    children.reserveCapacity((hiRow - loRow) * colCount)
    session.withIsolatedScrollChildEnvironment { s in
      for r in loRow..<hiRow {
        let y = Float(rows.index.offset(of: r) - rows.scrollOffset)
        let rowH = Float(rows.index.height(at: r))
        for c in 0..<colCount {
          let idx = r * colCount + c
          guard idx < total else { break }
          let p = Self.itemPath(nodePath, tag: 0x24, idx: idx, key: spec.rowKeyProvider?(idx))
          let lowered = s.withContainerDepth {
            $0.lowerView(spec.itemBuilder(idx), path: p, overlayPatch: nil)
          }
          let insets = PositionInsets(top: y, left: cols[c].origin)
          let sz: (Dimension?, Dimension?) = (.points(cols[c].extent), .points(rowH))
          children.append(Self.position(lowered, insets, sz, (idx, total, .cell), p, s))
        }
      }
    }
    if session.isCommit {
      let range = min(loRow * colCount, total)..<min(hiRow * colCount, total)
      session.scrollHost.recordVirtualListIdentity(
        id: id, count: total, range: range, keyProvider: spec.rowKeyProvider, children: children
      )
    }
    let fin = FinishSpec(controller: rows, isHorizontal: false, onScroll: nil)
    return [Self.finish(nodePath, patch, children, fin, session)]
  }

  internal static func lowerIndexedHGrid<ItemContent: View>(
    _ spec: LazyHGrid<ItemContent>.IndexedSpec,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let base = Self.basePatch(isHorizontal: true, count: spec.count)
    let patch = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: patch.id)
    let id = nodePath.nodeID
    let h = Float(Self.resolveExtent(id, patch.layout.height, nil, false, session))
    let resolvedRows = GridItem.resolve(
      spec.rows, availableExtent: h, defaultSpacing: spec.rowSpacing
    )
    let rowCount = max(1, resolvedRows.count)
    let colCount = spec.count > 0 ? (spec.count + rowCount - 1) / rowCount : 0
    let prep = PrepareSpec(
      count: colCount,
      extent: spec.estimatedColumnWidth,
      spacing: Double(spec.spacing),
      overscan: spec.overscan,
      isHorizontal: true,
      explicitScrollOffset: nil
    )
    let cols = Self.prepare(spec.controller, id, prep, patch.layout.width, session)
    let resolver = spec.idResolver
    let total = spec.count
    let gridID: @AppActor (AnyHashable) -> Int? = {
      guard let i = resolver?($0) ?? ($0.base as? Int), i >= 0 && i < total else { return nil }
      return i / rowCount
    }
    Self.connect(id, cols, true, [], gridID, session)
    let loCol = min(max(0, cols.materializedRange.lowerBound), colCount)
    let hiCol = min(max(loCol, cols.materializedRange.upperBound), colCount)
    var children: [LoweredNode] = []
    children.reserveCapacity((hiCol - loCol) * rowCount)
    session.withIsolatedScrollChildEnvironment { s in
      for c in loCol..<hiCol {
        let x = Float(cols.index.offset(of: c) - cols.scrollOffset)
        let colW = Float(cols.index.height(at: c))
        for r in 0..<rowCount {
          let idx = c * rowCount + r
          guard idx < total else { break }
          let p = Self.itemPath(nodePath, tag: 0x27, idx: idx, key: spec.rowKeyProvider?(idx))
          let lowered = s.withContainerDepth {
            $0.lowerView(spec.itemBuilder(idx), path: p, overlayPatch: nil)
          }
          let insets = PositionInsets(top: resolvedRows[r].origin, left: x)
          let sz: (Dimension?, Dimension?) = (.points(colW), .points(resolvedRows[r].extent))
          children.append(Self.position(lowered, insets, sz, (idx, total, .cell), p, s))
        }
      }
    }
    if session.isCommit {
      let range = min(loCol * rowCount, total)..<min(hiCol * rowCount, total)
      session.scrollHost.recordVirtualListIdentity(
        id: id, count: total, range: range, keyProvider: spec.rowKeyProvider, children: children
      )
    }
    let fin = FinishSpec(controller: cols, isHorizontal: true, onScroll: nil)
    return [Self.finish(nodePath, patch, children, fin, session)]
  }

  internal static func finish(
    _ np: StructuralPath,
    _ rawPatch: StylePatch,
    _ kids: [LoweredNode],
    _ spec: FinishSpec,
    _ session: LoweringSession
  ) -> LoweredNode {
    var patch = rawPatch
    let controller = spec.controller
    let isHorizontal = spec.isHorizontal
    if isHorizontal && !patch.assigned.contains(.width) && patch.layout.width == .auto
      && patch.layout.flexGrow == 0
    {
      patch.layout.width = .points(Float(controller.viewportExtent))
    } else if !isHorizontal && !patch.assigned.contains(.height) && patch.layout.height == .auto
      && patch.layout.flexGrow == 0
    {
      patch.layout.height = .points(Float(controller.viewportExtent))
    }
    let edgeConfig = session.environment[ScrollEdgeEffectConfigKey.self]
    if edgeConfig.hasExplicitOverride {
      patch.visual.clipFade = edgeConfig.resolvedClipFade(over: patch.visual.clipFade)
      patch.assigned.insert(.clipFade)
    }
    let id = np.nodeID
    var container = session.makeContainerNode(
      path: np, patch: patch, provenance: SourceProvenance(), children: kids
    )
    let ind: ScrollIndicatorVisibility =
      session.environment[ScrollIndicatorsExplicitKey.self]
      ? session.environment.scrollIndicatorsVisibility
      : .automatic
    let defaultAxis: ScrollAxisLock = isHorizontal ? .horizontal : .vertical
    let effectiveAxis = session.environment[ScrollGestureAxisLockKey.self] ?? defaultAxis
    let callback: @AppActor (Float) -> Void =
      spec.onScroll ?? { delta in
        controller.updateScrollOffset(controller.scrollOffset + Double(delta))
      }
    if !isHorizontal {
      container.descriptor.scrollEnabled = true
      container.descriptor.scrollAxisLock = effectiveAxis
      container.descriptor.scrollShowsIndicators = (ind != .hidden)
      let totalExtent = controller.totalContentExtent
      container.descriptor.scrollContentSizeOverride = SIMD2(
        0.0, totalExtent.isFinite ? max(totalExtent, 0.0) : 0.0
      )
      container.descriptor.virtualScrollBaseOffset = controller.scrollOffset
      session.attachScrollCallback(
        callback,
        rowHeight: controller.index.estimatedRowHeight,
        baseOffset: controller.scrollOffset,
        to: id,
        into: &container
      )
    } else {
      session.attachScrollCallback(callback, to: id, into: &container)
    }
    let bucket = session.scrollHost
    let registry = session.environment[ScrollProxyRegistryKey.self]
    var lc = container.lifecycle ?? NodeLifecycleSpec()
    lc.onDisappearHandlers.append { [weak bucket, weak registry] in
      if let bucket {
        bucket.retainedControllers.removeValue(forKey: id)
        bucket.selectionCursors.removeValue(forKey: id)
        bucket.autoMeasureLists.removeValue(forKey: id)
        bucket.virtualListIdentities.removeValue(forKey: id)
        ScrollRuntimeCoordinator.unregister(in: bucket, id: id)
      }
      registry?.unregisterResolver(key: id)
    }
    container.lifecycle = lc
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
    var node =
      lowered.count == 1
      ? lowered[0]
      : session.makeContainerNode(
        path: path, patch: StylePatch(), provenance: SourceProvenance(), children: lowered
      )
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
    data: Data, id: KeyPath<Data.Element, ID>
  ) -> @AppActor (AnyHashable) -> Int? {
    { target in
      guard let typed = target.base as? ID else { return nil }
      return data.enumerated().first { $0.element[keyPath: id] == typed }?.offset
    }
  }
}
