public import Observation
private import SerenaA11y
private import SerenaCore
public import SerenaLayout
private import SerenaMotion
public import SerenaRuntime

// MARK: - Section

/// Scrollable section pairing a 120 Hz GPU-pinned sticky header (`StickyPinSpec` + `.zIndex(10)`),
/// body content, and an optional footer.
public struct Section<Header: View, Content: View, Footer: View>: PrimitiveView, ViewLowerable {
  public let pinTop: Float
  public let minContentY: Float?
  public let maxContentY: Float?
  public let stickyHeader: Bool
  public let header: Header
  public let content: Content
  public let footer: Footer

  public init(
    pinTop: Float = 0,
    minContentY: Float? = nil,
    maxContentY: Float? = nil,
    stickyHeader: Bool = true,
    @ViewBuilder content: () -> Content,
    @ViewBuilder header: () -> Header,
    @ViewBuilder footer: () -> Footer
  ) {
    self.pinTop = pinTop.isFinite ? pinTop : 0
    self.minContentY = minContentY.flatMap { $0.isFinite ? $0 : nil }
    self.maxContentY = maxContentY.flatMap { $0.isFinite ? $0 : nil }
    self.stickyHeader = stickyHeader
    self.header = header()
    self.content = content()
    self.footer = footer()
  }

  public init(
    pinTop: Float = 0,
    minContentY: Float? = nil,
    maxContentY: Float? = nil,
    stickyHeader: Bool = true,
    @ViewBuilder content: () -> Content,
    @ViewBuilder header: () -> Header
  ) where Footer == EmptyView {
    self.init(
      pinTop: pinTop,
      minContentY: minContentY,
      maxContentY: maxContentY,
      stickyHeader: stickyHeader,
      content: content,
      header: header,
      footer: { EmptyView() }
    )
  }

  public init(
    _ title: String,
    pinTop: Float = 0,
    stickyHeader: Bool = true,
    @ViewBuilder content: () -> Content
  ) where Header == Text, Footer == EmptyView {
    self.init(pinTop: pinTop, stickyHeader: stickyHeader, content: content) { Text(title) }
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let scrollerID = session.currentScrollContainerID
    let bucket = session.scrollHost
    let isNested =
      scrollerID.map { StickySectionCursor.enterSection(in: $0, bucket: bucket) } ?? false
    defer {
      if let scrollerID { StickySectionCursor.exitSection(in: scrollerID, bucket: bucket) }
    }
    let p = session.resolvePath(path, key: overlayPatch?.id)
    var hNodes = session.lowerView(header, path: p.child(tag: 0x30, value: 0), overlayPatch: nil)
    var bNodes =
      session.lowerView(content, path: p.child(tag: 0x30, value: 1), overlayPatch: nil)
      + session.lowerView(footer, path: p.child(tag: 0x30, value: 2), overlayPatch: nil)
    for i in hNodes.indices where hNodes[i].descriptor.style.position != .absolute {
      hNodes[i].descriptor.style.flexShrink = 0
    }
    for i in bNodes.indices where bNodes[i].descriptor.style.position != .absolute {
      bNodes[i].descriptor.style.flexShrink = 0
    }

    var result: [LoweredNode] = []
    result.reserveCapacity((hNodes.isEmpty ? 0 : 1) + bNodes.count)
    if !hNodes.isEmpty {
      var node =
        hNodes.count == 1
        ? hNodes[0]
        : LazyStackHelpers.wrapNodes(
          hNodes,
          path: p.child(tag: 0x30, value: 3),
          role: .heading,
          session: session
        )
      if node.semantic.role == .generic || node.semantic.role == .group {
        node.semantic.role = .heading
        node.descriptor.role = SemanticRole.heading.jsonName
      }
      if stickyHeader, !isNested, let scrollerID,
        bucket.activeScrollAxes[scrollerID] != .horizontal
      {
        let (lo, hi) = resolveBounds(p.nodeID, scrollerID, node, bNodes, bucket, session)
        node.descriptor.visual.zIndex = max(node.descriptor.visual.zIndex, 10)
        node.descriptor.visual.stickyPin = StickyPinSpec(
          scrollContainerID: scrollerID,
          pinTop: pinTop,
          minContentY: lo,
          maxContentY: hi
        )
      }
      result.append(node)
    }
    result.append(contentsOf: bNodes)
    guard let overlayPatch else { return result }
    let pr = SourceProvenance()
    return session.applyOverlayPatch(overlayPatch, to: result, path: p, fallbackProvenance: pr)
  }

  @AppActor
  private func resolveBounds(
    _ sectionID: NodeID,
    _ scrollerID: NodeID,
    _ header: LoweredNode,
    _ body: [LoweredNode],
    _ bucket: ScrollHostBucket,
    _ session: LoweringSession
  ) -> (Float, Float) {
    if let lo = minContentY, let hi = maxContentY {
      let resolvedHi = max(lo, hi)
      StickySectionCursor.advanceCursor(
        for: sectionID,
        in: scrollerID,
        to: resolvedHi,
        bucket: bucket
      )
      return (lo, resolvedHi)
    }
    if let sRect = session.previousLayoutRect(for: scrollerID),
      let hRect = session.previousLayoutRect(for: header.descriptor.id)
    {
      let rects = body.compactMap { session.previousLayoutRect(for: $0.descriptor.id) }
      if rects.count == body.count {
        let maxB = rects.reduce(hRect.y + hRect.height) { max($0, $1.y + $1.height) }
        let minY = minContentY ?? (hRect.y - sRect.y)
        let maxY = maxContentY ?? max(minY, maxB - sRect.y)
        StickySectionCursor.advanceCursor(for: sectionID, in: scrollerID, to: maxY, bucket: bucket)
        return (minY, maxY)
      }
    }
    let est = ScrollLayoutHelpers.estimateVerticalExtent(of: [header] + body)
    let span = StickySectionCursor.allocateRange(
      for: sectionID,
      headerID: header.descriptor.id,
      in: scrollerID,
      estimatedHeight: est,
      explicitMin: minContentY != nil,
      explicitMax: maxContentY != nil,
      bucket: bucket
    )
    let minY = minContentY ?? span.minY
    return (minY, maxContentY ?? max(minY, span.maxY))
  }
}

// MARK: - ListController

/// `@AppActor`-isolated observable virtual list controller backed by `VariableHeightIndex`.
@AppActor
@Observable
public final class ListController {
  public let index: VariableHeightIndex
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
    scrollOffset = clamped
    if shouldRecompute { recomputeMaterializedRange() }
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

  /// Resolves target scroll offset for `rowIndex` in `O(log N)` using `VariableHeightIndex`.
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

/// High-scale variable-height virtualized `List` supporting 1,000,000+ rows in O(1) realized nodes,
/// sticky `ListSectionDescriptor` headers, `ScrollViewReader` jumps, and selection.
public struct List<RowContent: View>: PrimitiveView, ViewLowerable {
  public let count: Int
  public var controller: ListController?
  public var sections: [ListSectionDescriptor] = []
  public var estimatedRowHeight = 44.0
  public var spacing: Float = 0

  internal let rowBuilder: @AppActor (Int) -> RowContent
  internal let sectionHeaderBuilder: (@AppActor (ListSectionDescriptor) -> any View)?
  internal let idResolver: (@AppActor (AnyHashable) -> Int?)?
  internal let rowKeyProvider: (@AppActor (Int) -> AnyHashable)?
  internal let selectionBridge: ListSelectionBridge?

  public init(
    count: Int,
    controller: ListController? = nil,
    sections: [ListSectionDescriptor] = [],
    estimatedRowHeight: Double = 44.0,
    spacing: Float = 0,
    sectionHeader: (@AppActor (ListSectionDescriptor) -> any View)? = nil,
    @ViewBuilder rowContent: @escaping @AppActor (Int) -> RowContent
  ) {
    self.count = max(0, count)
    self.controller = controller
    self.sections = sections
    self.estimatedRowHeight = estimatedRowHeight
    self.spacing = spacing.isFinite ? max(spacing, 0) : 0
    self.rowBuilder = rowContent
    self.sectionHeaderBuilder = sectionHeader
    self.idResolver = nil
    self.rowKeyProvider = nil
    self.selectionBridge = nil
  }

  internal init(
    count: Int,
    controller: ListController?,
    estimatedRowHeight: Double,
    spacing: Float,
    rowBuilder: @escaping @AppActor (Int) -> RowContent,
    idResolver: (@AppActor (AnyHashable) -> Int?)?,
    rowKeyProvider: (@AppActor (Int) -> AnyHashable)?,
    selectionBridge: ListSelectionBridge?
  ) {
    self.count = max(0, count)
    self.controller = controller
    self.estimatedRowHeight = estimatedRowHeight
    self.spacing = spacing.isFinite ? max(spacing, 0) : 0
    self.rowBuilder = rowBuilder
    self.sectionHeaderBuilder = nil
    self.idResolver = idResolver
    self.rowKeyProvider = rowKeyProvider
    self.selectionBridge = selectionBridge
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = LazyStackHelpers.basePatch(isHorizontal: false, count: count)
    base.role = .list
    if selectionBridge != nil { base.focusable = true }
    var patch = base
    if let overlayPatch { patch.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: patch.id)
    let listID = nodePath.nodeID
    let spec = (count, estimatedRowHeight, Double(spacing), 4, false)
    let active = LazyStackHelpers.prepare(controller, listID, spec, patch.layout.height, session)
    let boundPos = LazyStackHelpers.connect(listID, active, false, sections, idResolver, session)
    let bucket = session.scrollHost

    var children = lowerRows(
      active,
      nodePath: nodePath,
      listID: listID,
      bucket: bucket,
      session: &session
    )
    if !sections.isEmpty {
      children.append(contentsOf: lowerSections(active, nodePath: nodePath, session: &session))
    }
    if let bridge = selectionBridge {
      let prev = patch.onKeyDown
      patch.onKeyDown = { [weak bucket] event in
        guard let bucket else { return prev?(event) ?? false }
        return bridge.handleKeyDown(event, listID, active, bucket) || (prev?(event) ?? false)
      }
    }
    return [LazyStackHelpers.finish(nodePath, patch, children, active, false, boundPos, session)]
  }

  @AppActor
  private func lowerRows(
    _ controller: ListController,
    nodePath: StructuralPath,
    listID: NodeID,
    bucket: ScrollHostBucket,
    session: inout LoweringSession
  ) -> [LoweredNode] {
    let scrollOffset = controller.scrollOffset
    let lo = min(max(0, controller.materializedRange.lowerBound), count)
    let hi = min(max(lo, controller.materializedRange.upperBound), count)
    return (lo..<hi).map { idx in
      let basePath = nodePath.child(tag: 0x22, value: UInt64(bitPattern: Int64(idx)))
      let rowPath: StructuralPath =
        if let key = rowKeyProvider?(idx) { basePath.child(id: key) } else { basePath }
      let lowered = session.withContainerDepth {
        $0.lowerView(rowBuilder(idx), path: rowPath, overlayPatch: nil)
      }
      let top = Float(controller.index.offset(of: idx) - scrollOffset)
      let insets = PositionInsets(top: top, right: 0, left: 0)
      let sz: (Dimension?, Dimension?) = (nil, .points(Float(controller.index.height(at: idx))))
      let meta = (idx, controller.count, SemanticRole.listItem)
      var rowNode = LazyStackHelpers.position(lowered, insets, sz, meta, rowPath, session)
      let theme = session.environment.theme
      selectionBridge?.decorateRowNode(&rowNode, idx, listID, bucket, theme)
      return rowNode
    }
  }

  @AppActor
  private func lowerSections(
    _ controller: ListController,
    nodePath: StructuralPath,
    session: inout LoweringSession
  ) -> [LoweredNode] {
    let rowTotal = controller.count
    guard rowTotal > 0 && controller.viewportExtent > 0 else { return [] }
    let validSections = sections.filter {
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
        sectionHeaderBuilder?(sec)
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
