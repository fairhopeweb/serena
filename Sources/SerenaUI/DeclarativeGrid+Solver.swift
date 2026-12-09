private import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - 2D Grid Track & Cell Builder

@AppActor
internal enum GridLayoutBuilder {
  internal struct CellEntry {
    var node: LoweredNode
    let colStart: Int
    let colSpan: Int
    let columnAlignment: HorizontalAlignment?
    let unsizedAxes: Axis.Set
    let isFullWidth: Bool
  }

  internal struct RowEntry {
    let alignment: VerticalAlignment?
    let backgroundColor: Color?
    let path: StructuralPath
    let provenance: SourceProvenance
    var cells: [CellEntry]
    let totalCols: Int
  }

  internal static func build(
    rawEntries: [LoweredNode],
    alignment: Alignment,
    hSpacing: Float,
    vSpacing: Float,
    containerStyle: CompactStyle,
    nodePath: StructuralPath,
    provenance: SourceProvenance,
    session: LoweringSession
  ) -> (columns: [GridTrack], rows: [GridTrack], gridItems: [LoweredNode]) {
    var (rows, totalColumns) = collectRows(rawEntries: rawEntries, fallbackPath: nodePath)
    finalizeFullWidthSpans(in: &rows, totalColumns: totalColumns)

    let colAlignments = resolveColumnAlignments(
      rows: rows,
      totalColumns: totalColumns,
      defaultAlignment: alignment.horizontal
    )
    let colWidths = computeColumnWidths(
      rows: rows,
      totalColumns: totalColumns,
      hSpacing: hSpacing,
      containerStyle: containerStyle,
      cache: session.cache
    )
    let rowHeights = computeRowHeights(
      rows: rows,
      colWidths: colWidths,
      hSpacing: hSpacing,
      cache: session.cache
    )
    let gridItems = emitGridItems(
      rows: &rows,
      totalColumns: totalColumns,
      defaultAlignment: alignment,
      colAlignments: colAlignments,
      nodePath: nodePath,
      provenance: provenance,
      session: session
    )
    let colTracks = buildColumnTracks(
      rows: rows,
      colWidths: colWidths,
      containerStyle: containerStyle
    )
    return (colTracks, rowHeights.map { .points($0) }, gridItems)
  }

  private static func collectRows(
    rawEntries: [LoweredNode],
    fallbackPath: StructuralPath
  ) -> (rows: [RowEntry], totalColumns: Int) {
    var rows: [RowEntry] = []
    rows.reserveCapacity(rawEntries.count)
    var maxCols = 1

    for (rowIdx, rawNode) in rawEntries.enumerated() {
      if let rowMeta = rawNode.gridRow {
        var cells: [CellEntry] = []
        cells.reserveCapacity(rawNode.children.count)
        var cursor = 0
        for child in rawNode.children {
          let meta = child.gridCell
          let span = min(max(1, meta?.columnSpan ?? 1), 1_024)
          cells.append(
            CellEntry(
              node: child,
              colStart: cursor,
              colSpan: span,
              columnAlignment: meta?.columnAlignment,
              unsizedAxes: meta?.unsizedAxes ?? [],
              isFullWidth: false
            )
          )
          cursor += span
        }
        maxCols = max(maxCols, max(1, cursor))
        rows.append(
          RowEntry(
            alignment: rowMeta.alignment,
            backgroundColor: rowMeta.backgroundColor,
            path: rowMeta.path,
            provenance: rowMeta.provenance,
            cells: cells,
            totalCols: cursor
          )
        )
      } else {
        let meta = rawNode.gridCell
        var unsized = meta?.unsizedAxes ?? []
        if SubtreeLayoutMeasurer.isHorizontallyFlexible(rawNode) {
          unsized.insert(.horizontal)
        }
        let cell = CellEntry(
          node: rawNode,
          colStart: 0,
          colSpan: 1,
          columnAlignment: meta?.columnAlignment,
          unsizedAxes: unsized,
          isFullWidth: true
        )
        rows.append(
          RowEntry(
            alignment: nil,
            backgroundColor: nil,
            path: fallbackPath.child(tag: 0x28, value: UInt64(rowIdx)),
            provenance: rawNode.descriptor.provenance,
            cells: [cell],
            totalCols: 1
          )
        )
      }
    }
    return (rows, maxCols)
  }

  private static func finalizeFullWidthSpans(in rows: inout [RowEntry], totalColumns: Int) {
    for rIdx in rows.indices {
      guard rows[rIdx].cells.count == 1 && rows[rIdx].cells[0].isFullWidth else { continue }
      let existing = rows[rIdx].cells[0]
      rows[rIdx].cells[0] = CellEntry(
        node: existing.node,
        colStart: 0,
        colSpan: totalColumns,
        columnAlignment: existing.columnAlignment,
        unsizedAxes: existing.unsizedAxes,
        isFullWidth: true
      )
    }
  }

  private static func resolveColumnAlignments(
    rows: [RowEntry],
    totalColumns: Int,
    defaultAlignment: HorizontalAlignment
  ) -> [HorizontalAlignment] {
    var alignments = [HorizontalAlignment](repeating: defaultAlignment, count: totalColumns)
    for row in rows {
      for cell in row.cells where !cell.isFullWidth && cell.colSpan == 1 {
        if let guide = cell.columnAlignment, cell.colStart < totalColumns {
          alignments[cell.colStart] = guide
        }
      }
    }
    return alignments
  }

  private static func buildColumnTracks(
    rows: [RowEntry],
    colWidths: [Float],
    containerStyle: CompactStyle
  ) -> [GridTrack] {
    if case .points = containerStyle.width {
      return colWidths.map { .points($0) }
    }
    let totalColumns = colWidths.count
    var hasFlex = [Bool](repeating: false, count: totalColumns)
    for row in rows {
      for cell in row.cells
      where !cell.isFullWidth && cell.colSpan == 1 && !cell.unsizedAxes.contains(.horizontal) {
        if SubtreeLayoutMeasurer.isHorizontallyFlexible(cell.node) {
          hasFlex[cell.colStart] = true
        }
      }
    }
    return (0..<totalColumns).map { col in
      hasFlex[col] ? .fr(1) : .points(colWidths[col])
    }
  }
}

extension GridLayoutBuilder {
  private static func computeColumnWidths(
    rows: [RowEntry],
    totalColumns: Int,
    hSpacing: Float,
    containerStyle: CompactStyle,
    cache: SubtreeCacheStore
  ) -> [Float] {
    var colWidths = [Float](repeating: 0, count: totalColumns)
    var colFlexible = [Bool](repeating: false, count: totalColumns)

    for row in rows {
      for cell in row.cells where cell.colSpan == 1 && !cell.unsizedAxes.contains(.horizontal) {
        let measured = SubtreeLayoutMeasurer.measure(
          nodes: [cell.node],
          proposal: .unspecified,
          cache: cache
        )
        colWidths[cell.colStart] = max(colWidths[cell.colStart], measured.x)
        if SubtreeLayoutMeasurer.isHorizontallyFlexible(cell.node) {
          colFlexible[cell.colStart] = true
        }
      }
    }

    distributeSpanningWidthDeficits(
      rows: rows,
      totalColumns: totalColumns,
      hSpacing: hSpacing,
      colFlexible: colFlexible,
      cache: cache,
      into: &colWidths
    )
    applyExplicitContainerWidth(
      containerStyle: containerStyle,
      totalColumns: totalColumns,
      hSpacing: hSpacing,
      colFlexible: colFlexible,
      into: &colWidths
    )
    return colWidths
  }

  private static func distributeSpanningWidthDeficits(
    rows: [RowEntry],
    totalColumns: Int,
    hSpacing: Float,
    colFlexible: [Bool],
    cache: SubtreeCacheStore,
    into colWidths: inout [Float]
  ) {
    for row in rows {
      for cell in row.cells where cell.colSpan > 1 && !cell.unsizedAxes.contains(.horizontal) {
        let measured = SubtreeLayoutMeasurer.measure(
          nodes: [cell.node],
          proposal: .unspecified,
          cache: cache
        )
        let currentW = spannedWidth(
          colWidths,
          start: cell.colStart,
          span: cell.colSpan,
          gap: hSpacing
        )
        guard measured.x > currentW else { continue }
        let deficit = measured.x - currentW
        let endCol = min(totalColumns, cell.colStart + cell.colSpan)
        let flexIndices = (cell.colStart..<endCol).filter { colFlexible[$0] }
        let targets = flexIndices.isEmpty ? Array(cell.colStart..<endCol) : flexIndices
        guard !targets.isEmpty else { continue }
        let share = deficit / Float(targets.count)
        for col in targets { colWidths[col] += share }
      }
    }
  }

  private static func applyExplicitContainerWidth(
    containerStyle: CompactStyle,
    totalColumns: Int,
    hSpacing: Float,
    colFlexible: [Bool],
    into colWidths: inout [Float]
  ) {
    guard case .points(let rawW) = containerStyle.width, rawW.isFinite else { return }
    let insetH =
      max(0, containerStyle.padding.leading) + max(0, containerStyle.padding.trailing)
      + max(0, containerStyle.border.leading) + max(0, containerStyle.border.trailing)
    let totalGaps = hSpacing * Float(max(0, totalColumns - 1))
    let available = max(0, rawW - insetH - totalGaps)
    let currentSum = colWidths.reduce(0, +)
    if currentSum < available {
      let flexCols = (0..<totalColumns).filter { colFlexible[$0] }
      if !flexCols.isEmpty {
        let extra = (available - currentSum) / Float(flexCols.count)
        for col in flexCols { colWidths[col] += extra }
      }
    } else if currentSum > available && currentSum > 0 {
      let scale = available / currentSum
      for col in 0..<totalColumns { colWidths[col] *= scale }
    }
  }

  private static func computeRowHeights(
    rows: [RowEntry],
    colWidths: [Float],
    hSpacing: Float,
    cache: SubtreeCacheStore
  ) -> [Float] {
    var rowHeights = [Float](repeating: 0, count: rows.count)
    for (rIdx, row) in rows.enumerated() {
      var maxH: Float = 0
      for cell in row.cells where !cell.unsizedAxes.contains(.vertical) {
        let cellW = spannedWidth(
          colWidths,
          start: cell.colStart,
          span: cell.colSpan,
          gap: hSpacing
        )
        let measured = SubtreeLayoutMeasurer.measure(
          nodes: [cell.node],
          proposal: ProposedViewSize(width: cellW, height: nil),
          cache: cache
        )
        maxH = max(maxH, measured.y)
      }
      rowHeights[rIdx] = maxH
    }
    return rowHeights
  }

  private static func emitGridItems(
    rows: inout [RowEntry],
    totalColumns: Int,
    defaultAlignment: Alignment,
    colAlignments: [HorizontalAlignment],
    nodePath: StructuralPath,
    provenance: SourceProvenance,
    session: LoweringSession
  ) -> [LoweredNode] {
    var items: [LoweredNode] = []
    items.reserveCapacity(rows.count * totalColumns)

    for (rIdx, row) in rows.enumerated() {
      let rowVAlign = row.alignment ?? defaultAlignment.vertical
      var colsUsed = 0
      for (cIdx, var cell) in row.cells.enumerated() {
        cell.node.gridCell = nil
        let hAlign: HorizontalAlignment =
          (cell.isFullWidth || cell.colSpan > 1)
          ? (cell.columnAlignment ?? defaultAlignment.horizontal)
          : colAlignments[cell.colStart]

        var cellPatch = StylePatch()
        cellPatch.layout.display = .flex
        cellPatch.layout.direction = .column
        cellPatch.layout.alignItems = hAlign.alignItems
        cellPatch.layout.justifyContent = rowVAlign.justifyContent
        cellPatch.layout.alignSelf = .stretch
        cellPatch.layout.gridColumnSpan = UInt16(clamping: max(1, cell.colSpan))
        cellPatch.layout.gridRowSpan = 1
        cellPatch.role = .generic
        if let bg = row.backgroundColor {
          cellPatch.visual.background = bg
          cellPatch.assigned.insert(.background)
        }
        items.append(
          session.makeContainerNode(
            path: row.path.child(tag: 0x29, value: UInt64(cIdx)),
            patch: cellPatch,
            provenance: row.provenance,
            children: [cell.node]
          )
        )
        colsUsed += cell.colSpan
      }
      appendRowPaddingFillers(
        rowIndex: rIdx,
        colsUsed: colsUsed,
        totalColumns: totalColumns,
        nodePath: nodePath,
        provenance: provenance,
        session: session,
        into: &items
      )
    }
    return items
  }

  private static func appendRowPaddingFillers(
    rowIndex: Int,
    colsUsed: Int,
    totalColumns: Int,
    nodePath: StructuralPath,
    provenance: SourceProvenance,
    session: LoweringSession,
    into items: inout [LoweredNode]
  ) {
    guard colsUsed < totalColumns else { return }
    for padCol in colsUsed..<totalColumns {
      var fillerPatch = StylePatch()
      fillerPatch.layout.gridColumnSpan = 1
      fillerPatch.layout.gridRowSpan = 1
      fillerPatch.role = .generic
      items.append(
        session.makeLeafNode(
          path: nodePath.child(tag: 0x2A, value: UInt64(rowIndex * max(1, totalColumns) + padCol)),
          patch: fillerPatch,
          text: nil,
          provenance: provenance
        )
      )
    }
  }

  private static func spannedWidth(
    _ colWidths: [Float],
    start: Int,
    span: Int,
    gap: Float
  ) -> Float {
    let end = min(colWidths.count, start + max(1, span))
    var total: Float = 0
    for col in start..<end { total += colWidths[col] }
    if end - start > 1 { total += gap * Float(end - start - 1) }
    return total
  }
}
