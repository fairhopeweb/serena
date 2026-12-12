/// CSS Grid cell positioning (`justifyItems`/`justifySelf`, `alignItems`/`alignSelf`,
/// per-row baselines, `autoMargins`, and RTL mirroring) and container baseline propagation.

extension LayoutSolver {
  internal mutating func positionGridItems(
    in arena: inout LayoutArena,
    itemBase: Int,
    itemCount: Int,
    metrics: GridMetrics,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) -> (first: Float?, last: Float?) {
    var firstB: Float? = nil
    var lastB: Float? = nil
    var minY = Float.greatestFiniteMagnitude
    var maxY = -Float.greatestFiniteMagnitude

    for i in 0..<itemCount {
      let idx = itemBase + i
      let step = prepareGridItemPlacement(in: arena, idx: idx, metrics: metrics)
      let childResult = solveNode(
        in: &arena,
        step.slotIndex, input: step.input, measureLeaf: measureLeaf,
        customContainer: customContainer
      )
      finishGridItemPlacement(
        in: &arena,
        idx: idx,
        cellX: step.cellX,
        cellY: step.cellY,
        cellW: step.cellW,
        cellH: step.cellH,
        childResult: childResult,
        metrics: metrics,
        firstB: &firstB,
        lastB: &lastB,
        minY: &minY,
        maxY: &maxY
      )
    }
    return (firstB, lastB)
  }

  private func prepareGridItemPlacement(
    in arena: borrowing LayoutArena,
    idx: Int,
    metrics: GridMetrics
  ) -> (slotIndex: Int, cellX: Float, cellY: Float, cellW: Float, cellH: Float, input: SolveInput) {
    let item = gridItemsScratch[idx]
    let cs = arena.slots[item.slotIndex].style
    let cellW = item.resolvedCellW
    let cellH = spannedSize(
      trackBase: metrics.rowBase, start: item.rowStart, span: item.rowSpan, gap: metrics.rowGap
    )
    let cellX = resolvedCellX(item: item, metrics: metrics, cellW: cellW)
    let cellY = gridTracksScratch[metrics.rowBase + item.rowStart].offset

    let pm = LayoutSanitize.physicalMargins(cs.margin, auto: cs.autoMargins, isRTL: metrics.isRTL)
    let autoTop = cs.autoMargins.contains(.top)
    let autoBottom = cs.autoMargins.contains(.bottom)
    let justify = cs.justifySelf ?? metrics.justifyItems
    let align = cs.alignSelf ?? metrics.alignItems
    let styleW = cs.width.resolve(against: cellW)
    let styleH = cs.height.resolve(against: cellH)
    let hasAspectRatio = Self.validAspectRatio(cs) != nil

    let knownW: Float?
    if let styleW {
      knownW = styleW
    } else if justify == .stretch && !pm.autoLeft && !pm.autoRight
      && !(hasAspectRatio && styleH != nil)
    {
      knownW = max(0, cellW - pm.left - pm.right)
    } else {
      knownW = nil
    }

    let knownH: Float?
    if let styleH {
      knownH = styleH
    } else if align == .stretch && !autoTop && !autoBottom && !hasAspectRatio {
      knownH = max(0, cellH - pm.top - pm.bottom)
    } else {
      knownH = nil
    }

    let input = SolveInput(
      knownWidth: knownW,
      knownHeight: knownH,
      availableWidth: .definite(max(0, cellW - pm.left - pm.right)),
      availableHeight: .definite(max(0, cellH - pm.top - pm.bottom)),
      parentInnerWidth: cellW,
      parentInnerHeight: cellH,
      runMode: .performLayout,
      isRoot: false
    )
    return (item.slotIndex, cellX, cellY, cellW, cellH, input)
  }

  private mutating func finishGridItemPlacement(
    in arena: inout LayoutArena,
    idx: Int,
    cellX: Float,
    cellY: Float,
    cellW: Float,
    cellH: Float,
    childResult: SolveResult,
    metrics: GridMetrics,
    firstB: inout Float?,
    lastB: inout Float?,
    minY: inout Float,
    maxY: inout Float
  ) {
    let slotIdx = gridItemsScratch[idx].slotIndex
    if childResult.firstBaseline != nil {
      gridItemsScratch[idx].firstBaseline = childResult.rawFirstBaseline
    } else if gridItemsScratch[idx].firstBaseline.isFinite && !replayingExplanation {
      arena.slots[slotIdx].rawFirstBaseline = gridItemsScratch[idx].firstBaseline
    }
    if childResult.lastBaseline != nil {
      gridItemsScratch[idx].lastBaseline = childResult.rawLastBaseline
    } else if gridItemsScratch[idx].lastBaseline.isFinite && !replayingExplanation {
      arena.slots[slotIdx].rawLastBaseline = gridItemsScratch[idx].lastBaseline
    }
    gridItemsScratch[idx].measuredH = childResult.size.y

    let item = gridItemsScratch[idx]
    let cs = arena.slots[slotIdx].style
    let pm = LayoutSanitize.physicalMargins(cs.margin, auto: cs.autoMargins, isRTL: metrics.isRTL)
    let justify = cs.justifySelf ?? metrics.justifyItems
    let align = cs.alignSelf ?? metrics.alignItems

    let offsetX = Self.gridHorizontalOffset(
      justify: justify, cellW: cellW, itemW: childResult.size.x,
      mL: pm.left, mR: pm.right, autoLeft: pm.autoLeft, autoRight: pm.autoRight,
      isRTL: metrics.isRTL
    )
    let offsetY = Self.gridVerticalOffset(
      align: align, rowTrack: gridTracksScratch[metrics.rowBase + item.rowStart],
      rowSpan: item.rowSpan, cellH: cellH, itemH: childResult.size.y,
      itemFirstB: item.firstBaseline, itemLastB: item.lastBaseline,
      mT: pm.top, mB: pm.bottom,
      autoTop: cs.autoMargins.contains(.top), autoBottom: cs.autoMargins.contains(.bottom)
    )

    if item.firstBaseline.isFinite {
      let y = cellY + offsetY + item.firstBaseline
      if y < minY {
        minY = y
        firstB = y
      }
    }
    if item.lastBaseline.isFinite {
      let y = cellY + offsetY + item.lastBaseline
      if y > maxY {
        maxY = y
        lastB = y
      }
    }

    let rect = LayoutRect(
      x: cellX + offsetX, y: cellY + offsetY,
      width: childResult.size.x, height: childResult.size.y
    )
    if !replayingExplanation {
      arena.slots[slotIdx].layout = rect
    }
    if arena.recordExplanations {
      arena.resetParentExplanation(slotIdx, selfResult: childResult, rect: rect)
      arena.explanations[slotIdx].flags.insert(.gridItem)
      arena.explanations[slotIdx].gridColStart = UInt16(clamping: item.colStart)
      arena.explanations[slotIdx].gridColSpan = UInt16(clamping: item.colSpan)
      arena.explanations[slotIdx].gridRowStart = UInt16(clamping: item.rowStart)
      arena.explanations[slotIdx].gridRowSpan = UInt16(clamping: item.rowSpan)
      if item.leafMeasured {
        arena.explanations[slotIdx].flags.insert(.leafMeasured)
        if !childResult.leafMeasured {
          arena.explanations[slotIdx].intrinsicWidth = item.intrinsicW
          arena.explanations[slotIdx].intrinsicHeight = item.intrinsicH
        }
      }
    }
  }

  private func resolvedCellX(item: GridItemState, metrics: GridMetrics, cellW: Float) -> Float {
    if !metrics.isRTL {
      return gridTracksScratch[metrics.colBase + item.colStart].offset
    }
    let first = gridTracksScratch[metrics.colBase + item.colStart]
    return (first.offset + first.size) - cellW
  }

  internal func computeGridProbeBaselines(
    in arena: borrowing LayoutArena,
    itemBase: Int,
    itemCount: Int,
    metrics: GridMetrics
  ) -> (first: Float?, last: Float?) {
    var hasAnyBaseline = false
    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      if item.firstBaseline.isFinite || item.lastBaseline.isFinite {
        hasAnyBaseline = true
        break
      }
    }
    guard hasAnyBaseline else { return (nil, nil) }
    var firstB: Float? = nil
    var lastB: Float? = nil
    var minY = Float.greatestFiniteMagnitude
    var maxY = -Float.greatestFiniteMagnitude
    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      let cs = arena.slots[item.slotIndex].style
      let cellY = gridTracksScratch[metrics.rowBase + item.rowStart].offset
      let cellH = spannedSize(
        trackBase: metrics.rowBase, start: item.rowStart, span: item.rowSpan, gap: metrics.rowGap
      )
      let pm = LayoutSanitize.physicalMargins(cs.margin, auto: cs.autoMargins, isRTL: metrics.isRTL)
      let align = cs.alignSelf ?? metrics.alignItems
      let offsetY = Self.gridVerticalOffset(
        align: align, rowTrack: gridTracksScratch[metrics.rowBase + item.rowStart],
        rowSpan: item.rowSpan, cellH: cellH, itemH: item.measuredH,
        itemFirstB: item.firstBaseline, itemLastB: item.lastBaseline,
        mT: pm.top, mB: pm.bottom,
        autoTop: cs.autoMargins.contains(.top), autoBottom: cs.autoMargins.contains(.bottom)
      )
      if item.firstBaseline.isFinite {
        let y = cellY + offsetY + item.firstBaseline
        if y < minY {
          minY = y
          firstB = y
        }
      }
      if item.lastBaseline.isFinite {
        let y = cellY + offsetY + item.lastBaseline
        if y > maxY {
          maxY = y
          lastB = y
        }
      }
    }
    return (firstB, lastB)
  }

  private static func gridHorizontalOffset(
    justify: AlignItems,
    cellW: Float,
    itemW: Float,
    mL: Float,
    mR: Float,
    autoLeft: Bool,
    autoRight: Bool,
    isRTL: Bool
  ) -> Float {
    let free = max(0, cellW - itemW - mL - mR)
    if autoLeft && autoRight { return mL + free * 0.5 }
    if autoLeft { return cellW - itemW - mR }
    if autoRight { return mL }
    switch justify {
    case .stretch:
      return mL
    case .start, .firstBaseline:
      return isRTL ? (cellW - itemW - mR) : mL
    case .center:
      return mL + (cellW - itemW - mL - mR) * 0.5
    case .end, .lastBaseline:
      return isRTL ? mL : (cellW - itemW - mR)
    }
  }

  private static func gridVerticalOffset(
    align: AlignItems,
    rowTrack: GridTrackState,
    rowSpan: Int,
    cellH: Float,
    itemH: Float,
    itemFirstB: Float,
    itemLastB: Float,
    mT: Float,
    mB: Float,
    autoTop: Bool,
    autoBottom: Bool
  ) -> Float {
    let free = max(0, cellH - itemH - mT - mB)
    if autoTop && autoBottom { return mT + free * 0.5 }
    if autoTop { return cellH - itemH - mB }
    if autoBottom { return mT }
    switch align {
    case .start, .stretch:
      return mT
    case .center:
      return mT + (cellH - itemH - mT - mB) * 0.5
    case .end:
      return cellH - itemH - mB
    case .firstBaseline:
      if rowSpan == 1 && rowTrack.hasFirstBaseline {
        let b = itemFirstB.isFinite ? itemFirstB : itemH
        return rowTrack.firstMaxAscent - b
      }
      return mT
    case .lastBaseline:
      if rowSpan == 1 && rowTrack.hasLastBaseline {
        let b = itemLastB.isFinite ? itemLastB : itemH
        return (cellH - rowTrack.lastMaxDescent) - b
      }
      return cellH - itemH - mB
    }
  }
}
