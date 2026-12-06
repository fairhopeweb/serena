private import SerenaA11y
private import SerenaCore
internal import SerenaHost
internal import SerenaLayout
public import SerenaRuntime

// MARK: - ListSectionDescriptor, StickySectionCursor, & GridColumnSpec

/// Virtualized section metadata for sectioned `List` layouts and sticky headers.
@frozen
public struct ListSectionDescriptor: Sendable, Equatable, Hashable {
  public let id: String
  public let headerHeight: Double
  public let startIndex: Int
  public let rowCount: Int

  public init(id: String, headerHeight: Double, startIndex: Int, rowCount: Int) {
    self.id = id
    self.headerHeight = headerHeight.isFinite ? max(0.0, headerHeight) : 0.0
    self.startIndex = max(0, startIndex)
    self.rowCount = max(0, rowCount)
  }

  public var endIndex: Int {
    let (sum, overflow) = startIndex.addingReportingOverflow(rowCount)
    return overflow ? Int.max : sum
  }

  public var rowRange: Range<Int> { startIndex..<endIndex }
}

internal struct StickySectionState {
  var cursorY: Float = 0
  var seen: Set<NodeID> = []
  var depth = 0
  var autoPinned: [NodeID: (explicitMin: Bool, explicitMax: Bool, estHeight: Float)] = [:]
}

@AppActor
internal enum StickySectionCursor {
  internal static func beginContainer(_ id: NodeID, in bucket: ScrollHostBucket) {
    bucket.stickyStates[id] = StickySectionState()
  }

  internal static func endContainer(_ id: NodeID, in bucket: ScrollHostBucket) {
    bucket.stickyStates.removeValue(forKey: id)
  }

  internal static func enterSection(in scrollerID: NodeID, bucket: ScrollHostBucket) -> Bool {
    var st = bucket.stickyStates[scrollerID] ?? StickySectionState()
    let isNested = st.depth > 0
    st.depth += 1
    bucket.stickyStates[scrollerID] = st
    return isNested
  }

  internal static func exitSection(in scrollerID: NodeID, bucket: ScrollHostBucket) {
    guard var st = bucket.stickyStates[scrollerID] else { return }
    st.depth = max(0, st.depth - 1)
    bucket.stickyStates[scrollerID] = st
  }

  internal static func advanceCursor(
    for sectionID: NodeID,
    in scrollerID: NodeID,
    to maxY: Float,
    bucket: ScrollHostBucket
  ) {
    var st = bucket.stickyStates[scrollerID] ?? StickySectionState()
    if st.seen.contains(sectionID) {
      st.cursorY = 0
      st.seen.removeAll()
    }
    st.seen.insert(sectionID)
    if maxY.isFinite { st.cursorY = max(st.cursorY, maxY) }
    bucket.stickyStates[scrollerID] = st
  }

  internal static func allocateRange(
    for sectionID: NodeID,
    headerID: NodeID,
    in scrollerID: NodeID,
    estimatedHeight: Float,
    explicitMin: Bool,
    explicitMax: Bool,
    bucket: ScrollHostBucket
  ) -> (minY: Float, maxY: Float) {
    var st = bucket.stickyStates[scrollerID] ?? StickySectionState()
    if st.seen.contains(sectionID) {
      st.cursorY = 0
      st.seen.removeAll()
    }
    st.seen.insert(sectionID)
    let safeEst = estimatedHeight.isFinite ? max(0, estimatedHeight) : 0
    let start = st.cursorY
    let end = start + safeEst
    st.cursorY = end
    st.autoPinned[headerID] = (explicitMin, explicitMax, safeEst)
    bucket.stickyStates[scrollerID] = st
    return (start, end)
  }

  internal static func reconcileSiblingOffsets(
    in kids: inout [LoweredNode],
    scrollerID: NodeID,
    bucket: ScrollHostBucket,
    session: LoweringSession
  ) {
    guard let st = bucket.stickyStates[scrollerID], !st.autoPinned.isEmpty else { return }
    let sRect = session.previousLayoutRect(for: scrollerID)
    var runningY: Float = 0
    for i in kids.indices {
      if kids[i].descriptor.style.position == .absolute { continue }
      let cid = kids[i].descriptor.id
      let measuredY: Float? =
        if let sRect, let r = session.previousLayoutRect(for: cid) { r.y - sRect.y } else { nil }
      let topY = measuredY ?? runningY
      if let info = st.autoPinned[cid], var pin = kids[i].descriptor.visual.stickyPin,
        pin.scrollContainerID == scrollerID
      {
        if !info.explicitMin { pin.minContentY = topY }
        if !info.explicitMax { pin.maxContentY = max(pin.minContentY, topY + info.estHeight) }
        kids[i].descriptor.visual.stickyPin = pin
      }
      let extent =
        session.previousLayoutRect(for: cid)?.height
        ?? ScrollLayoutHelpers.estimateNode(kids[i], false)
      runningY = topY + (extent.isFinite ? max(0, extent) : 0)
    }
  }
}

/// Column sizing specification for virtualized `LazyVGrid` layouts.
@frozen
public enum GridColumnSpec: Sendable, Equatable, Hashable {
  case fixed(Float)
  case flexible(minimum: Float = 10, maximum: Float = .infinity)
  case adaptive(minimum: Float, maximum: Float = .infinity)

  private static func resolveMax(_ hi: Float, minWidth sLo: Float) -> Float {
    if hi.isNaN || hi == .infinity { return .greatestFiniteMagnitude }
    if hi == -.infinity || hi < sLo { return sLo }
    return hi
  }

  internal static func resolve(
    _ specs: [GridColumnSpec],
    availableWidth: Float,
    columnSpacing: Float
  ) -> [(x: Float, width: Float)] {
    let safeW = (availableWidth.isFinite && availableWidth >= 0) ? availableWidth : 320
    let gap = (columnSpacing.isFinite && columnSpacing >= 0) ? columnSpacing : 0
    let activeSpecs = specs.isEmpty ? [Self.flexible()] : specs
    var expanded: [(minW: Float, maxW: Float, isFixed: Bool)] = []
    for spec in activeSpecs {
      switch spec {
      case .fixed(let w):
        let c = (w.isFinite && w > 0) ? w : 44
        expanded.append((c, c, true))
      case .flexible(let lo, let hi):
        let sLo = (lo.isFinite && lo > 0) ? lo : 10
        expanded.append((sLo, Self.resolveMax(hi, minWidth: sLo), false))
      case .adaptive(let lo, let hi):
        let sLo = (lo.isFinite && lo > 0) ? lo : 44
        let sHi = Self.resolveMax(hi, minWidth: sLo)
        let denom = Double(sLo) + Double(gap)
        let rawFit = denom > 0 ? ((Double(safeW) + Double(gap)) / denom).rounded(.down) : 1.0
        let clampedFit = rawFit.isFinite ? min(max(1.0, rawFit), 256.0) : 1.0
        for _ in 0..<Int(clampedFit) { expanded.append((sLo, sHi, false)) }
      }
    }
    let fixedSum = expanded.reduce(Float(0)) { $0 + ($1.isFixed ? $1.minW : 0) }
    let flexCount = expanded.reduce(0) { $0 + ($1.isFixed ? 0 : 1) }
    let free = max(0, safeW - gap * Float(max(1, expanded.count) - 1) - fixedSum)
    let share = flexCount > 0 ? free / Float(flexCount) : 0
    var x: Float = 0
    return expanded.map { item in
      let w = item.isFixed ? item.minW : min(item.maxW, max(item.minW, share))
      let track = (x: x, width: w)
      x += w + gap
      return track
    }
  }
}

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
    _ theme: Theme
  ) {
    if isSelected(rowIndex) {
      node.semantic.states.insert(.selected)
      if node.descriptor.visual.background == .clear {
        node.descriptor.visual.background = theme.palette.selection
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
    _ onActivate: (@AppActor (ID) -> Void)?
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
      bucket.selectionCursors[listID] = (nextCursor, nextAnchor)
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
    case .enter, .space:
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
    bucket.selectionCursors[listID] = (row, row)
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
        bucket.selectionCursors[listID] = (target, target)
        let id = s.idAt(target)
        s.set([id], id)
        return
      }
      bucket.selectionCursors[listID] = (target, anchor)
      var next: Set<ID> = additive ? s.get() : []
      for i in lo...hi { next.insert(s.idAt(i)) }
      s.set(next, s.idAt(target))
    } else {
      bucket.selectionCursors[listID] = (target, target)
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
    if let stored = Self.validIndex(bucket.selectionCursors[listID]?.cursor, count: total) {
      return stored
    }
    let sel = s.get()
    guard !sel.isEmpty else { return nil }
    for i in 0..<min(total, Self.maxSelectAll) where sel.contains(s.idAt(i)) { return i }
    return nil
  }
}

// MARK: - Collection & Selection List Initializers

extension List {
  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    controller: ListController? = nil,
    selection: Binding<Set<ID>>? = nil,
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    onActivate: (@AppActor (ID) -> Void)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Data.Element) -> RowContent
  ) {
    let m = selection.map(SelectionMode.multi)
    self.init(data, id, controller, m, (estimatedRowHeight, spacing), onActivate, rowContent)
  }

  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    controller: ListController? = nil,
    selection: Binding<ID?>,
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    onActivate: (@AppActor (ID) -> Void)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Data.Element) -> RowContent
  ) {
    let m = SelectionMode.single(selection)
    self.init(data, id, controller, m, (estimatedRowHeight, spacing), onActivate, rowContent)
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    _ data: Data,
    controller: ListController? = nil,
    selection: Binding<Set<Data.Element.ID>>? = nil,
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    onActivate: (@AppActor (Data.Element.ID) -> Void)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Data.Element) -> RowContent
  ) where Data.Element: Identifiable {
    let m = selection.map(SelectionMode.multi)
    self.init(data, \.id, controller, m, (estimatedRowHeight, spacing), onActivate, rowContent)
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    _ data: Data,
    controller: ListController? = nil,
    selection: Binding<Data.Element.ID?>,
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    onActivate: (@AppActor (Data.Element.ID) -> Void)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Data.Element) -> RowContent
  ) where Data.Element: Identifiable {
    let m = SelectionMode.single(selection)
    self.init(data, \.id, controller, m, (estimatedRowHeight, spacing), onActivate, rowContent)
  }

  @AppActor
  private init<Data: RandomAccessCollection, ID: Hashable>(
    _ data: Data,
    _ id: KeyPath<Data.Element, ID>,
    _ controller: ListController?,
    _ mode: SelectionMode<ID>?,
    _ metrics: (rowH: Double, spacing: Float),
    _ onActivate: (@AppActor (ID) -> Void)?,
    _ rowContent: @escaping @AppActor (Data.Element) -> RowContent
  ) {
    let idAt: @AppActor (Int) -> ID = {
      data[data.index(data.startIndex, offsetBy: $0)][keyPath: id]
    }
    let bridge = mode.map { ListSelectionEngine.makeBridge(data.count, $0, idAt, onActivate) }
    self.init(
      count: data.count,
      controller: controller,
      estimatedRowHeight: metrics.rowH,
      spacing: metrics.spacing,
      rowBuilder: { rowContent(data[data.index(data.startIndex, offsetBy: $0)]) },
      idResolver: LazyStackHelpers.makeCollectionIDResolver(data: data, id: id),
      rowKeyProvider: { AnyHashable(idAt($0)) },
      selectionBridge: bridge
    )
  }
}
