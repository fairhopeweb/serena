private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Declarative List Selection Bridge & Keyboard Navigation

internal struct DeclarativeSelectableRow {
  let tag: AnyHashable?
  let key: String?
}

internal struct DeclarativeListSelectionBridge {
  let isMulti: Bool
  let isSelected: @AppActor (AnyHashable?, String?) -> Bool
  let matchesSelectable: @AppActor (AnyHashable?, String?) -> Bool
  let handlePointer:
    @AppActor (PointerEvent, Int, [DeclarativeSelectableRow], NodeID, ScrollHostBucket) -> Void
  let handleSelect: @AppActor (Int, [DeclarativeSelectableRow], NodeID, ScrollHostBucket) -> Void
  let handleKeyDown:
    @AppActor (KeyEvent, [DeclarativeSelectableRow], NodeID, ScrollHostBucket) -> Bool

  @AppActor
  internal static func single<Selection: Hashable & Sendable>(
    _ binding: Binding<Selection?>
  ) -> Self {
    let resolve: (AnyHashable?, String?) -> Selection? = { tag, key in
      if let typed = tag?.base as? Selection { return typed }
      if Selection.self == String.self, let key { return key as? Selection }
      return nil
    }
    let selectPrimary:
      @AppActor (Int, [DeclarativeSelectableRow], NodeID, ScrollHostBucket) -> Void = {
        rowIdx, rows, listID, bucket in
        guard rowIdx >= 0 && rowIdx < rows.count,
          let candidate = resolve(rows[rowIdx].tag, rows[rowIdx].key)
        else { return }
        bucket.selectionCursors[listID] = (rowIdx, rowIdx)
        binding.wrappedValue = candidate
      }
    return Self(
      isMulti: false,
      isSelected: { tag, key in
        guard let candidate = resolve(tag, key) else { return false }
        return binding.wrappedValue == candidate
      },
      matchesSelectable: { tag, key in
        resolve(tag, key) != nil
      },
      handlePointer: { event, rowIdx, rows, listID, bucket in
        guard event.phase == .down, (event.button ?? .primary) == .primary else { return }
        selectPrimary(rowIdx, rows, listID, bucket)
      },
      handleSelect: selectPrimary,
      handleKeyDown: { event, rows, listID, bucket in
        Self.handleSelectionKey(
          event: event,
          rows: rows,
          listID: listID,
          bucket: bucket,
          isMulti: false,
          resolve: resolve,
          getSelected: { binding.wrappedValue.map { [$0] } ?? [] },
          setSelected: { set, cursorValue in binding.wrappedValue = cursorValue ?? set.first }
        )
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
    let selectPrimary:
      @AppActor (Int, [DeclarativeSelectableRow], NodeID, ScrollHostBucket) -> Void = {
        rowIdx, rows, listID, bucket in
        guard rowIdx >= 0 && rowIdx < rows.count,
          let candidate = resolve(rows[rowIdx].tag, rows[rowIdx].key)
        else { return }
        bucket.selectionCursors[listID] = (rowIdx, rowIdx)
        binding.wrappedValue = [candidate]
      }
    return Self(
      isMulti: true,
      isSelected: { tag, key in
        guard let candidate = resolve(tag, key) else { return false }
        return binding.wrappedValue.contains(candidate)
      },
      matchesSelectable: { tag, key in
        resolve(tag, key) != nil
      },
      handlePointer: { event, rowIdx, rows, listID, bucket in
        guard event.phase == .down, (event.button ?? .primary) == .primary,
          rowIdx >= 0 && rowIdx < rows.count,
          let candidate = resolve(rows[rowIdx].tag, rows[rowIdx].key)
        else { return }
        let isCmd =
          (event.modifiers.contains(.meta) || event.modifiers.contains(.control))
          && !event.modifiers.contains(.alt)
        if event.modifiers.contains(.shift) {
          let cur = Self.resolvedCursor(
            listID: listID, rows: rows, bucket: bucket, resolve: resolve,
            selected: binding.wrappedValue
          )
          Self.applyRange(
            target: rowIdx, extend: true, additive: isCmd, currentCursor: cur,
            rows: rows, listID: listID, bucket: bucket, resolve: resolve,
            getSelected: { binding.wrappedValue },
            setSelected: { next, _ in binding.wrappedValue = next }
          )
          return
        }
        if isCmd {
          bucket.selectionCursors[listID] = (rowIdx, rowIdx)
          var next = binding.wrappedValue
          if next.contains(candidate) { next.remove(candidate) } else { next.insert(candidate) }
          binding.wrappedValue = next
        } else {
          selectPrimary(rowIdx, rows, listID, bucket)
        }
      },
      handleSelect: selectPrimary,
      handleKeyDown: { event, rows, listID, bucket in
        Self.handleSelectionKey(
          event: event,
          rows: rows,
          listID: listID,
          bucket: bucket,
          isMulti: true,
          resolve: resolve,
          getSelected: { binding.wrappedValue },
          setSelected: { next, _ in binding.wrappedValue = next }
        )
      }
    )
  }

  @AppActor
  internal static func isRowInteractive(_ node: LoweredNode) -> Bool {
    !node.environmentDisabled
      && !node.semantic.states.contains(.disabled)
      && node.action?.disabled != true
      && !node.semantic.states.contains(.hidden)
      && node.descriptor.style.display != .none
      && !node.descriptor.visual.isVisuallyHidden
      && node.descriptor.visual.allowsHitTesting
  }

  @AppActor
  internal func decorateRow(
    _ node: inout LoweredNode,
    selectableIndex: Int?,
    allSelectableRows: [DeclarativeSelectableRow],
    listID: NodeID,
    listDisabled: Bool,
    bucket: ScrollHostBucket,
    listStyle: ListStyle,
    theme: Theme
  ) {
    let tag = node.selectionTag
    let key = node.descriptor.key
    guard tag != nil || key != nil, matchesSelectable(tag, key) else { return }
    if isSelected(tag, key) {
      node.semantic.states.insert(.selected)
      if node.descriptor.visual.background == .clear {
        node.descriptor.visual.background = theme.palette.selection
      }
      if listStyle == .sidebar && node.descriptor.visual.cornerRadii == .zero {
        node.descriptor.visual.cornerRadius = theme.radii.md
      }
    }
    let rowDisabled = listDisabled || node.environmentDisabled
    guard !rowDisabled, let selectableIndex, Self.isRowInteractive(node) else {
      if rowDisabled {
        node.semantic.states.insert(.disabled)
        node.semantic.states.remove(.focusable)
        node.action?.disabled = true
        LoweringSession.synchronizeSupportedActions(for: &node)
      }
      return
    }
    let pointerHandler = handlePointer
    let selectHandler = handleSelect
    let d = node.descriptor
    var rec =
      node.action
      ?? ActionRecord(
        nodeID: d.id,
        key: node.semantic.key ?? d.key,
        disabled: false,
        scrollEnabled: d.scrollEnabled
      )
    let prevPointer = rec.onPointer
    rec.onPointer = { [weak bucket] event, target in
      if let bucket {
        pointerHandler(event, selectableIndex, allSelectableRows, listID, bucket)
      }
      prevPointer?(event, target)
    }
    let prevSelect = rec.onSelect
    rec.onSelect = { [weak bucket] in
      if let bucket {
        selectHandler(selectableIndex, allSelectableRows, listID, bucket)
      }
      prevSelect?()
    }
    node.action = rec
    LoweringSession.synchronizeSupportedActions(for: &node)
  }

  @AppActor
  private static func handleSelectionKey<Selection: Hashable>(
    event: KeyEvent,
    rows: [DeclarativeSelectableRow],
    listID: NodeID,
    bucket: ScrollHostBucket,
    isMulti: Bool,
    resolve: (AnyHashable?, String?) -> Selection?,
    getSelected: @AppActor () -> Set<Selection>,
    setSelected: @AppActor (Set<Selection>, Selection?) -> Void
  ) -> Bool {
    let total = rows.count
    guard total > 0 else { return false }
    let shift = event.modifiers.contains(.shift)
    let isCmd =
      (event.modifiers.contains(.meta) || event.modifiers.contains(.control))
      && !event.modifiers.contains(.alt)
    if isCmd && event.code == .a && !shift {
      guard isMulti else { return false }
      let st = bucket.selectionCursors[listID] ?? (nil, nil)
      let nextCursor = validIndex(st.cursor, count: total) ?? (total - 1)
      let nextAnchor = validIndex(st.anchor, count: total) ?? 0
      bucket.selectionCursors[listID] = (nextCursor, nextAnchor)
      var all: Set<Selection> = []
      for row in rows {
        if let val = resolve(row.tag, row.key) { all.insert(val) }
      }
      setSelected(all, resolve(rows[nextCursor].tag, rows[nextCursor].key))
      return true
    }

    let cur = resolvedCursor(
      listID: listID, rows: rows, bucket: bucket, resolve: resolve, selected: getSelected()
    )
    let target: Int
    switch event.code {
    case .arrowDown: target = cur.map { min(total - 1, $0 + 1) } ?? 0
    case .arrowUp: target = cur.map { max(0, $0 - 1) } ?? (total - 1)
    case .home: target = 0
    case .end: target = total - 1
    default: return false
    }
    applyRange(
      target: target, extend: shift && isMulti, additive: false, currentCursor: cur,
      rows: rows, listID: listID, bucket: bucket, resolve: resolve,
      getSelected: getSelected, setSelected: setSelected
    )
    return true
  }

  @AppActor
  private static func applyRange<Selection: Hashable>(
    target: Int,
    extend: Bool,
    additive: Bool,
    currentCursor: Int?,
    rows: [DeclarativeSelectableRow],
    listID: NodeID,
    bucket: ScrollHostBucket,
    resolve: (AnyHashable?, String?) -> Selection?,
    getSelected: @AppActor () -> Set<Selection>,
    setSelected: @AppActor (Set<Selection>, Selection?) -> Void
  ) {
    let total = rows.count
    guard target >= 0 && target < total, let targetVal = resolve(rows[target].tag, rows[target].key)
    else { return }
    if extend {
      let anchor =
        validIndex(bucket.selectionCursors[listID]?.anchor, count: total)
        ?? validIndex(currentCursor, count: total)
        ?? target
      let lo = min(anchor, target)
      let hi = max(anchor, target)
      bucket.selectionCursors[listID] = (target, anchor)
      var next: Set<Selection> = additive ? getSelected() : []
      for idx in lo...hi {
        if let val = resolve(rows[idx].tag, rows[idx].key) {
          next.insert(val)
        }
      }
      setSelected(next, targetVal)
    } else {
      bucket.selectionCursors[listID] = (target, target)
      setSelected([targetVal], targetVal)
    }
  }

  @AppActor
  private static func resolvedCursor<Selection: Hashable>(
    listID: NodeID,
    rows: [DeclarativeSelectableRow],
    bucket: ScrollHostBucket,
    resolve: (AnyHashable?, String?) -> Selection?,
    selected: Set<Selection>
  ) -> Int? {
    let total = rows.count
    if let stored = validIndex(bucket.selectionCursors[listID]?.cursor, count: total) {
      return stored
    }
    guard !selected.isEmpty else { return nil }
    for idx in 0..<total {
      if let val = resolve(rows[idx].tag, rows[idx].key), selected.contains(val) {
        return idx
      }
    }
    return nil
  }

  private static func validIndex(_ index: Int?, count: Int) -> Int? {
    index.flatMap { ($0 >= 0 && $0 < count) ? $0 : nil }
  }
}
