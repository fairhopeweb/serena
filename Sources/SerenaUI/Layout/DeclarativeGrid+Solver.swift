private import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Frame-0 Native DisplayMode.custom Declarative Grid Solver

@AppActor
internal enum GridLayoutBuilder {
  internal struct CellSpec {
    let childIndex: Int
    let colStart: Int
    let colSpan: Int
    let hAlign: HorizontalAlignment
    let unsizedAxes: Axis.Set
    let flexH: Bool
    let flexV: Bool
  }

  internal struct RowSpec {
    let vAlign: VerticalAlignment
    let backgroundChildIndex: Int?
    let cells: [CellSpec]
  }

  private struct RawCell {
    var node: LoweredNode
    let colStart: Int
    let colSpan: Int
    let columnAlignment: HorizontalAlignment?
    let unsizedAxes: Axis.Set
    let isFullWidth: Bool
  }

  private struct RawRow {
    let alignment: VerticalAlignment?
    let backgroundColor: Color?
    let path: StructuralPath
    let provenance: SourceProvenance
    var cells: [RawCell]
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
  ) -> (children: [LoweredNode], solver: CustomLayoutBox) {
    var (rawRows, totalColumns) = collectRows(rawEntries: rawEntries, fallbackPath: nodePath)
    finalizeFullWidthSpans(in: &rawRows, totalColumns: totalColumns)
    let colAlignments = resolveColumnAlignments(
      rows: rawRows, totalColumns: totalColumns, defaultAlignment: alignment.horizontal
    )

    let (children, rows) = materializeRows(
      rawRows: rawRows,
      alignment: alignment,
      colAlignments: colAlignments,
      session: session
    )
    let hasExplicitW: Bool =
      if case .points(let pts) = containerStyle.width, pts.isFinite { true } else { false }
    let solver = CustomLayoutBox(cacheKey: 0) { _, availW, _, driver in
      solveGrid(
        rows: rows,
        totalColumns: totalColumns,
        hSpacing: hSpacing,
        vSpacing: vSpacing,
        hasExplicitW: hasExplicitW,
        availW: availW,
        driver: &driver
      )
    }
    return (children, solver)
  }

  private static func materializeRows(
    rawRows: [RawRow],
    alignment: Alignment,
    colAlignments: [HorizontalAlignment],
    session: LoweringSession
  ) -> (children: [LoweredNode], rows: [RowSpec]) {
    var children: [LoweredNode] = []
    var rows: [RowSpec] = []
    rows.reserveCapacity(rawRows.count)

    for (rIdx, row) in rawRows.enumerated() {
      var bgIndex: Int? = nil
      if let bgColor = row.backgroundColor {
        var bgPatch = StylePatch(role: .generic)
        bgPatch.visual.background = bgColor
        bgPatch.assigned.insert(.background)
        bgIndex = children.count
        children.append(
          session.makeLeafNode(
            path: row.path.child(tag: 0x2A, value: UInt64(rIdx)),
            patch: bgPatch, text: nil, provenance: row.provenance
          )
        )
      }
      var cellSpecs: [CellSpec] = []
      cellSpecs.reserveCapacity(row.cells.count)
      for var cell in row.cells {
        cell.node.gridCell = nil
        let hAlign: HorizontalAlignment =
          (cell.isFullWidth || cell.colSpan > 1)
          ? (cell.columnAlignment ?? alignment.horizontal)
          : colAlignments[cell.colStart]
        let childIdx = children.count
        children.append(cell.node)
        cellSpecs.append(
          CellSpec(
            childIndex: childIdx, colStart: cell.colStart, colSpan: cell.colSpan,
            hAlign: hAlign, unsizedAxes: cell.unsizedAxes,
            flexH: LayoutFlexibility.isHorizontallyFlexible(cell.node),
            flexV: LayoutFlexibility.isVerticallyFlexible(cell.node)
          )
        )
      }
      rows.append(
        RowSpec(
          vAlign: row.alignment ?? alignment.vertical,
          backgroundChildIndex: bgIndex,
          cells: cellSpecs
        )
      )
    }
    return (children, rows)
  }

  private static func collectRows(
    rawEntries: [LoweredNode],
    fallbackPath: StructuralPath
  ) -> (rows: [RawRow], totalColumns: Int) {
    var rows: [RawRow] = []
    rows.reserveCapacity(rawEntries.count)
    var maxCols = 1

    for (rowIdx, rawNode) in rawEntries.enumerated() {
      if let rowMeta = rawNode.gridRow {
        var cells: [RawCell] = []
        cells.reserveCapacity(rawNode.children.count)
        var cursor = 0
        for child in rawNode.children {
          let meta = child.gridCell
          let span = min(max(1, meta?.columnSpan ?? 1), 1_024)
          cells.append(
            RawCell(
              node: child, colStart: cursor, colSpan: span,
              columnAlignment: meta?.columnAlignment,
              unsizedAxes: meta?.unsizedAxes ?? [], isFullWidth: false
            )
          )
          cursor += span
        }
        maxCols = max(maxCols, max(1, cursor))
        rows.append(
          RawRow(
            alignment: rowMeta.alignment, backgroundColor: rowMeta.backgroundColor,
            path: rowMeta.path, provenance: rowMeta.provenance, cells: cells
          )
        )
      } else {
        let meta = rawNode.gridCell
        var unsized = meta?.unsizedAxes ?? []
        if LayoutFlexibility.isHorizontallyFlexible(rawNode) {
          unsized.insert(.horizontal)
        }
        let cell = RawCell(
          node: rawNode, colStart: 0, colSpan: 1,
          columnAlignment: meta?.columnAlignment, unsizedAxes: unsized, isFullWidth: true
        )
        rows.append(
          RawRow(
            alignment: nil, backgroundColor: nil,
            path: fallbackPath.child(tag: 0x28, value: UInt64(rowIdx)),
            provenance: rawNode.descriptor.provenance, cells: [cell]
          )
        )
      }
    }
    return (rows, maxCols)
  }

  private static func finalizeFullWidthSpans(in rows: inout [RawRow], totalColumns: Int) {
    for rIdx in rows.indices {
      guard rows[rIdx].cells.count == 1 && rows[rIdx].cells[0].isFullWidth else { continue }
      let c = rows[rIdx].cells[0]
      rows[rIdx].cells[0] = RawCell(
        node: c.node, colStart: 0, colSpan: totalColumns,
        columnAlignment: c.columnAlignment, unsizedAxes: c.unsizedAxes, isFullWidth: true
      )
    }
  }

  private static func resolveColumnAlignments(
    rows: [RawRow],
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
}

extension GridLayoutBuilder {
  private struct RowMeasureResult {
    let height: Float
    let baselineAscent: Float
    let cellMeasurements: [LeafMeasurement]
  }

  private static func solveGrid(
    rows: [RowSpec],
    totalColumns: Int,
    hSpacing: Float,
    vSpacing: Float,
    hasExplicitW: Bool,
    availW: AvailableSpace,
    driver: inout CustomLayoutDriver
  ) -> LeafMeasurement {
    guard !rows.isEmpty && totalColumns > 0 else { return .zero }

    let colWidths = computeColumnWidths(
      rows: rows, totalColumns: totalColumns, hSpacing: hSpacing,
      hasExplicitW: hasExplicitW, availW: availW, driver: &driver
    )
    let rowResults = measureRows(
      rows: rows, colWidths: colWidths, hSpacing: hSpacing, driver: &driver
    )
    let totalW =
      colWidths.reduce(0, +) + hSpacing * Float(max(0, totalColumns - 1))
    let totalH =
      rowResults.reduce(0) { $0 + $1.height } + vSpacing * Float(max(0, rows.count - 1))

    if driver.isPerformingLayout {
      placeGrid(
        rows: rows, colWidths: colWidths, rowResults: rowResults,
        hSpacing: hSpacing, vSpacing: vSpacing, totalW: totalW, driver: &driver
      )
    }

    let firstB: Float? = rowResults.first.flatMap { row in
      row.baselineAscent > 0
        ? row.baselineAscent : row.cellMeasurements.compactMap(\.firstBaseline).first
    }
    return LeafMeasurement(size: SIMD2(totalW, totalH), firstBaseline: firstB, lastBaseline: firstB)
  }

  private static func computeColumnWidths(
    rows: [RowSpec],
    totalColumns: Int,
    hSpacing: Float,
    hasExplicitW: Bool,
    availW: AvailableSpace,
    driver: inout CustomLayoutDriver
  ) -> [Float] {
    var colWidths = [Float](repeating: 0, count: totalColumns)
    var colFlexible = [Bool](repeating: false, count: totalColumns)

    for row in rows {
      for cell in row.cells where cell.colSpan == 1 && !cell.unsizedAxes.contains(.horizontal) {
        guard let childID = driver.childID(at: cell.childIndex) else { continue }
        let m = driver.measureChild(
          childID, availableWidth: .maxContent, availableHeight: .maxContent)
        colWidths[cell.colStart] = max(colWidths[cell.colStart], m.size.x)
        if cell.flexH { colFlexible[cell.colStart] = true }
      }
    }

    for row in rows {
      for cell in row.cells where cell.colSpan > 1 && !cell.unsizedAxes.contains(.horizontal) {
        guard let childID = driver.childID(at: cell.childIndex) else { continue }
        let m = driver.measureChild(
          childID, availableWidth: .maxContent, availableHeight: .maxContent)
        let currentW = spannedWidth(
          colWidths, start: cell.colStart, span: cell.colSpan, gap: hSpacing)
        guard m.size.x > currentW else { continue }
        let deficit = m.size.x - currentW
        let endCol = min(totalColumns, cell.colStart + cell.colSpan)
        let flexIndices = (cell.colStart..<endCol).filter { colFlexible[$0] }
        let targets = flexIndices.isEmpty ? Array(cell.colStart..<endCol) : flexIndices
        guard !targets.isEmpty else { continue }
        let share = deficit / Float(targets.count)
        for col in targets { colWidths[col] += share }
      }
    }

    if let rawW = availW.definiteValue {
      let totalGaps = hSpacing * Float(max(0, totalColumns - 1))
      let available = max(0, rawW - totalGaps)
      let currentSum = colWidths.reduce(0, +)
      let flexCols = (0..<totalColumns).filter { colFlexible[$0] }
      if !flexCols.isEmpty && currentSum < available {
        let extra = (available - currentSum) / Float(flexCols.count)
        for col in flexCols { colWidths[col] += extra }
      } else if hasExplicitW && currentSum > available && currentSum > 0 {
        let scale = available / currentSum
        for col in 0..<totalColumns { colWidths[col] *= scale }
      }
    }
    return colWidths
  }

  private static func measureRows(
    rows: [RowSpec],
    colWidths: [Float],
    hSpacing: Float,
    driver: inout CustomLayoutDriver
  ) -> [RowMeasureResult] {
    var results: [RowMeasureResult] = []
    results.reserveCapacity(rows.count)
    for row in rows {
      var measurements: [LeafMeasurement] = []
      measurements.reserveCapacity(row.cells.count)
      var maxH: Float = 0
      var maxAscent: Float = 0
      var maxDescent: Float = 0
      let useBaseline = row.vAlign == .firstTextBaseline || row.vAlign == .lastTextBaseline

      for cell in row.cells {
        let cellW = spannedWidth(colWidths, start: cell.colStart, span: cell.colSpan, gap: hSpacing)
        if cell.unsizedAxes.contains(.vertical) {
          measurements.append(LeafMeasurement(size: SIMD2(cellW, 0)))
          continue
        }
        guard let childID = driver.childID(at: cell.childIndex) else {
          measurements.append(.zero)
          continue
        }
        let m = driver.measureChild(
          childID,
          availableWidth: .definite(cellW),
          availableHeight: .maxContent,
          knownWidth: cell.flexH ? cellW : nil
        )
        measurements.append(m)
        if useBaseline {
          let b =
            row.vAlign == .firstTextBaseline
            ? (m.firstBaseline ?? m.size.y)
            : (m.lastBaseline ?? m.firstBaseline ?? m.size.y)
          maxAscent = max(maxAscent, b)
          maxDescent = max(maxDescent, max(0, m.size.y - b))
        } else {
          maxH = max(maxH, m.size.y)
        }
      }
      if useBaseline {
        maxH = max(maxH, maxAscent + maxDescent)
      }
      results.append(
        RowMeasureResult(height: maxH, baselineAscent: maxAscent, cellMeasurements: measurements)
      )
    }
    return results
  }

  private static func placeGrid(
    rows: [RowSpec],
    colWidths: [Float],
    rowResults: [RowMeasureResult],
    hSpacing: Float,
    vSpacing: Float,
    totalW: Float,
    driver: inout CustomLayoutDriver
  ) {
    var colOrigins = [Float](repeating: 0, count: colWidths.count)
    var xCursor: Float = 0
    for c in 0..<colWidths.count {
      colOrigins[c] = xCursor
      xCursor += colWidths[c] + hSpacing
    }
    let isRTL = driver.layoutDirection.isRTL
    var yCursor: Float = 0
    for (rIdx, row) in rows.enumerated() {
      let rowRes = rowResults[rIdx]
      let rowH = rowRes.height
      if let bgIdx = row.backgroundChildIndex, let bgID = driver.childID(at: bgIdx) {
        driver.placeChild(bgID, x: 0, y: yCursor, width: totalW, height: rowH)
      }
      for (cIdx, cell) in row.cells.enumerated() {
        guard let childID = driver.childID(at: cell.childIndex) else { continue }
        let m = rowRes.cellMeasurements[cIdx]
        let cellW = spannedWidth(colWidths, start: cell.colStart, span: cell.colSpan, gap: hSpacing)
        let placeW =
          (cell.flexH || cell.unsizedAxes.contains(.horizontal)) ? cellW : min(cellW, m.size.x)
        let placeH =
          (cell.flexV || cell.unsizedAxes.contains(.vertical)) ? rowH : min(rowH, m.size.y)
        let logicalSlotX = colOrigins[cell.colStart]
        let localX: Float =
          switch cell.hAlign {
          case .leading: 0
          case .center: (cellW - placeW) * 0.5
          case .trailing: cellW - placeW
          }
        let logicalX = logicalSlotX + localX
        let physX = isRTL ? (totalW - logicalX - placeW) : logicalX
        let localY: Float =
          switch row.vAlign {
          case .top: 0
          case .center: (rowH - placeH) * 0.5
          case .bottom: rowH - placeH
          case .firstTextBaseline:
            max(0, rowRes.baselineAscent - (m.firstBaseline ?? placeH))
          case .lastTextBaseline:
            max(0, rowRes.baselineAscent - (m.lastBaseline ?? m.firstBaseline ?? placeH))
          }
        driver.placeChild(childID, x: physX, y: yCursor + localY, width: placeW, height: placeH)
      }
      yCursor += rowH + vSpacing
    }
  }

  private static func spannedWidth(
    _ colWidths: [Float],
    start: Int,
    span: Int,
    gap: Float
  ) -> Float {
    let end = min(colWidths.count, start + span)
    guard start < end else { return 0 }
    var sum: Float = 0
    for c in start..<end { sum += colWidths[c] }
    return sum + gap * Float(max(0, end - start - 1))
  }
}
