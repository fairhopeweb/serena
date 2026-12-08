/// Pure-Swift CSS Grid layout solver operating over `LayoutStore`'s `UniqueArray` scratch stacks.

internal struct GridItemState: BitwiseCopyable, Sendable {
  internal var slotIndex: Int
  internal var colStart: Int
  internal var colSpan: Int
  internal var rowStart: Int
  internal var rowSpan: Int
  internal var resolvedCellW: Float
  internal var leafMeasured: Bool
  internal var intrinsicW: Float
  internal var intrinsicH: Float
}

internal struct GridTrackState: BitwiseCopyable, Sendable {
  internal var track: GridTrack
  internal var size: Float
  internal var offset: Float
}

internal struct GridMetrics: BitwiseCopyable {
  internal var colBase: Int
  internal var colCount: Int
  internal var rowBase: Int
  internal var rowCount: Int
  internal var colGap: Float
  internal var rowGap: Float
  internal var alignItems: AlignItems
}

extension LayoutStore {
  internal mutating func solveGrid(
    _ nodeIdx: Int,
    input: SolveInput,
    measureLeaf: LeafMeasure
  ) -> SolveResult {
    let style = slots[nodeIdx].style
    let box = Self.resolveBox(style: style, input: input, isContainer: true)
    let colGap = LayoutSanitize.finiteNonNegative(style.columnGap)
    let rowGap = LayoutSanitize.finiteNonNegative(style.rowGap)

    let itemBase = gridItemsScratch.count
    let trackBase = gridTracksScratch.count

    let tmplIdx = slots[nodeIdx].gridTemplateIndex
    let explicitColCount: Int
    let explicitRowCount: Int
    if tmplIdx != Self.noIndex {
      explicitColCount = Int(gridTemplates[Int(tmplIdx)].colCount)
      explicitRowCount = Int(gridTemplates[Int(tmplIdx)].rowCount)
    } else {
      explicitColCount = 0
      explicitRowCount = 0
    }

    let colCount = max(1, explicitColCount)
    let (itemCount, totalRows, occCount) = placeGridItems(
      nodeIdx: nodeIdx,
      colCount: colCount,
      minRows: explicitRowCount,
      runMode: input.runMode
    )

    let rowCount = max(explicitRowCount, totalRows)
    let colBase = trackBase
    appendColumnTracks(tmplIdx: tmplIdx, colCount: colCount)
    let rowBase = gridTracksScratch.count
    appendRowTracks(tmplIdx: tmplIdx, rowCount: rowCount)

    let metrics = GridMetrics(
      colBase: colBase,
      colCount: colCount,
      rowBase: rowBase,
      rowCount: rowCount,
      colGap: colGap,
      rowGap: rowGap,
      alignItems: style.alignItems
    )

    resolveGridColumns(
      itemBase: itemBase,
      itemCount: itemCount,
      metrics: metrics,
      box: box,
      measureLeaf: measureLeaf
    )

    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      gridItemsScratch[itemBase + i].resolvedCellW = spannedSize(
        trackBase: colBase,
        start: item.colStart,
        span: item.colSpan,
        gap: colGap
      )
    }

    resolveGridRows(
      itemBase: itemBase,
      itemCount: itemCount,
      metrics: metrics,
      box: box,
      measureLeaf: measureLeaf
    )

    let totalColSize = computeTrackOffsets(
      trackBase: colBase,
      count: colCount,
      startOffset: box.insetLeft,
      gap: colGap
    )
    let totalRowSize = computeTrackOffsets(
      trackBase: rowBase,
      count: rowCount,
      startOffset: box.insetTop,
      gap: rowGap
    )

    let intrinsicW = totalColSize + box.insetH
    let intrinsicH = totalRowSize + box.insetV
    let (finalW, wClamped) = box.clampWidth(box.definiteW ?? intrinsicW)
    let (finalH, hClamped) = box.clampHeight(box.definiteH ?? intrinsicH)
    let finalSize = SIMD2(finalW, finalH)

    if input.runMode == .performLayout {
      positionGridItems(
        itemBase: itemBase,
        itemCount: itemCount,
        metrics: metrics,
        alignItems: style.alignItems,
        measureLeaf: measureLeaf
      )
      positionAbsoluteChildren(
        parentIdx: nodeIdx,
        parentStyle: style,
        parentSize: finalSize,
        measureLeaf: measureLeaf
      )
    }

    if occCount > 0 {
      gridOccupiedScratch.removeLast(occCount)
    }
    let totalTracks = colCount + rowCount
    if totalTracks > 0 {
      gridTracksScratch.removeLast(totalTracks)
    }
    if itemCount > 0 {
      gridItemsScratch.removeLast(itemCount)
    }

    return SolveResult(
      size: finalSize,
      intrinsicSize: SIMD2(intrinsicW, intrinsicH),
      clampedByMinMax: box.clampedByMinMax || wClamped || hClamped,
      aspectRatioApplied: box.aspectRatioApplied,
      leafMeasured: false
    )
  }

  private mutating func placeGridItems(
    nodeIdx: Int,
    colCount: Int,
    minRows: Int,
    runMode: RunMode
  ) -> (itemCount: Int, rowCount: Int, occCount: Int) {
    let childStart = Int(slots[nodeIdx].childStart)
    let childCount = Int(slots[nodeIdx].childCount)
    let occBase = gridOccupiedScratch.count
    var occRows = max(1, minRows)
    var occCount = occRows * colCount
    for _ in 0..<occCount {
      gridOccupiedScratch.append(0)
    }

    var itemCount = 0
    var maxRowUsed = minRows
    var cursorRow = 0
    var cursorCol = 0

    for offset in 0..<childCount {
      let childRaw = childArena[childStart + offset]
      guard let childIdx = liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else {
        continue
      }
      let childStyle = slots[childIdx].style
      if childStyle.display == .none {
        if runMode == .performLayout {
          collapseDisplayNone(childIdx)
        }
        continue
      }
      if childStyle.position == .absolute {
        continue
      }

      let colSpan = max(1, min(Int(childStyle.gridColumnSpan), colCount))
      let rowSpan = max(1, Int(childStyle.gridRowSpan))

      var placedRow = cursorRow
      var placedCol = cursorCol
      while true {
        if placedCol + colSpan > colCount {
          placedRow += 1
          placedCol = 0
        }
        let neededRows = placedRow + rowSpan
        if neededRows > occRows {
          let extraCells = (neededRows - occRows) * colCount
          for _ in 0..<extraCells {
            gridOccupiedScratch.append(0)
          }
          occCount += extraCells
          occRows = neededRows
        }
        if cellsAreFree(
          occBase: occBase,
          colCount: colCount,
          rowStart: placedRow,
          rowSpan: rowSpan,
          colStart: placedCol,
          colSpan: colSpan
        ) {
          break
        }
        placedCol += 1
      }

      for r in placedRow..<(placedRow + rowSpan) {
        for c in placedCol..<(placedCol + colSpan) {
          gridOccupiedScratch[occBase + r * colCount + c] = 1
        }
      }

      gridItemsScratch.append(
        GridItemState(
          slotIndex: childIdx,
          colStart: placedCol,
          colSpan: colSpan,
          rowStart: placedRow,
          rowSpan: rowSpan,
          resolvedCellW: 0,
          leafMeasured: false,
          intrinsicW: 0,
          intrinsicH: 0
        )
      )
      itemCount += 1
      maxRowUsed = max(maxRowUsed, placedRow + rowSpan)

      cursorRow = placedRow
      cursorCol = placedCol + colSpan
      if cursorCol >= colCount {
        cursorRow += 1
        cursorCol = 0
      }
    }

    return (itemCount, maxRowUsed, occCount)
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

  private mutating func appendColumnTracks(tmplIdx: UInt32, colCount: Int) {
    let explicitCols = tmplIdx != Self.noIndex ? Int(gridTemplates[Int(tmplIdx)].colCount) : 0
    let colStart = tmplIdx != Self.noIndex ? Int(gridTemplates[Int(tmplIdx)].colStart) : 0
    for c in 0..<colCount {
      let track: GridTrack = c < explicitCols ? gridTrackArena[colStart + c] : .auto
      let initial: Float
      if case .points(let pts) = track {
        initial = LayoutSanitize.finiteNonNegative(pts)
      } else {
        initial = 0
      }
      gridTracksScratch.append(GridTrackState(track: track, size: initial, offset: 0))
    }
  }

  private mutating func appendRowTracks(tmplIdx: UInt32, rowCount: Int) {
    let explicitRows = tmplIdx != Self.noIndex ? Int(gridTemplates[Int(tmplIdx)].rowCount) : 0
    let rowStart = tmplIdx != Self.noIndex ? Int(gridTemplates[Int(tmplIdx)].rowStart) : 0
    for r in 0..<rowCount {
      let track: GridTrack = r < explicitRows ? gridTrackArena[rowStart + r] : .auto
      let initial: Float
      if case .points(let pts) = track {
        initial = LayoutSanitize.finiteNonNegative(pts)
      } else {
        initial = 0
      }
      gridTracksScratch.append(GridTrackState(track: track, size: initial, offset: 0))
    }
  }

  private mutating func positionGridItems(
    itemBase: Int,
    itemCount: Int,
    metrics: GridMetrics,
    alignItems: AlignItems,
    measureLeaf: LeafMeasure
  ) {
    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      let childStyle = slots[item.slotIndex].style
      let cellX = gridTracksScratch[metrics.colBase + item.colStart].offset
      let cellY = gridTracksScratch[metrics.rowBase + item.rowStart].offset
      let cellW = item.resolvedCellW
      let cellH = spannedSize(
        trackBase: metrics.rowBase,
        start: item.rowStart,
        span: item.rowSpan,
        gap: metrics.rowGap
      )

      let margin = LayoutSanitize.finiteEdges(childStyle.margin)
      let mL = margin.leading
      let mR = margin.trailing
      let mT = margin.top
      let mB = margin.bottom
      let align = childStyle.alignSelf ?? alignItems
      let styleW = childStyle.width.resolve(against: cellW)
      let styleH = childStyle.height.resolve(against: cellH)
      let hasAspectRatio = Self.validAspectRatio(childStyle) != nil

      let knownW: Float?
      if let styleW {
        knownW = styleW
      } else if align == .stretch && !(hasAspectRatio && styleH != nil) {
        knownW = max(0, cellW - mL - mR)
      } else {
        knownW = nil
      }

      let knownH: Float?
      if let styleH {
        knownH = styleH
      } else if align == .stretch && !hasAspectRatio {
        knownH = max(0, cellH - mT - mB)
      } else {
        knownH = nil
      }

      let childInput = SolveInput(
        knownWidth: knownW,
        knownHeight: knownH,
        availableWidth: max(0, cellW - mL - mR),
        availableHeight: max(0, cellH - mT - mB),
        parentInnerWidth: cellW,
        parentInnerHeight: cellH,
        runMode: .performLayout,
        isRoot: false
      )
      let childResult = solveNode(item.slotIndex, input: childInput, measureLeaf: measureLeaf)

      let offsetX: Float
      let offsetY: Float
      switch align {
      case .start, .stretch:
        offsetX = mL
        offsetY = mT
      case .center:
        offsetX = mL + (cellW - childResult.size.x - mL - mR) * 0.5
        offsetY = mT + (cellH - childResult.size.y - mT - mB) * 0.5
      case .end:
        offsetX = cellW - childResult.size.x - mR
        offsetY = cellH - childResult.size.y - mB
      }

      let rect = LayoutRect(
        x: cellX + offsetX,
        y: cellY + offsetY,
        width: childResult.size.x,
        height: childResult.size.y
      )
      slots[item.slotIndex].layout = rect
      resetParentExplanation(item.slotIndex, selfResult: childResult, rect: rect)
      explanations[item.slotIndex].flags.insert(.gridItem)
      explanations[item.slotIndex].gridColStart = UInt16(clamping: item.colStart)
      explanations[item.slotIndex].gridColSpan = UInt16(clamping: item.colSpan)
      explanations[item.slotIndex].gridRowStart = UInt16(clamping: item.rowStart)
      explanations[item.slotIndex].gridRowSpan = UInt16(clamping: item.rowSpan)
      if item.leafMeasured {
        explanations[item.slotIndex].flags.insert(.leafMeasured)
        if !childResult.leafMeasured {
          explanations[item.slotIndex].intrinsicWidth = item.intrinsicW
          explanations[item.slotIndex].intrinsicHeight = item.intrinsicH
        }
      }
    }
  }
}
