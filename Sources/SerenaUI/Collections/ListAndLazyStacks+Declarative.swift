private import SerenaA11y
private import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
private import SerenaMotion
internal import SerenaRuntime

// MARK: - Declarative List & Lazy Container Lowering

@AppActor
internal enum DeclarativeListHelpers {
  internal static func lowerDeclarativeList<Content: View>(
    content: Content,
    selection: DeclarativeListSelectionBridge?,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let listStyle = session.environment.listStyle
    let effectiveAxis = session.environment[ScrollGestureAxisLockKey.self] ?? .vertical
    var merged = buildDeclarativeListPatch(
      listStyle: listStyle, effectiveAxis: effectiveAxis, hasSelection: selection != nil,
      overlayPatch: overlayPatch, session: session
    )
    let np = session.resolvePath(path, key: merged.id)
    let id = np.nodeID
    let bucket = session.scrollHost
    let savedChain = bucket.observerChainStack
    let hasOuterObserver = !savedChain.isEmpty
    bucket.observerChainStack = []
    session.activeScrollContainerStack.append((nodeID: id, key: merged.id))
    let prevAxis = bucket.activeScrollAxes[id]
    bucket.activeScrollAxes[id] = effectiveAxis
    StickySectionCursor.beginContainer(id, in: bucket)
    defer {
      _ = session.activeScrollContainerStack.popLast()
      bucket.activeScrollAxes[id] = prevAxis
      StickySectionCursor.endContainer(id, in: bucket)
    }

    let rawKids = session.withContainerDepth { s in
      s.withParentStackAxis(.vertical) { s in
        s.withPinnedViews(.sectionHeaders) { s in
          s.withIsolatedScrollChildEnvironment { s in
            s.lowerView(content, path: np.child(0), overlayPatch: nil)
          }
        }
      }
    }
    var selectableRows: [DeclarativeSelectableRow] = []
    let listDisabled = merged.disabled || !session.environment.isEnabled
    var kids = styleDeclarativeListRows(
      rawKids, selection: selection, listID: id, listDisabled: listDisabled, bucket: bucket,
      listStyle: listStyle, containerPath: np, selectableRows: &selectableRows, session: &session
    )
    ScrollLayoutHelpers.preventScrollAxisShrink(in: &kids, axisLock: effectiveAxis)
    if effectiveAxis != .horizontal {
      StickySectionCursor.reconcileSiblingOffsets(
        in: &kids, scrollerID: id, bucket: bucket, session: session
      )
    }
    if session.isCommit && !hasOuterObserver {
      ScrollRuntimeCoordinator.pruneObservers(in: bucket, for: id, keeping: [])
    }
    bucket.observerChainStack = savedChain
    return [
      finishDeclarativeListNode(
        path: np, patch: &merged, children: kids, selection: selection,
        selectableRows: selectableRows, bucket: bucket, session: session
      )
    ]
  }

  private static func buildDeclarativeListPatch(
    listStyle: ListStyle,
    effectiveAxis: ScrollAxisLock,
    hasSelection: Bool,
    overlayPatch: StylePatch?,
    session: LoweringSession
  ) -> StylePatch {
    var base = StylePatch(
      layout: CompactStyle(display: .flex, direction: .column),
      visual: NodeVisual(clipToBounds: true),
      scrollEnabled: true,
      scrollAxisLock: effectiveAxis,
      role: .list
    )
    applyListContainerStyle(listStyle, theme: session.environment.theme, to: &base)
    if hasSelection { base.focusable = true }
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let edgeConfig = session.environment[ScrollEdgeEffectConfigKey.self]
    if edgeConfig.hasExplicitOverride {
      merged.visual.clipFade = edgeConfig.resolvedClipFade(over: merged.visual.clipFade)
      merged.assigned.insert(.clipFade)
    }
    session.environment[ContentMarginsEnvironmentKey.self].applyContentPadding(to: &merged)
    return merged
  }

  private static func finishDeclarativeListNode(
    path np: StructuralPath,
    patch merged: inout StylePatch,
    children kids: [LoweredNode],
    selection: DeclarativeListSelectionBridge?,
    selectableRows: [DeclarativeSelectableRow],
    bucket: ScrollHostBucket,
    session: LoweringSession
  ) -> LoweredNode {
    let id = np.nodeID
    if let selection, !selectableRows.isEmpty {
      let prevKeyDown = merged.onKeyDown
      let capturedRows = selectableRows
      merged.onKeyDown = { [weak bucket] event in
        if let bucket, selection.handleKeyDown(event, capturedRows, id, bucket) {
          return true
        }
        return prevKeyDown?(event) ?? false
      }
      merged.assigned.insert(.onKeyDown)
    }
    var node = session.makeContainerNode(
      path: np, patch: merged, provenance: SourceProvenance(), children: kids
    )
    if selection != nil {
      var lc = node.lifecycle ?? NodeLifecycleSpec()
      lc.onDisappearHandlers.append { [weak bucket] in
        bucket?.selectionCursors.removeValue(forKey: id)
      }
      node.lifecycle = lc
    }
    let cfg = ScrollLayoutHelpers.NodeConfig(
      position: session.environment[ScrollPositionBindingKey.self],
      updatePosition: true,
      indicators: session.environment.scrollIndicatorsVisibility,
      targetBehavior: session.environment.scrollTargetBehavior,
      updateTargetBehavior: true,
      handled: true
    )
    ScrollLayoutHelpers.configure(&node, cfg, session: session)
    ScrollLayoutHelpers.applyBehavior(to: &node, session: session)
    return node
  }

  private static func applyListContainerStyle(
    _ style: ListStyle,
    theme: Theme,
    to patch: inout StylePatch
  ) {
    switch style {
    case .automatic, .plain:
      break
    case .inset:
      patch.layout.padding = EdgeInsets(
        top: theme.spacing.xs, leading: theme.spacing.sm,
        bottom: theme.spacing.xs, trailing: theme.spacing.sm
      )
    case .insetGrouped:
      patch.layout.padding = EdgeInsets(
        top: theme.spacing.sm, leading: theme.spacing.md,
        bottom: theme.spacing.sm, trailing: theme.spacing.md
      )
      patch.visual.background = theme.palette.canvas
    case .sidebar:
      patch.layout.padding = EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
      patch.layout.rowGap = 2
    }
  }

  private static func styleDeclarativeListRows(
    _ rawKids: [LoweredNode],
    selection: DeclarativeListSelectionBridge?,
    listID: NodeID,
    listDisabled: Bool,
    bucket: ScrollHostBucket,
    listStyle: ListStyle,
    containerPath: StructuralPath,
    selectableRows: inout [DeclarativeSelectableRow],
    session: inout LoweringSession
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let isRow: (LoweredNode) -> Bool = { n in
      n.descriptor.style.position != .absolute
        && n.semantic.role != .heading
        && n.semantic.role != .separator
    }
    let rowTotal = rawKids.reduce(0) { $0 + (isRow($1) ? 1 : 0) }
    let selectableIndexByRaw = Self.collectSelectableRows(
      from: rawKids, isRow: isRow, selection: selection, listDisabled: listDisabled,
      into: &selectableRows
    )
    let defaultDivVisible = listStyle != .sidebar
    let defaultDivColor = theme.palette.border.scaledOpacity(by: 0.4)
    var result: [LoweredNode] = []
    result.reserveCapacity(rawKids.count * 2)
    var rowIndex = 0
    var previousRow: LoweredNode?

    for (rawIdx, raw) in rawKids.enumerated() {
      var child = raw
      if isRow(child) {
        if let prev = previousRow,
          ListRowChromeHelpers.shouldShowSeparator(
            between: prev, and: child, defaultVisible: defaultDivVisible
          )
        {
          let divPath = containerPath.child(tag: 0x29, value: UInt64(bitPattern: Int64(rowIndex)))
          result.append(
            ListRowChromeHelpers.makeSeparatorNode(
              between: prev, and: child, defaultColor: defaultDivColor,
              path: divPath, session: session
            )
          )
        }
        applyRowLayoutAndRole(
          &child, rowIndex: rowIndex, rowTotal: rowTotal, listStyle: listStyle, theme: theme
        )
        selection?.decorateRow(
          &child, selectableIndex: selectableIndexByRaw[rawIdx],
          allSelectableRows: selectableRows, listID: listID, listDisabled: listDisabled,
          bucket: bucket, listStyle: listStyle, theme: theme
        )
        let decorated = ListRowChromeHelpers.applyRowBackgroundIfNeeded(
          child,
          path: containerPath.child(tag: 0x2A, value: UInt64(bitPattern: Int64(rowIndex))),
          in: &session
        )
        rowIndex += 1
        previousRow = decorated
        result.append(decorated)
      } else {
        if child.semantic.role == .heading && child.descriptor.style.alignSelf == nil {
          child.descriptor.style.alignSelf = .stretch
        }
        previousRow = nil
        result.append(child)
      }
    }
    return result
  }

  private static func collectSelectableRows(
    from rawKids: [LoweredNode],
    isRow: (LoweredNode) -> Bool,
    selection: DeclarativeListSelectionBridge?,
    listDisabled: Bool,
    into selectableRows: inout [DeclarativeSelectableRow]
  ) -> [Int: Int] {
    var indexByRaw: [Int: Int] = [:]
    guard let selection, !listDisabled else { return indexByRaw }
    for (idx, child) in rawKids.enumerated() where isRow(child) {
      if DeclarativeListSelectionBridge.isRowInteractive(child),
        selection.matchesSelectable(child.selectionTag, child.descriptor.key)
      {
        indexByRaw[idx] = selectableRows.count
        selectableRows.append(
          DeclarativeSelectableRow(tag: child.selectionTag, key: child.descriptor.key)
        )
      }
    }
    return indexByRaw
  }

  private static func applyRowLayoutAndRole(
    _ child: inout LoweredNode,
    rowIndex: Int,
    rowTotal: Int,
    listStyle: ListStyle,
    theme: Theme
  ) {
    if child.descriptor.style.alignSelf == nil {
      child.descriptor.style.alignSelf = .stretch
    }
    if let rowStyle = child.listRowStyle, rowStyle.hasExplicitRowInsets,
      let customInsets = rowStyle.rowInsets
    {
      child.descriptor.style.padding = customInsets
    } else if child.descriptor.style.padding == .zero {
      child.descriptor.style.padding =
        listStyle == .sidebar
        ? EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        : EdgeInsets(
          top: theme.spacing.xs,
          leading: theme.spacing.sm,
          bottom: theme.spacing.xs,
          trailing: theme.spacing.sm
        )
    }
    if listStyle == .insetGrouped && child.descriptor.visual.background == .clear {
      child.descriptor.visual.background = theme.palette.surface
    }
    if child.semantic.role == .generic || child.semantic.role == .group
      || child.semantic.role == .text
    {
      child.semantic.role = .listItem
      child.descriptor.role = SemanticRole.listItem.jsonName
    }
    child.semantic.setIndex = rowIndex
    child.semantic.setSize = rowTotal
  }

  internal static func lowerDeclarativeLinearStack<Content: View>(
    isHorizontal: Bool,
    alignItems: AlignItems,
    spacing: Float?,
    pinnedViews: PinnedScrollableViews,
    content: Content,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let resolvedSpacing = spacing.flatMap { $0.isFinite ? max($0, 0) : nil } ?? 0
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = isHorizontal ? .row : .column
    base.layout.alignItems = alignItems
    base.layout.rowGap = resolvedSpacing
    base.layout.columnGap = resolvedSpacing
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let axis: Axis = isHorizontal ? .horizontal : .vertical
    let previousEnclosing = session.enclosingStackAxis
    session.enclosingStackAxis = axis
    var children = session.withContainerDepth { s in
      s.withParentStackAxis(axis) { s in
        s.withPinnedViews(pinnedViews) { s in
          s.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
        }
      }
    }
    session.enclosingStackAxis = previousEnclosing
    if !isHorizontal, let scrollerID = session.currentScrollContainerID,
      session.scrollHost.activeScrollAxes[scrollerID] != .horizontal
    {
      StickySectionCursor.reconcileSiblingOffsets(
        in: &children, scrollerID: scrollerID, bucket: session.scrollHost, session: session
      )
    }
    return [
      session.makeContainerNode(
        path: nodePath, patch: merged, provenance: SourceProvenance(), children: children
      )
    ]
  }
}

extension DeclarativeListHelpers {
  internal static func lowerDeclarativeVGrid<Content: View>(
    columns: [GridItem],
    alignment: HorizontalAlignment,
    spacing: Float?,
    pinnedViews: PinnedScrollableViews,
    content: Content,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let rowGap = spacing.flatMap { $0.isFinite ? max($0, 0) : nil } ?? 8
    let colGap = GridItem.defaultTrackSpacing(in: columns, fallback: rowGap)
    var base = StylePatch()
    base.layout.display = .grid
    base.layout.alignItems = .stretch
    base.layout.rowGap = rowGap
    base.layout.columnGap = colGap
    base.role = .group
    _ = alignment
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let availW = Float(
      LazyStackHelpers.resolveExtent(nodePath.nodeID, merged.layout.width, nil, true, session)
    )
    let tracks = GridItem.resolveGridTracks(
      columns, availableExtent: availW, defaultSpacing: colGap
    )
    merged.gridColumns = tracks
    let colCount = max(1, tracks.count)
    var children = session.withContainerDepth { s in
      s.withParentStackAxis(nil) { s in
        s.withPinnedViews(pinnedViews) { s in
          s.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
        }
      }
    }
    let spanAll = UInt16(min(colCount, Int(UInt16.max)))
    for i in children.indices {
      if children[i].semantic.role == .heading || children[i].descriptor.visual.stickyPin != nil {
        children[i].descriptor.style.gridColumnSpan = spanAll
      } else if children[i].semantic.role == .generic {
        children[i].semantic.role = .cell
        children[i].descriptor.role = SemanticRole.cell.jsonName
      }
    }
    return [
      session.makeContainerNode(
        path: nodePath, patch: merged, provenance: SourceProvenance(), children: children
      )
    ]
  }

  internal static func lowerDeclarativeHGrid<Content: View>(
    rows: [GridItem],
    alignment: VerticalAlignment,
    spacing: Float?,
    pinnedViews: PinnedScrollableViews,
    content: Content,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let colGap = spacing.flatMap { $0.isFinite ? max($0, 0) : nil } ?? 8
    let rowGap = GridItem.defaultTrackSpacing(in: rows, fallback: colGap)
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .row
    base.layout.alignItems = alignment.alignItems
    base.layout.columnGap = colGap
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let availH = Float(
      LazyStackHelpers.resolveExtent(nodePath.nodeID, merged.layout.height, nil, false, session)
    )
    let resolvedRows = GridItem.resolve(rows, availableExtent: availH, defaultSpacing: rowGap)
    let rowCount = max(1, resolvedRows.count)
    let rawChildren = session.withContainerDepth { s in
      s.withParentStackAxis(nil) { s in
        s.withPinnedViews(pinnedViews) { s in
          s.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
        }
      }
    }
    let columns = buildHGridColumns(
      rawChildren: rawChildren,
      resolvedRows: resolvedRows,
      rowCount: rowCount,
      rowGap: rowGap,
      nodePath: nodePath,
      session: session
    )
    return [
      session.makeContainerNode(
        path: nodePath, patch: merged, provenance: SourceProvenance(), children: columns
      )
    ]
  }

  private static func buildHGridColumns(
    rawChildren: [LoweredNode],
    resolvedRows: [GridItem.ResolvedTrack],
    rowCount: Int,
    rowGap: Float,
    nodePath: StructuralPath,
    session: LoweringSession
  ) -> [LoweredNode] {
    var columns: [LoweredNode] = []
    var currentCol: [LoweredNode] = []
    var colIndex = 0
    func flushColumn() {
      guard !currentCol.isEmpty else { return }
      var colPatch = StylePatch(role: .group)
      colPatch.layout.display = .flex
      colPatch.layout.direction = .column
      colPatch.layout.rowGap = rowGap
      colPatch.layout.flexShrink = 0
      let colPath = nodePath.child(tag: 0x2B, value: UInt64(bitPattern: Int64(colIndex)))
      columns.append(
        session.makeContainerNode(
          path: colPath, patch: colPatch, provenance: SourceProvenance(), children: currentCol
        )
      )
      currentCol.removeAll(keepingCapacity: true)
      colIndex += 1
    }
    for var child in rawChildren {
      if child.semantic.role == .heading {
        flushColumn()
        child.descriptor.style.flexShrink = 0
        columns.append(child)
        continue
      }
      let r = currentCol.count
      let track = resolvedRows[min(r, resolvedRows.count - 1)]
      if child.descriptor.style.height == .auto {
        child.descriptor.style.height = .points(track.extent)
      }
      child.descriptor.style.flexShrink = 0
      if child.semantic.role == .generic {
        child.semantic.role = .cell
        child.descriptor.role = SemanticRole.cell.jsonName
      }
      currentCol.append(child)
      if currentCol.count == rowCount { flushColumn() }
    }
    flushColumn()
    return columns
  }
}
