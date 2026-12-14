public import Observation
private import SerenaA11y
private import SerenaCore
package import SerenaLayout
private import SerenaMotion
public import SerenaRuntime

// MARK: - ListController

/// `@AppActor`-isolated observable controller for a virtual list with variable row heights.
@AppActor
@Observable
public final class ListController {
  package let index: VariableHeightIndex
  public private(set) var scrollOffset: Double
  @ObservationIgnored private var _viewportExtent: Double
  @ObservationIgnored private var _overscan: Int

  public var viewportExtent: Double {
    get {
      access(keyPath: \.viewportExtent)
      return _viewportExtent
    }
    set {
      let safe = newValue.isFinite ? max(0.0, newValue) : 0.0
      withMutation(keyPath: \.viewportExtent) {
        _viewportExtent = safe
      }
    }
  }

  public var overscan: Int {
    get {
      access(keyPath: \.overscan)
      return _overscan
    }
    set {
      let safe = max(0, newValue)
      withMutation(keyPath: \.overscan) {
        _overscan = safe
      }
    }
  }
  public private(set) var materializedRange: Range<Int>
  public private(set) var windowCommitCount: UInt64 = 1

  public init(
    count: Int,
    estimatedRowHeight: Double = 44.0,
    spacing: Double = 0.0,
    viewportExtent: Double = 600.0,
    overscan: Int = 4,
    initialScrollOffset: Double = 0.0
  ) {
    let est = estimatedRowHeight
    let idx = VariableHeightIndex(count: count, estimatedRowHeight: est, spacing: spacing)
    let safeView = viewportExtent.isFinite ? max(0.0, viewportExtent) : 600.0
    let safeOver = max(0, overscan)
    let maxOff = max(0.0, idx.totalContentExtent - safeView)
    let safeOff = initialScrollOffset.isFinite ? min(max(initialScrollOffset, 0.0), maxOff) : 0.0
    self.index = idx
    self._viewportExtent = safeView
    self._overscan = safeOver
    self.scrollOffset = safeOff
    self.materializedRange = idx.visibleRange(
      viewportOffset: safeOff,
      viewportExtent: safeView,
      overscan: safeOver
    )
  }

  public var count: Int { index.count }
  /// Number of rows whose measured heights differ from the estimate.
  public var measuredRowCount: Int { index.measuredCount }
  public var totalContentExtent: Double { index.totalContentExtent }
  public var maxScrollOffset: Double { max(0.0, index.totalContentExtent - viewportExtent) }

  /// Returns `false` while visible rows at `newOffset` remain strictly inside `materializedRange`.
  public func needsWindowCommit(forScrollOffset newOffset: Double) -> Bool {
    guard count > 0 && viewportExtent > 0.0 else { return !materializedRange.isEmpty }
    let lo = materializedRange.lowerBound
    let hi = materializedRange.upperBound
    if lo < 0 || hi > count { return true }
    let vis = index.visibleRange(
      viewportOffset: clampOffset(newOffset),
      viewportExtent: viewportExtent,
      overscan: 0
    )
    guard !vis.isEmpty else { return !materializedRange.isEmpty }
    guard !materializedRange.isEmpty else { return true }
    if vis.lowerBound < lo || vis.upperBound > hi { return true }
    let safeOver = max(0, overscan)
    if safeOver == 0 { return false }
    let m = safeOver >= 2 ? 1 : 0
    return (lo > 0 && vis.lowerBound <= lo + m) || (hi < count && vis.upperBound >= hi - m)
  }

  /// Updates `scrollOffset` and recomputes `materializedRange` only when `needsWindowCommit`.
  @discardableResult
  public func updateScrollOffset(_ newOffset: Double) -> Bool {
    let clamped = clampOffset(newOffset)
    let shouldRecompute = needsWindowCommit(forScrollOffset: clamped)
    if clamped == scrollOffset && !shouldRecompute {
      return false
    }
    ScrollDirtyScope.$isActive.withValue(true) {
      scrollOffset = clamped
      if shouldRecompute { recomputeMaterializedRange() }
    }
    return shouldRecompute
  }

  /// Records a measured row height while keeping the anchor row pixel-locked with zero scroll jump.
  @discardableResult
  public func reportMeasuredHeight(at rowIndex: Int, height: Double, anchorIndex: Int? = nil)
    -> Double
  {
    guard rowIndex >= 0 && rowIndex < count && height.isFinite else { return 0.0 }
    var adjustedOffset = scrollOffset
    let delta = index.updateMeasuredHeightAnchored(
      at: rowIndex,
      height: height,
      scrollOffset: &adjustedOffset,
      anchorIndex: anchorIndex ?? index.rowIndex(atOffset: scrollOffset)
    )
    if delta != 0.0 {
      let clamped = clampOffset(adjustedOffset)
      if clamped != scrollOffset { scrollOffset = clamped }
      if needsWindowCommit(forScrollOffset: scrollOffset) { recomputeMaterializedRange() }
    }
    return delta
  }

  /// Resolves target scroll offset for `rowIndex` in `O(log N)`.
  public func resolveTargetOffset(rowIndex: Int, anchor: ScrollAnchor = .top) -> Double {
    guard count > 0 else { return 0.0 }
    let idx = min(max(rowIndex, 0), count - 1)
    let top = index.offset(of: idx)
    let rowH = index.height(at: idx)
    let raw: Double =
      switch anchor {
      case .top, .leading: top
      case .center: top + (rowH - viewportExtent) * 0.5
      case .bottom, .trailing: top + rowH - viewportExtent
      }
    return clampOffset(raw)
  }

  @discardableResult
  public func scrollTo(rowIndex: Int, anchor: ScrollAnchor = .top) -> Double {
    let target = resolveTargetOffset(rowIndex: rowIndex, anchor: anchor)
    updateScrollOffset(target)
    return target
  }

  public func ensureVisible(rowIndex: Int) {
    guard count > 0 && viewportExtent > 0 else { return }
    let idx = min(max(rowIndex, 0), count - 1)
    let top = index.offset(of: idx)
    let bottom = top + index.height(at: idx)
    if top < scrollOffset {
      updateScrollOffset(top)
    } else if bottom > scrollOffset + viewportExtent {
      updateScrollOffset(bottom - viewportExtent)
    }
  }

  public func updateViewportExtent(_ newExtent: Double) {
    let safe = newExtent.isFinite ? max(0.0, newExtent) : 0.0
    let zeroEdge = (safe == 0.0) != (viewportExtent == 0.0)
    guard zeroEdge || abs(safe - viewportExtent) > 0.5 else { return }
    viewportExtent = safe
    scrollOffset = clampOffset(scrollOffset)
    recomputeMaterializedRange()
  }

  public func reset(count: Int) {
    index.reset(count: count)
    scrollOffset = clampOffset(scrollOffset)
    recomputeMaterializedRange()
  }

  internal func clampOffset(_ raw: Double) -> Double {
    guard raw.isFinite else { return raw == .infinity ? maxScrollOffset : 0.0 }
    return min(max(raw, 0.0), maxScrollOffset)
  }

  internal func recomputeMaterializedRange() {
    let next = index.visibleRange(
      viewportOffset: scrollOffset,
      viewportExtent: viewportExtent,
      overscan: overscan
    )
    if next != materializedRange {
      materializedRange = next
      windowCommitCount &+= 1
    }
  }
}

// MARK: - List

/// Scrollable list supporting both declarative `@ViewBuilder` composition (`Section`, `ForEach`,
/// static rows) and high-scale 1,000,000+ row `O(log N)` Fenwick-tree virtualization with 120 Hz
/// scroll sync, sticky section headers, `ScrollPosition`, `ScrollViewReader`, and selection.
public struct List<RowContent: View>: PrimitiveView, ViewLowerable {
  internal struct IndexedSpec {
    let count: Int
    let controller: ListController?
    let sections: [ListSectionDescriptor]
    let estimatedRowHeight: Double
    let spacing: Float
    let overscan: Int
    let explicitScrollOffset: Double?
    let onScroll: (@AppActor (Float) -> Void)?
    let rowBuilder: @AppActor (Int) -> RowContent
    let sectionHeaderBuilder: (@AppActor (ListSectionDescriptor) -> any View)?
    let idResolver: (@AppActor (AnyHashable) -> Int?)?
    let rowKeyProvider: (@AppActor (Int) -> AnyHashable)?
    let selectionBridge: ListSelectionBridge?
    let autoMeasureRowHeights: Bool
  }

  internal enum Storage {
    case declarative(content: RowContent, selection: DeclarativeListSelectionBridge?)
    case indexed(IndexedSpec)
  }

  internal let storage: Storage

  public init(
    @ViewBuilder content: () -> RowContent
  ) {
    self.storage = .declarative(content: content(), selection: nil)
  }

  @AppActor
  public init<Selection: Hashable & Sendable>(
    selection: Binding<Selection?>?,
    @ViewBuilder content: () -> RowContent
  ) {
    let bridge = selection.map { DeclarativeListSelectionBridge.single($0) }
    self.storage = .declarative(content: content(), selection: bridge)
  }

  @AppActor
  public init<Selection: Hashable & Sendable>(
    selection: Binding<Set<Selection>>?,
    @ViewBuilder content: () -> RowContent
  ) {
    let bridge = selection.map { DeclarativeListSelectionBridge.multi($0) }
    self.storage = .declarative(content: content(), selection: bridge)
  }

  public init(
    count: Int,
    controller: ListController? = nil,
    sections: [ListSectionDescriptor] = [],
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    overscan: Int = 4,
    autoMeasureRowHeights: Bool = false,
    scrollOffset: Double? = nil,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    sectionHeader: (@AppActor (ListSectionDescriptor) -> any View)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Int) -> RowContent
  ) {
    let safeOffset = scrollOffset.map { $0.isFinite ? max($0, 0.0) : 0.0 }
    self.storage = .indexed(
      IndexedSpec(
        count: max(0, count),
        controller: controller,
        sections: sections,
        estimatedRowHeight: estimatedRowHeight,
        spacing: spacing.isFinite ? max(spacing, 0) : 0,
        overscan: max(0, overscan),
        explicitScrollOffset: safeOffset,
        onScroll: onScroll,
        rowBuilder: rowContent,
        sectionHeaderBuilder: sectionHeader,
        idResolver: nil,
        rowKeyProvider: nil,
        selectionBridge: nil,
        autoMeasureRowHeights: autoMeasureRowHeights
      )
    )
  }

  internal init(indexed spec: IndexedSpec) {
    self.storage = .indexed(spec)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    switch storage {
    case .declarative(let content, let selection):
      return DeclarativeListHelpers.lowerDeclarativeList(
        content: content,
        selection: selection,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .indexed(let spec):
      return lowerIndexed(spec, in: &session, path: path, overlayPatch: overlayPatch)
    }
  }

  @AppActor
  private func lowerIndexed(
    _ spec: IndexedSpec,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = LazyStackHelpers.basePatch(isHorizontal: false, count: spec.count)
    base.role = .list
    if spec.selectionBridge != nil { base.focusable = true }
    var patch = base
    if let overlayPatch { patch.formMerge(with: overlayPatch) }
    session.environment[ContentMarginsEnvironmentKey.self].applyContentPadding(to: &patch)
    let nodePath = session.resolvePath(path, key: patch.id)
    let listID = nodePath.nodeID
    let effectiveOverscan = spec.onScroll != nil ? max(spec.overscan, 8) : spec.overscan
    let prep = LazyStackHelpers.PrepareSpec(
      count: spec.count,
      extent: spec.estimatedRowHeight,
      spacing: Double(spec.spacing),
      overscan: effectiveOverscan,
      isHorizontal: false,
      explicitScrollOffset: spec.explicitScrollOffset
    )
    let active = LazyStackHelpers.prepare(
      spec.controller, listID, prep, patch.layout.height, session
    )
    LazyStackHelpers.connect(listID, active, false, spec.sections, spec.idResolver, session)
    let bucket = session.scrollHost
    let children = session.withIsolatedScrollChildEnvironment { s in
      var lowered = lowerRows(
        spec, active, nodePath: nodePath, listID: listID, bucket: bucket, session: &s
      )
      if !spec.sections.isEmpty {
        lowered.append(
          contentsOf: lowerSections(spec, active, nodePath: nodePath, session: &s))
      }
      return lowered
    }
    if let bridge = spec.selectionBridge {
      let prev = patch.onKeyDown
      patch.onKeyDown = { [weak bucket] event in
        guard let bucket else { return prev?(event) ?? false }
        return bridge.handleKeyDown(event, listID, active, bucket) || (prev?(event) ?? false)
      }
    }
    let fin = LazyStackHelpers.FinishSpec(
      controller: active, isHorizontal: false, onScroll: spec.onScroll
    )
    return [LazyStackHelpers.finish(nodePath, patch, children, fin, session)]
  }

  @AppActor
  private func lowerRows(
    _ spec: IndexedSpec,
    _ controller: ListController,
    nodePath: StructuralPath,
    listID: NodeID,
    bucket: ScrollHostBucket,
    session: inout LoweringSession
  ) -> [LoweredNode] {
    let scrollOffset = controller.scrollOffset
    let lo = min(max(0, controller.materializedRange.lowerBound), spec.count)
    let hi = min(max(lo, controller.materializedRange.upperBound), spec.count)
    let listStyle = session.environment.listStyle
    var measuredRows: [(nodeID: NodeID, index: Int)] = []
    if spec.autoMeasureRowHeights && session.isCommit {
      measuredRows.reserveCapacity(hi - lo)
    }
    var runningOffset = lo < hi ? controller.index.offset(of: lo) : 0.0
    let rowSpacing = controller.index.spacing
    var nodes: [LoweredNode] = []
    nodes.reserveCapacity(hi - lo)
    for idx in lo..<hi {
      let basePath = nodePath.child(tag: 0x22, value: UInt64(bitPattern: Int64(idx)))
      let rowPath: StructuralPath =
        if let key = spec.rowKeyProvider?(idx) { basePath.child(id: key) } else { basePath }
      let lowered = session.withContainerDepth {
        $0.lowerView(spec.rowBuilder(idx), path: rowPath, overlayPatch: nil)
      }
      let rowHeight = controller.index.height(at: idx)
      let top = Float(runningOffset - scrollOffset)
      runningOffset += rowHeight + rowSpacing
      let insets = PositionInsets(top: top, right: 0, left: 0)
      let sz: (Dimension?, Dimension?) =
        spec.autoMeasureRowHeights
        ? (nil, nil)
        : (nil, .points(Float(rowHeight)))
      let meta = (idx, controller.count, SemanticRole.listItem)
      var rowNode = LazyStackHelpers.position(lowered, insets, sz, meta, rowPath, session)
      spec.selectionBridge?.decorateRowNode(
        &rowNode, idx, listID, bucket, listStyle, session.environment.theme
      )
      if spec.autoMeasureRowHeights && session.isCommit {
        measuredRows.append((nodeID: rowNode.descriptor.id, index: idx))
      }
      nodes.append(rowNode)
    }
    if session.isCommit {
      if spec.autoMeasureRowHeights {
        bucket.autoMeasureLists[listID] = (controller: controller, rows: measuredRows)
      } else {
        bucket.autoMeasureLists.removeValue(forKey: listID)
      }
      bucket.recordVirtualListIdentity(
        id: listID, count: spec.count, range: lo..<hi,
        keyProvider: spec.rowKeyProvider, children: nodes
      )
    }
    return nodes
  }

  @AppActor
  private func lowerSections(
    _ spec: IndexedSpec,
    _ controller: ListController,
    nodePath: StructuralPath,
    session: inout LoweringSession
  ) -> [LoweredNode] {
    let rowTotal = controller.count
    guard rowTotal > 0 && controller.viewportExtent > 0 else { return [] }
    let validSections = spec.sections.filter {
      $0.headerHeight.isFinite && $0.headerHeight > 0 && $0.startIndex < rowTotal
    }
    guard !validSections.isEmpty else { return [] }
    let spans = validSections.enumerated().map { idx, sec in
      let sY = controller.index.offset(of: sec.startIndex)
      let eIdx = min(sec.endIndex, rowTotal)
      let eY = max(sY + sec.headerHeight, controller.index.offset(of: eIdx))
      return StickySectionSpan(
        sectionIndex: idx,
        headerHeight: sec.headerHeight,
        sectionStart: sY,
        sectionEnd: eY
      )
    }
    let offset = controller.scrollOffset
    let sticky = StickySectionMath.activePinnedHeader(in: spans, scrollOffset: offset)
    return validSections.enumerated().compactMap { idx, sec -> LoweredNode? in
      let span = spans[idx]
      let pinned = sticky?.sectionIndex == idx
      guard
        pinned
          || (span.sectionEnd > offset && span.sectionStart < offset + controller.viewportExtent)
      else { return nil }
      let contentY = pinned ? (sticky?.pinnedOffset ?? span.sectionStart) : span.sectionStart
      let hPath = nodePath.child(tag: 0x26, value: UInt64(bitPattern: Int64(idx)))
      let view: any View =
        spec.sectionHeaderBuilder?(sec)
        ?? Text(sec.id).background(session.environment.theme.palette.surfaceSubtle)
      let lowered = session.withContainerDepth {
        $0.lowerView(view, path: hPath, overlayPatch: nil)
      }
      let insets = PositionInsets(top: Float(contentY - offset), right: 0, left: 0)
      let sz: (Dimension?, Dimension?) = (nil, .points(Float(sec.headerHeight)))
      let meta = (idx, validSections.count, SemanticRole.heading)
      var node = LazyStackHelpers.position(lowered, insets, sz, meta, hPath, session)
      node.descriptor.visual.zIndex = max(node.descriptor.visual.zIndex, 10)
      return node
    }
  }
}
