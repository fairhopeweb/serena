private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
public import SerenaRuntime

// MARK: - List Selection Engine

internal struct ListSelectionBridge {
  let isSelected: @AppActor (Int) -> Bool
  let handleKeyDown: @AppActor (KeyEvent, NodeID, ListController, ScrollHostBucket) -> Bool
  let handleRowPointer: @AppActor (PointerEvent, Int, NodeID, ScrollHostBucket) -> Void

  @AppActor
  internal func decorateRowNode(
    _ node: inout LoweredNode,
    _ rowIndex: Int,
    _ listNodeID: NodeID,
    _ bucket: ScrollHostBucket,
    _ listStyle: ListStyle,
    _ theme: Theme
  ) {
    if isSelected(rowIndex) {
      node.semantic.states.insert(.selected)
      if node.descriptor.visual.background == .clear {
        node.descriptor.visual.background = theme.palette.selection
      }
      if listStyle == .sidebar && node.descriptor.visual.cornerRadii == .zero {
        node.descriptor.visual.cornerRadius = theme.radii.md
      }
    }
    let handler = handleRowPointer
    let d = node.descriptor
    let dis = node.semantic.states.contains(.disabled)
    var rec =
      node.action
      ?? ActionRecord(nodeID: d.id, key: d.key, disabled: dis, scrollEnabled: d.scrollEnabled)
    let prev = rec.onPointer
    rec.onPointer = { [weak bucket] event, target in
      if let bucket { handler(event, rowIndex, listNodeID, bucket) }
      prev?(event, target)
    }
    node.action = rec
  }
}

private enum SelectionMode<ID: Hashable> {
  case multi(Binding<Set<ID>>)
  case single(Binding<ID?>)
}

private struct SelectionSpec<ID: Hashable> {
  let count: Int
  let multi: Bool
  let get: @AppActor () -> Set<ID>
  let boundRow: (@AppActor () -> Int?)?
  let set: @AppActor (Set<ID>, ID?) -> Void
  let idAt: @AppActor (Int) -> ID
  let onActivate: (@AppActor (ID) -> Void)?
}

@AppActor
internal enum ListSelectionEngine {
  internal static let maxSelectAll = 100_000

  fileprivate static func makeBridge<ID: Hashable>(
    _ count: Int,
    _ mode: SelectionMode<ID>,
    _ idAt: @escaping @AppActor (Int) -> ID,
    _ onActivate: (@AppActor (ID) -> Void)?,
    boundRow: (@AppActor () -> Int?)? = nil
  ) -> ListSelectionBridge {
    let (multi, get, set): (Bool, @AppActor () -> Set<ID>, @AppActor (Set<ID>, ID?) -> Void) =
      switch mode {
      case .multi(let b): (true, { b.wrappedValue }, { next, _ in b.wrappedValue = next })
      case .single(let b):
        (false, { b.wrappedValue.map { [$0] } ?? [] }, { b.wrappedValue = $1 ?? $0.first })
      }
    let s = SelectionSpec(
      count: count,
      multi: multi,
      get: get,
      boundRow: boundRow,
      set: set,
      idAt: idAt,
      onActivate: onActivate
    )
    return ListSelectionBridge(
      isSelected: { $0 >= 0 && $0 < s.count && s.get().contains(s.idAt($0)) },
      handleKeyDown: { Self.handleKey($0, s, $1, $2, $3) },
      handleRowPointer: { Self.handlePointer($0, $1, s, $2, $3) }
    )
  }

  private static func isCmd(_ m: KeyModifiers) -> Bool {
    (m.contains(.meta) || m.contains(.control)) && !m.contains(.alt)
  }

  private static func validIndex(_ idx: Int?, count: Int) -> Int? {
    idx.flatMap { ($0 >= 0 && $0 < count) ? $0 : nil }
  }

  private static func remember<ID: Hashable>(
    _ cursor: Int, _ anchor: Int, _ s: SelectionSpec<ID>, _ listID: NodeID,
    _ bucket: ScrollHostBucket
  ) {
    bucket.selectionCursors[listID] = (cursor, anchor)
    if bucket.virtualListIdentities[listID]?.rowKeyProvider != nil {
      bucket.selectedKeys[listID] = (AnyHashable(s.idAt(cursor)), AnyHashable(s.idAt(anchor)))
    }
  }

  private static func handleKey<ID: Hashable>(
    _ e: KeyEvent,
    _ s: SelectionSpec<ID>,
    _ listID: NodeID,
    _ controller: ListController,
    _ bucket: ScrollHostBucket
  ) -> Bool {
    let total = s.count
    guard total > 0 else { return false }
    let shift = e.modifiers.contains(.shift)
    if Self.isCmd(e.modifiers) && e.code == .a && !shift {
      guard s.multi && total <= Self.maxSelectAll else { return false }
      let st = bucket.selectionCursors[listID] ?? (nil, nil)
      let nextCursor = Self.validIndex(st.cursor, count: total) ?? (total - 1)
      let nextAnchor = Self.validIndex(st.anchor, count: total) ?? 0
      remember(nextCursor, nextAnchor, s, listID, bucket)
      s.set(Set((0..<total).map(s.idAt)), s.idAt(nextCursor))
      return true
    }
    let cur = Self.resolvedCursor(listID, s, bucket)
    let est = max(1.0, controller.index.estimatedRowHeight)
    let rawPage = (controller.viewportExtent / est).rounded(.down)
    let maxStep = Double(max(1, total - 1))
    let page = Int(rawPage.isFinite ? min(max(1.0, rawPage), maxStep) : 1.0)
    let target: Int
    switch e.code {
    case .arrowDown: target = cur.map { min(total - 1, $0 + 1) } ?? 0
    case .arrowUp: target = cur.map { max(0, $0 - 1) } ?? (total - 1)
    case .pageDown: target = min(total - 1, (cur ?? 0) + page)
    case .pageUp: target = max(0, (cur ?? (total - 1)) - page)
    case .home: target = 0
    case .end: target = total - 1
    case .enter, .numpadEnter, .space:
      guard !e.isRepeat else { return true }
      let id = s.idAt(cur ?? 0)
      if s.get().isEmpty { s.set([id], id) }
      s.onActivate?(id)
      return true
    default: return false
    }
    Self.applyRange(target, shift, false, cur, s, listID, bucket)
    controller.ensureVisible(rowIndex: target)
    return true
  }

  private static func handlePointer<ID: Hashable>(
    _ e: PointerEvent,
    _ row: Int,
    _ s: SelectionSpec<ID>,
    _ listID: NodeID,
    _ bucket: ScrollHostBucket
  ) {
    guard e.phase == .down, (e.button ?? .primary) == .primary, row >= 0 && row < s.count else {
      return
    }
    let cmd = Self.isCmd(e.modifiers)
    if e.modifiers.contains(.shift) && s.multi {
      Self.applyRange(row, true, cmd, Self.resolvedCursor(listID, s, bucket), s, listID, bucket)
      return
    }
    let id = s.idAt(row)
    remember(row, row, s, listID, bucket)
    if cmd && s.multi {
      var next = s.get()
      if next.contains(id) { next.remove(id) } else { next.insert(id) }
      s.set(next, id)
    } else {
      s.set([id], id)
      if e.clickCount >= 2 { s.onActivate?(id) }
    }
  }

  private static func applyRange<ID: Hashable>(
    _ target: Int,
    _ extend: Bool,
    _ additive: Bool,
    _ cur: Int?,
    _ s: SelectionSpec<ID>,
    _ listID: NodeID,
    _ bucket: ScrollHostBucket
  ) {
    let total = s.count
    guard target >= 0 && target < total else { return }
    if extend && s.multi {
      let validAnchor = Self.validIndex(bucket.selectionCursors[listID]?.anchor, count: total)
      let anchor = validAnchor ?? Self.validIndex(cur, count: total) ?? target
      let lo = min(anchor, target)
      let hi = max(anchor, target)
      guard hi - lo + 1 <= Self.maxSelectAll else {
        remember(target, target, s, listID, bucket)
        let id = s.idAt(target)
        s.set([id], id)
        return
      }
      remember(target, anchor, s, listID, bucket)
      var next: Set<ID> = additive ? s.get() : []
      for i in lo...hi { next.insert(s.idAt(i)) }
      s.set(next, s.idAt(target))
    } else {
      remember(target, target, s, listID, bucket)
      let id = s.idAt(target)
      s.set([id], id)
    }
  }

  private static func resolvedCursor<ID: Hashable>(
    _ listID: NodeID,
    _ s: SelectionSpec<ID>,
    _ bucket: ScrollHostBucket
  ) -> Int? {
    let total = s.count
    // A search or hunk jump can change the binding independently of pointer navigation.
    if let boundRow = s.boundRow { return Self.validIndex(boundRow(), count: total) }
    let stored = Self.validIndex(bucket.selectionCursors[listID]?.cursor, count: total)
    if s.multi, let stored { return stored }
    let sel = s.get()
    guard !sel.isEmpty else { return nil }
    if let stored, sel.contains(s.idAt(stored)) { return stored }
    if !s.multi, let id = sel.first,
      let i = bucket.retainedControllers[listID]?.rowIndex(for: AnyHashable(id))
    {
      remember(i, i, s, listID, bucket)
      return i
    }
    let limit = s.multi ? min(total, Self.maxSelectAll) : total
    for i in 0..<limit where sel.contains(s.idAt(i)) {
      if !s.multi { remember(i, i, s, listID, bucket) }
      return i
    }
    return nil
  }
}

// MARK: - Indexed Selection & Collection List Initializers

extension List {
  @AppActor
  public init(
    count: Int,
    controller: ListController? = nil,
    sections: [ListSectionDescriptor] = [],
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    overscan: Int = 4,
    autoMeasureRowHeights: Bool = false,
    selection: Binding<Int?>,
    onActivate: (@AppActor (Int) -> Void)? = nil,
    sectionHeader: (@AppActor (ListSectionDescriptor) -> any View)? = nil,
    rowCopyText: (@AppActor (Int) -> String?)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Int) -> RowContent
  ) {
    let safeCount = max(0, count)
    let bridge = ListSelectionEngine.makeBridge(
      safeCount, .single(selection), { $0 }, onActivate, boundRow: { selection.wrappedValue }
    )
    self.init(
      indexed: IndexedSpec(
        count: safeCount,
        controller: controller,
        sections: sections,
        estimatedRowHeight: estimatedRowHeight,
        spacing: spacing.isFinite ? max(spacing, 0) : 0,
        overscan: max(0, overscan),
        explicitScrollOffset: nil,
        onScroll: nil,
        rowBuilder: rowContent,
        sectionHeaderBuilder: sectionHeader,
        data: nil,
        selectionBridge: bridge,
        autoMeasureRowHeights: autoMeasureRowHeights, rowCopyText: rowCopyText
      )
    )
  }

  @AppActor
  public init(
    count: Int,
    controller: ListController? = nil,
    sections: [ListSectionDescriptor] = [],
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    overscan: Int = 4,
    autoMeasureRowHeights: Bool = false,
    selection: Binding<Set<Int>>,
    onActivate: (@AppActor (Int) -> Void)? = nil,
    sectionHeader: (@AppActor (ListSectionDescriptor) -> any View)? = nil,
    rowCopyText: (@AppActor (Int) -> String?)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Int) -> RowContent
  ) {
    let safeCount = max(0, count)
    let bridge = ListSelectionEngine.makeBridge(safeCount, .multi(selection), { $0 }, onActivate)
    self.init(
      indexed: IndexedSpec(
        count: safeCount,
        controller: controller,
        sections: sections,
        estimatedRowHeight: estimatedRowHeight,
        spacing: spacing.isFinite ? max(spacing, 0) : 0,
        overscan: max(0, overscan),
        explicitScrollOffset: nil,
        onScroll: nil,
        rowBuilder: rowContent,
        sectionHeaderBuilder: sectionHeader,
        data: nil,
        selectionBridge: bridge,
        autoMeasureRowHeights: autoMeasureRowHeights, rowCopyText: rowCopyText
      )
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    controller: ListController? = nil,
    selection: Binding<Set<ID>>? = nil,
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    autoMeasureRowHeights: Bool = false,
    onActivate: (@AppActor (ID) -> Void)? = nil,
    rowCopyText: (@AppActor (ID) -> String?)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Data.Element) -> RowContent
  ) {
    let m = selection.map(SelectionMode.multi)
    self.init(
      data, id, controller, m, (estimatedRowHeight, spacing, autoMeasureRowHeights),
      onActivate, rowCopyText, rowContent
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    controller: ListController? = nil,
    selection: Binding<ID?>,
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    autoMeasureRowHeights: Bool = false,
    onActivate: (@AppActor (ID) -> Void)? = nil,
    rowCopyText: (@AppActor (ID) -> String?)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Data.Element) -> RowContent
  ) {
    let m = SelectionMode.single(selection)
    self.init(
      data, id, controller, m, (estimatedRowHeight, spacing, autoMeasureRowHeights),
      onActivate, rowCopyText, rowContent
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    _ data: Data,
    controller: ListController? = nil,
    selection: Binding<Set<Data.Element.ID>>? = nil,
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    autoMeasureRowHeights: Bool = false,
    onActivate: (@AppActor (Data.Element.ID) -> Void)? = nil,
    rowCopyText: (@AppActor (Data.Element.ID) -> String?)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Data.Element) -> RowContent
  ) where Data.Element: Identifiable {
    let m = selection.map(SelectionMode.multi)
    self.init(
      data, \.id, controller, m, (estimatedRowHeight, spacing, autoMeasureRowHeights),
      onActivate, rowCopyText, rowContent
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    _ data: Data,
    controller: ListController? = nil,
    selection: Binding<Data.Element.ID?>,
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    autoMeasureRowHeights: Bool = false,
    onActivate: (@AppActor (Data.Element.ID) -> Void)? = nil,
    rowCopyText: (@AppActor (Data.Element.ID) -> String?)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Data.Element) -> RowContent
  ) where Data.Element: Identifiable {
    let m = SelectionMode.single(selection)
    self.init(
      data, \.id, controller, m, (estimatedRowHeight, spacing, autoMeasureRowHeights),
      onActivate, rowCopyText, rowContent
    )
  }

  @AppActor
  private init<Data: RandomAccessCollection, ID: Hashable>(
    _ data: Data,
    _ id: KeyPath<Data.Element, ID>,
    _ controller: ListController?,
    _ mode: SelectionMode<ID>?,
    _ metrics: (rowH: Double, spacing: Float, autoMeasure: Bool),
    _ onActivate: (@AppActor (ID) -> Void)?,
    _ rowCopyText: (@AppActor (ID) -> String?)?,
    _ rowContent: @escaping @AppActor (Data.Element) -> RowContent
  ) {
    let idAt: @AppActor (Int) -> ID = {
      data[data.index(data.startIndex, offsetBy: $0)][keyPath: id]
    }
    let bridge = mode.map { ListSelectionEngine.makeBridge(data.count, $0, idAt, onActivate) }
    let copyAt: (@AppActor (Int) -> String?)?
    if let rowCopyText {
      copyAt = { index in rowCopyText(idAt(index)) }
    } else {
      copyAt = nil
    }
    self.init(
      indexed: IndexedSpec(
        count: data.count,
        controller: controller,
        sections: [],
        estimatedRowHeight: metrics.rowH,
        spacing: metrics.spacing.isFinite ? max(metrics.spacing, 0) : 0,
        overscan: 4,
        explicitScrollOffset: nil,
        onScroll: nil,
        rowBuilder: { rowContent(data[data.index(data.startIndex, offsetBy: $0)]) },
        sectionHeaderBuilder: nil,
        data: ListRowSource(data, id: id),
        selectionBridge: bridge,
        autoMeasureRowHeights: metrics.autoMeasure,
        rowCopyText: copyAt
      )
    )
  }
}
