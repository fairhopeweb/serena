private import SerenaA11y
public import SerenaCore
private import SerenaLayout
private import SerenaMotion
internal import SerenaRuntime

/// High-scale virtualized vertical list materializing only visible + overscan rows in O(1) time.
///
/// Positions materialized rows in viewport-local coordinates using `Double` arithmetic so lists
/// with `1_000_000+` rows maintain crisp sub-pixel precision past row 524,288.
public struct VirtualList<Row: View>: PrimitiveView, ViewLowerable {
  public let totalCount: Int
  public let rowHeight: Float
  public let overscan: Int
  public let scrollOffset: Double
  public let viewportHeight: Float
  public let provenance: SourceProvenance
  internal let onScroll: (@AppActor (Float) -> Void)?
  internal let rowBuilder: @AppActor (Int) -> Row

  /// Creates a virtualized vertical list backed by a `Double` scroll offset.
  ///
  /// When provided, `onScroll` receives incremental vertical `deltaY` in logical points using the
  /// same sign convention as `ScrollEvent.delta.y` (positive values scroll down and increase
  /// `scrollOffset`).
  public init(
    totalCount: Int,
    rowHeight: Float,
    overscan: Int = 2,
    scrollOffset: Double = 0,
    viewportHeight: Float = 600,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder rowBuilder: @escaping @AppActor (Int) -> Row
  ) {
    self.totalCount = max(totalCount, 0)
    self.rowHeight = (rowHeight.isFinite && rowHeight > 0) ? rowHeight : 0
    self.overscan = max(overscan, 0)
    self.scrollOffset = scrollOffset.isFinite ? max(scrollOffset, 0.0) : 0.0
    self.viewportHeight = viewportHeight.isFinite ? max(viewportHeight, 0) : 0
    self.onScroll = onScroll
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.rowBuilder = rowBuilder
  }

  /// Creates a virtualized vertical list from a `Float` scroll offset.
  ///
  /// When provided, `onScroll` receives incremental vertical `deltaY` in logical points using the
  /// same sign convention as `ScrollEvent.delta.y` (positive values scroll down and increase
  /// `scrollOffset`).
  public init(
    totalCount: Int,
    rowHeight: Float,
    overscan: Int = 2,
    scrollOffset: Float,
    viewportHeight: Float = 600,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder rowBuilder: @escaping @AppActor (Int) -> Row
  ) {
    self.init(
      totalCount: totalCount,
      rowHeight: rowHeight,
      overscan: overscan,
      scrollOffset: Double(scrollOffset),
      viewportHeight: viewportHeight,
      onScroll: onScroll,
      fileID: fileID,
      line: line,
      column: column,
      rowBuilder: rowBuilder
    )
  }

  /// Scroll offset clamped to `[0, max(0, totalCount * rowHeight - viewportHeight)]` in `Double`.
  public var clampedScrollOffset: Double {
    guard totalCount > 0, rowHeight > 0 else {
      return 0.0
    }
    let contentHeight = Double(totalCount) * Double(rowHeight)
    guard contentHeight.isFinite else {
      return max(scrollOffset, 0.0)
    }
    let maxScroll = max(0.0, contentHeight - Double(viewportHeight))
    return min(max(scrollOffset, 0.0), maxScroll)
  }

  /// Exact half-open range of row indices materialized for the current viewport and overscan.
  public var visibleRange: Range<Int> {
    guard totalCount > 0, rowHeight > 0, viewportHeight > 0 else {
      return 0..<0
    }
    let offset = clampedScrollOffset
    let rowH = Double(rowHeight)
    let maxCount = Double(totalCount)

    let rawFirst = (offset / rowH).rounded(.down)
    let clampedFirst = rawFirst.isFinite ? min(max(rawFirst, 0.0), maxCount) : 0.0
    let firstVisible = Int(clampedFirst)

    let rawVisible = (Double(viewportHeight) / rowH).rounded(.up)
    let clampedVisible = rawVisible.isFinite ? min(max(rawVisible, 0.0), maxCount) : maxCount
    let (visiblePlusOne, visOverflow) = Int(clampedVisible).addingReportingOverflow(1)
    let visibleCount = visOverflow ? totalCount : min(totalCount, visiblePlusOne)

    let effectiveOverscan = onScroll != nil ? max(overscan, 8) : overscan
    let start = firstVisible > effectiveOverscan ? (firstVisible - effectiveOverscan) : 0
    let (afterVisible, ov1) = firstVisible.addingReportingOverflow(visibleCount)
    let boundedVisible = ov1 ? totalCount : min(totalCount, afterVisible)
    let (withOverscan, ov2) = boundedVisible.addingReportingOverflow(effectiveOverscan)
    let end = ov2 ? totalCount : min(totalCount, withOverscan)
    return start..<max(start, end)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.width = .percent(1.0)
    base.layout.height = .points(viewportHeight)
    base.visual.clipToBounds = true
    base.role = .list
    base.setSize = totalCount

    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)

    let range = visibleRange
    let offset = clampedScrollOffset
    let rowH = Double(rowHeight)
    var children: [LoweredNode] = []
    children.reserveCapacity(range.count)

    for index in range {
      let yLocal = Float(Double(index) * rowH - offset)
      let rowPath = nodePath.child(tag: 0x20, value: UInt64(bitPattern: Int64(index)))
      let rowView = rowBuilder(index)
      let loweredRows = session.withContainerDepth { session in
        session.lowerView(rowView, path: rowPath, overlayPatch: nil)
      }
      children.append(
        positionRow(
          loweredRows,
          index: index,
          yLocal: yLocal,
          rowPath: rowPath,
          session: &session
        )
      )
    }

    var container = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: children
    )
    if let onScroll {
      container.descriptor.scrollEnabled = true
      container.descriptor.scrollAxisLock = .vertical
      container.descriptor.scrollShowsIndicators = true
      let contentHeight = Double(totalCount) * rowH
      container.descriptor.scrollContentSizeOverride = SIMD2(
        0.0,
        contentHeight.isFinite ? max(contentHeight, 0.0) : 0.0
      )
      container.descriptor.virtualScrollBaseOffset = offset
      session.attachScrollCallback(
        onScroll,
        rowHeight: rowH,
        baseOffset: offset,
        to: nodePath.nodeID,
        into: &container
      )
    }
    return [container]
  }

  @AppActor
  private func positionRow(
    _ loweredRows: [LoweredNode],
    index: Int,
    yLocal: Float,
    rowPath: StructuralPath,
    session: inout LoweringSession
  ) -> LoweredNode {
    if loweredRows.count == 1 {
      var rowNode = loweredRows[0]
      rowNode.descriptor.style.position = .absolute
      rowNode.descriptor.style.insets = PositionInsets(top: yLocal, right: 0, left: 0)
      rowNode.descriptor.style.height = .points(rowHeight)
      if rowNode.semantic.role == .generic || rowNode.semantic.role == .group {
        rowNode.semantic.role = .listItem
        rowNode.descriptor.role = SemanticRole.listItem.jsonName
      }
      rowNode.semantic.setIndex = index
      rowNode.semantic.setSize = totalCount
      return rowNode
    }
    var rowOverlay = StylePatch()
    rowOverlay.layout.position = .absolute
    rowOverlay.layout.insets = PositionInsets(top: yLocal, right: 0, left: 0)
    rowOverlay.layout.height = .points(rowHeight)
    rowOverlay.role = .listItem
    rowOverlay.setIndex = index
    rowOverlay.setSize = totalCount
    return session.makeContainerNode(
      path: rowPath,
      patch: rowOverlay,
      provenance: provenance,
      children: loweredRows
    )
  }
}
