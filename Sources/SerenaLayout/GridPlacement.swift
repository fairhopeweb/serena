/// CSS Grid explicit line placement (`gridColumnStart`/`gridRowStart`) and sparse auto-placement.
///
/// Enforces bounded occupancy (`maxGridOccupiedCells`) so extreme line indices or spans never
/// trigger unbounded scratch allocations.

extension LayoutSolver {
  internal mutating func placeGridItems(
    in arena: inout LayoutArena,
    nodeIdx: Int,
    baseColCount: Int,
    minRows: Int,
    runMode: RunMode
  ) -> (itemCount: Int, colCount: Int, rowCount: Int, occCount: Int) {
    let childStart = Int(arena.slots[nodeIdx].childStart)
    let childCount = Int(arena.slots[nodeIdx].childCount)
    let colCount = scanRequiredGridColumns(
      in: &arena,
      childStart: childStart, childCount: childCount, baseColCount: baseColCount, runMode: runMode
    )
    let maxRows = max(1, Self.maxGridOccupiedCells / max(1, colCount))
    let clampedMinRows = min(max(0, minRows), maxRows)

    let occBase = gridOccupiedScratch.count
    var occRows = max(1, clampedMinRows)
    var occCount = occRows * colCount
    for _ in 0..<occCount { gridOccupiedScratch.append(0) }

    var itemCount = 0
    var maxRowUsed = clampedMinRows

    placeExplicitBothGridItems(
      in: &arena,
      childStart: childStart, childCount: childCount, colCount: colCount, maxRows: maxRows,
      occBase: occBase, occRows: &occRows, occCount: &occCount,
      itemCount: &itemCount, maxRowUsed: &maxRowUsed
    )
    placeExplicitRowGridItems(
      in: &arena,
      childStart: childStart, childCount: childCount, colCount: colCount, maxRows: maxRows,
      occBase: occBase, occRows: &occRows, occCount: &occCount,
      itemCount: &itemCount, maxRowUsed: &maxRowUsed
    )
    placeAutoRowGridItems(
      in: &arena,
      childStart: childStart, childCount: childCount, colCount: colCount, maxRows: maxRows,
      occBase: occBase, occRows: &occRows, occCount: &occCount,
      itemCount: &itemCount, maxRowUsed: &maxRowUsed
    )
    return (itemCount, colCount, maxRowUsed, occCount)
  }

  private mutating func scanRequiredGridColumns(
    in arena: inout LayoutArena,
    childStart: Int,
    childCount: Int,
    baseColCount: Int,
    runMode: RunMode
  ) -> Int {
    var colCount = min(max(1, baseColCount), Self.maxGridAutoRepeatTracks)
    for offset in 0..<childCount {
      let childRaw = arena.childArena[childStart + offset]
      guard let childIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else { continue }
      let cs = arena.slots[childIdx].style
      if cs.display == .none {
        if runMode == .performLayout { collapseDisplayNone(in: &arena, childIdx) }
        continue
      }
      guard cs.position != .absolute else { continue }
      if cs.gridColumnStart > 0 {
        let cStart = min(Int(cs.gridColumnStart) - 1, Self.maxGridAutoRepeatTracks - 1)
        let cSpan = max(1, min(Int(cs.gridColumnSpan), Self.maxGridAutoRepeatTracks - cStart))
        colCount = max(colCount, cStart + cSpan)
      }
    }
    return colCount
  }

  private mutating func placeExplicitBothGridItems(
    in arena: inout LayoutArena,
    childStart: Int,
    childCount: Int,
    colCount: Int,
    maxRows: Int,
    occBase: Int,
    occRows: inout Int,
    occCount: inout Int,
    itemCount: inout Int,
    maxRowUsed: inout Int
  ) {
    for offset in 0..<childCount {
      let childRaw = arena.childArena[childStart + offset]
      guard let childIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else { continue }
      let cs = arena.slots[childIdx].style
      guard cs.display != .none && cs.position != .absolute else { continue }
      guard cs.gridColumnStart > 0 && cs.gridRowStart > 0 else { continue }

      let cStart = min(Int(cs.gridColumnStart) - 1, colCount - 1)
      let cSpan = max(1, min(Int(cs.gridColumnSpan), colCount - cStart))
      let rStart = min(Int(cs.gridRowStart) - 1, maxRows - 1)
      let rSpan = max(1, min(Int(cs.gridRowSpan), maxRows - rStart))
      ensureOccRows(rStart + rSpan, occRows: &occRows, occCount: &occCount, colCount: colCount)
      markGridCells(
        occBase: occBase, colCount: colCount,
        rowStart: rStart, rowSpan: rSpan, colStart: cStart, colSpan: cSpan
      )
      appendGridItem(
        slotIndex: childIdx, colStart: cStart, colSpan: cSpan, rowStart: rStart, rowSpan: rSpan
      )
      itemCount += 1
      maxRowUsed = max(maxRowUsed, rStart + rSpan)
    }
  }

  private mutating func placeExplicitRowGridItems(
    in arena: inout LayoutArena,
    childStart: Int,
    childCount: Int,
    colCount: Int,
    maxRows: Int,
    occBase: Int,
    occRows: inout Int,
    occCount: inout Int,
    itemCount: inout Int,
    maxRowUsed: inout Int
  ) {
    for offset in 0..<childCount {
      let childRaw = arena.childArena[childStart + offset]
      guard let childIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else { continue }
      let cs = arena.slots[childIdx].style
      guard cs.display != .none && cs.position != .absolute else { continue }
      guard cs.gridRowStart > 0 && cs.gridColumnStart <= 0 else { continue }

      let rStart = min(Int(cs.gridRowStart) - 1, maxRows - 1)
      let rSpan = max(1, min(Int(cs.gridRowSpan), maxRows - rStart))
      let cSpan = max(1, min(Int(cs.gridColumnSpan), colCount))
      ensureOccRows(rStart + rSpan, occRows: &occRows, occCount: &occCount, colCount: colCount)
      var cStart = 0
      for candidate in 0...(colCount - cSpan) {
        if cellsAreFree(
          occBase: occBase, colCount: colCount,
          rowStart: rStart, rowSpan: rSpan, colStart: candidate, colSpan: cSpan
        ) {
          cStart = candidate
          break
        }
      }
      markGridCells(
        occBase: occBase, colCount: colCount,
        rowStart: rStart, rowSpan: rSpan, colStart: cStart, colSpan: cSpan
      )
      appendGridItem(
        slotIndex: childIdx, colStart: cStart, colSpan: cSpan, rowStart: rStart, rowSpan: rSpan
      )
      itemCount += 1
      maxRowUsed = max(maxRowUsed, rStart + rSpan)
    }
  }

  private mutating func placeAutoRowGridItems(
    in arena: inout LayoutArena,
    childStart: Int,
    childCount: Int,
    colCount: Int,
    maxRows: Int,
    occBase: Int,
    occRows: inout Int,
    occCount: inout Int,
    itemCount: inout Int,
    maxRowUsed: inout Int
  ) {
    var cursorRow = 0
    var cursorCol = 0
    for offset in 0..<childCount {
      let childRaw = arena.childArena[childStart + offset]
      guard let childIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else { continue }
      let cs = arena.slots[childIdx].style
      guard cs.display != .none && cs.position != .absolute else { continue }
      guard cs.gridRowStart <= 0 else { continue }

      let rSpan = max(1, min(Int(cs.gridRowSpan), maxRows))
      let placed = findAutoRowPlacement(
        cs: cs,
        colCount: colCount,
        maxRows: maxRows,
        rSpan: rSpan,
        cursorRow: min(cursorRow, maxRows - 1),
        cursorCol: cursorCol,
        occBase: occBase,
        occRows: &occRows,
        occCount: &occCount
      )
      markGridCells(
        occBase: occBase, colCount: colCount,
        rowStart: placed.row, rowSpan: placed.rSpan, colStart: placed.col, colSpan: placed.cSpan
      )
      appendGridItem(
        slotIndex: childIdx, colStart: placed.col, colSpan: placed.cSpan,
        rowStart: placed.row, rowSpan: placed.rSpan
      )
      itemCount += 1
      maxRowUsed = max(maxRowUsed, placed.row + placed.rSpan)

      cursorRow = placed.row
      cursorCol = placed.col + placed.cSpan
      if cursorCol >= colCount {
        cursorRow = min(cursorRow + 1, maxRows - 1)
        cursorCol = 0
      }
    }
  }

  private mutating func findAutoRowPlacement(
    cs: borrowing CompactStyle,
    colCount: Int,
    maxRows: Int,
    rSpan: Int,
    cursorRow: Int,
    cursorCol: Int,
    occBase: Int,
    occRows: inout Int,
    occCount: inout Int
  ) -> (row: Int, col: Int, cSpan: Int, rSpan: Int) {
    let maxStartRow = max(0, maxRows - rSpan)
    if cs.gridColumnStart > 0 {
      let fixedCol = min(Int(cs.gridColumnStart) - 1, colCount - 1)
      let cSpan = max(1, min(Int(cs.gridColumnSpan), colCount - fixedCol))
      var r = min(fixedCol < cursorCol ? (cursorRow + 1) : cursorRow, maxStartRow)
      while true {
        ensureOccRows(r + rSpan, occRows: &occRows, occCount: &occCount, colCount: colCount)
        if cellsAreFree(
          occBase: occBase, colCount: colCount,
          rowStart: r, rowSpan: rSpan, colStart: fixedCol, colSpan: cSpan
        ) || r >= maxStartRow {
          return (r, fixedCol, cSpan, rSpan)
        }
        r += 1
      }
    }
    let cSpan = max(1, min(Int(cs.gridColumnSpan), colCount))
    var r = min(cursorRow, maxStartRow)
    var c = cursorCol
    while true {
      if c + cSpan > colCount {
        if r >= maxStartRow {
          ensureOccRows(r + rSpan, occRows: &occRows, occCount: &occCount, colCount: colCount)
          return (r, 0, cSpan, rSpan)
        }
        r += 1
        c = 0
      }
      ensureOccRows(r + rSpan, occRows: &occRows, occCount: &occCount, colCount: colCount)
      if cellsAreFree(
        occBase: occBase, colCount: colCount,
        rowStart: r, rowSpan: rSpan, colStart: c, colSpan: cSpan
      ) {
        return (r, c, cSpan, rSpan)
      }
      c += 1
    }
  }

  private mutating func ensureOccRows(
    _ neededRows: Int,
    occRows: inout Int,
    occCount: inout Int,
    colCount: Int
  ) {
    guard neededRows > occRows else { return }
    let extraCells = (neededRows - occRows) * colCount
    for _ in 0..<extraCells { gridOccupiedScratch.append(0) }
    occCount += extraCells
    occRows = neededRows
  }

  private mutating func markGridCells(
    occBase: Int,
    colCount: Int,
    rowStart: Int,
    rowSpan: Int,
    colStart: Int,
    colSpan: Int
  ) {
    for r in rowStart..<(rowStart + rowSpan) {
      for c in colStart..<(colStart + colSpan) {
        gridOccupiedScratch[occBase + r * colCount + c] = 1
      }
    }
  }

  private mutating func appendGridItem(
    slotIndex: Int,
    colStart: Int,
    colSpan: Int,
    rowStart: Int,
    rowSpan: Int
  ) {
    gridItemsScratch.append(
      GridItemState(
        slotIndex: slotIndex,
        colStart: colStart,
        colSpan: colSpan,
        rowStart: rowStart,
        rowSpan: rowSpan,
        resolvedCellW: 0,
        measuredH: 0,
        firstBaseline: .nan,
        lastBaseline: .nan,
        leafMeasured: false,
        intrinsicW: 0,
        intrinsicH: 0
      )
    )
  }

  private func cellsAreFree(
    occBase: Int,
    colCount: Int,
    rowStart: Int,
    rowSpan: Int,
    colStart: Int,
    colSpan: Int
  ) -> Bool {
    for r in rowStart..<(rowStart + rowSpan) {
      for c in colStart..<(colStart + colSpan) {
        if gridOccupiedScratch[occBase + r * colCount + c] != 0 {
          return false
        }
      }
    }
    return true
  }
}
