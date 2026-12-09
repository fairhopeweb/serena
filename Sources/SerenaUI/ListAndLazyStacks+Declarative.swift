private import SerenaA11y
private import SerenaCore
internal import SerenaHost
internal import SerenaLayout
private import SerenaMotion
internal import SerenaRuntime

// MARK: - Declarative List Selection Bridge

internal struct DeclarativeListSelectionBridge {
  let isSelected: @AppActor (AnyHashable?, String?) -> Bool
  let handlePointer: @AppActor (PointerEvent, AnyHashable?, String?) -> Void

  @AppActor
  internal static func single<Selection: Hashable & Sendable>(
    _ binding: Binding<Selection?>
  ) -> Self {
    let resolve: (AnyHashable?, String?) -> Selection? = { tag, key in
      if let typed = tag?.base as? Selection { return typed }
      if Selection.self == String.self, let key { return key as? Selection }
      return nil
    }
    return Self(
      isSelected: { tag, key in
        guard let candidate = resolve(tag, key) else { return false }
        return binding.wrappedValue == candidate
      },
      handlePointer: { event, tag, key in
        guard event.phase == .down, (event.button ?? .primary) == .primary,
          let candidate = resolve(tag, key)
        else { return }
        binding.wrappedValue = candidate
      }
    )
  }

  @AppActor
  internal static func multi<Selection: Hashable & Sendable>(
    _ binding: Binding<Set<Selection>>
  ) -> Self {
    let resolve: (AnyHashable?, String?) -> Selection? = { tag, key in
      if let typed = tag?.base as? Selection { return typed }
      if Selection.self == String.self, let key { return key as? Selection }
      return nil
    }
    return Self(
      isSelected: { tag, key in
        guard let candidate = resolve(tag, key) else { return false }
        return binding.wrappedValue.contains(candidate)
      },
      handlePointer: { event, tag, key in
        guard event.phase == .down, (event.button ?? .primary) == .primary,
          let candidate = resolve(tag, key)
        else { return }
        let isCmd =
          (event.modifiers.contains(.meta) || event.modifiers.contains(.control))
          && !event.modifiers.contains(.alt)
        if isCmd {
          var next = binding.wrappedValue
          if next.contains(candidate) { next.remove(candidate) } else { next.insert(candidate) }
          binding.wrappedValue = next
        } else {
          binding.wrappedValue = [candidate]
        }
      }
    )
  }

  @AppActor
  internal func decorateRow(_ node: inout LoweredNode, theme: Theme) {
    let tag = node.selectionTag
    let key = node.descriptor.key
    guard tag != nil || key != nil else { return }
    if isSelected(tag, key) {
      node.semantic.states.insert(.selected)
      if node.descriptor.visual.background == .clear {
        node.descriptor.visual.background = theme.palette.selection
      }
    }
    let handler = handlePointer
    let d = node.descriptor
    let dis = node.semantic.states.contains(.disabled)
    var rec =
      node.action
      ?? ActionRecord(nodeID: d.id, key: d.key, disabled: dis, scrollEnabled: d.scrollEnabled)
    let prev = rec.onPointer
    rec.onPointer = { event, target in
      handler(event, tag, key)
      prev?(event, target)
    }
    node.action = rec
  }
}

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
    let effectiveAxis = session.environment[ScrollGestureAxisLockKey.self] ?? .vertical
    var base = StylePatch(
      layout: CompactStyle(display: .flex, direction: .column),
      visual: NodeVisual(clipToBounds: true),
      scrollEnabled: true,
      scrollAxisLock: effectiveAxis,
      role: .list
    )
    if selection != nil { base.focusable = true }
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let edgeConfig = session.environment[ScrollEdgeEffectConfigKey.self]
    if edgeConfig.hasExplicitOverride {
      merged.visual.clipFade = edgeConfig.resolvedClipFade(over: merged.visual.clipFade)
      merged.assigned.insert(.clipFade)
    }
    session.environment[ContentMarginsEnvironmentKey.self].applyContentPadding(to: &merged)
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
      bucket.observerChainStack = savedChain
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
    var kids = styleDeclarativeListRows(
      rawKids, selection: selection, containerPath: np, session: session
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
    var node = session.makeContainerNode(
      path: np, patch: merged, provenance: SourceProvenance(), children: kids
    )
    let cfg = ScrollLayoutHelpers.NodeConfig(
      position: session.environment[ScrollPositionBindingKey.self],
      updatePosition: true,
      indicators: session.environment.scrollIndicatorsVisibility,
      targetBehavior: session.environment.scrollTargetBehavior,
      updateTargetBehavior: true,
      handled: true
    )
    ScrollLayoutHelpers.configure(&node, cfg, session: session)
    return [node]
  }

  private static func styleDeclarativeListRows(
    _ rawKids: [LoweredNode],
    selection: DeclarativeListSelectionBridge?,
    containerPath: StructuralPath,
    session: LoweringSession
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let isRow: (LoweredNode) -> Bool = { n in
      n.descriptor.style.position != .absolute
        && n.semantic.role != .heading
        && n.semantic.role != .separator
    }
    let rowTotal = rawKids.reduce(0) { $0 + (isRow($1) ? 1 : 0) }
    var result: [LoweredNode] = []
    result.reserveCapacity(rawKids.count * 2)
    var rowIndex = 0
    var previousWasRow = false

    for raw in rawKids {
      var child = raw
      if isRow(child) {
        if previousWasRow {
          result.append(makeRowDivider(path: containerPath, index: rowIndex, session: session))
        }
        if child.descriptor.style.alignSelf == nil {
          child.descriptor.style.alignSelf = .stretch
        }
        if child.descriptor.style.padding == .zero {
          child.descriptor.style.padding = EdgeInsets(
            top: theme.spacing.xs,
            leading: theme.spacing.sm,
            bottom: theme.spacing.xs,
            trailing: theme.spacing.sm
          )
        }
        if child.semantic.role == .generic || child.semantic.role == .group
          || child.semantic.role == .text
        {
          child.semantic.role = .listItem
          child.descriptor.role = SemanticRole.listItem.jsonName
        }
        child.semantic.setIndex = rowIndex
        child.semantic.setSize = rowTotal
        selection?.decorateRow(&child, theme: theme)
        rowIndex += 1
        previousWasRow = true
      } else {
        if child.semantic.role == .heading && child.descriptor.style.alignSelf == nil {
          child.descriptor.style.alignSelf = .stretch
        }
        previousWasRow = false
      }
      result.append(child)
    }
    return result
  }

  private static func makeRowDivider(
    path: StructuralPath,
    index: Int,
    session: LoweringSession
  ) -> LoweredNode {
    var patch = StylePatch(role: .separator)
    patch.layout.height = .points(1)
    patch.layout.alignSelf = .stretch
    patch.layout.flexShrink = 0
    patch.visual.background = session.environment.theme.palette.border.scaledOpacity(by: 0.4)
    let divPath = path.child(tag: 0x29, value: UInt64(bitPattern: Int64(index)))
    return session.makeLeafNode(
      path: divPath, patch: patch, text: nil, provenance: SourceProvenance()
    )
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
