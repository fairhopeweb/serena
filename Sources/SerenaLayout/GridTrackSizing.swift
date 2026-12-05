/// CSS Grid track sizing (`points`, `auto`, `fr`), spanning deficit distribution, and offset math.

extension LayoutStore {
  internal mutating func resolveGridColumns(
    itemBase: Int,
    itemCount: Int,
    metrics: GridMetrics,
    box: ResolvedBox,
    measureLeaf: LeafMeasure
  ) {
    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      guard item.colSpan == 1 else {
        continue
      }
      if case .auto = gridTracksScratch[metrics.colBase + item.colStart].track {
        let outerW = measureGridItemWidth(
          itemIndex: itemBase + i, box: box, measureLeaf: measureLeaf)
        gridTracksScratch[metrics.colBase + item.colStart].size = max(
          gridTracksScratch[metrics.colBase + item.colStart].size,
          outerW
        )
      }
    }

    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      guard item.colSpan > 1 else {
        continue
      }
      let autoCount = countAutoTracks(
        trackBase: metrics.colBase,
        start: item.colStart,
        span: item.colSpan
      )
      guard autoCount > 0 else {
        continue
      }
      let outerW = measureGridItemWidth(itemIndex: itemBase + i, box: box, measureLeaf: measureLeaf)
      let currentW = spannedSize(
        trackBase: metrics.colBase,
        start: item.colStart,
        span: item.colSpan,
        gap: metrics.colGap
      )
      if outerW > currentW {
        let share = (outerW - currentW) / Float(autoCount)
        for c in item.colStart..<(item.colStart + item.colSpan) {
          if case .auto = gridTracksScratch[metrics.colBase + c].track {
            gridTracksScratch[metrics.colBase + c].size += share
          }
        }
      }
    }

    let targetW = box.definiteW.map { max(0, $0 - box.insetH) }
    distributeFrTracks(
      trackBase: metrics.colBase,
      trackCount: metrics.colCount,
      gap: metrics.colGap,
      availableSpace: targetW,
      isColumn: true,
      alignItems: metrics.alignItems,
      itemBase: itemBase,
      itemCount: itemCount,
      box: box,
      measureLeaf: measureLeaf
    )
  }

  internal mutating func resolveGridRows(
    itemBase: Int,
    itemCount: Int,
    metrics: GridMetrics,
    box: ResolvedBox,
    measureLeaf: LeafMeasure
  ) {
    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      guard item.rowSpan == 1 else {
        continue
      }
      if case .auto = gridTracksScratch[metrics.rowBase + item.rowStart].track {
        let outerH = measureGridItemHeight(
          itemIndex: itemBase + i,
          cellW: item.resolvedCellW,
          alignItems: metrics.alignItems,
          box: box,
          measureLeaf: measureLeaf
        )
        gridTracksScratch[metrics.rowBase + item.rowStart].size = max(
          gridTracksScratch[metrics.rowBase + item.rowStart].size,
          outerH
        )
      }
    }

    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      guard item.rowSpan > 1 else {
        continue
      }
      let autoCount = countAutoTracks(
        trackBase: metrics.rowBase,
        start: item.rowStart,
        span: item.rowSpan
      )
      guard autoCount > 0 else {
        continue
      }
      let outerH = measureGridItemHeight(
        itemIndex: itemBase + i,
        cellW: item.resolvedCellW,
        alignItems: metrics.alignItems,
        box: box,
        measureLeaf: measureLeaf
      )
      let currentH = spannedSize(
        trackBase: metrics.rowBase,
        start: item.rowStart,
        span: item.rowSpan,
        gap: metrics.rowGap
      )
      if outerH > currentH {
        let share = (outerH - currentH) / Float(autoCount)
        for r in item.rowStart..<(item.rowStart + item.rowSpan) {
          if case .auto = gridTracksScratch[metrics.rowBase + r].track {
            gridTracksScratch[metrics.rowBase + r].size += share
          }
        }
      }
    }

    let targetH = box.definiteH.map { max(0, $0 - box.insetV) }
    distributeFrTracks(
      trackBase: metrics.rowBase,
      trackCount: metrics.rowCount,
      gap: metrics.rowGap,
      availableSpace: targetH,
      isColumn: false,
      alignItems: metrics.alignItems,
      itemBase: itemBase,
      itemCount: itemCount,
      box: box,
      measureLeaf: measureLeaf
    )
  }

  private mutating func distributeFrTracks(
    trackBase: Int,
    trackCount: Int,
    gap: Float,
    availableSpace: Float?,
    isColumn: Bool,
    alignItems: AlignItems,
    itemBase: Int,
    itemCount: Int,
    box: ResolvedBox,
    measureLeaf: LeafMeasure
  ) {
    var sumFr: Float = 0
    var nonFrUsed: Float = 0
    for t in 0..<trackCount {
      let state = gridTracksScratch[trackBase + t]
      if case .fr(let weight) = state.track {
        sumFr += LayoutSanitize.finiteNonNegative(weight)
      } else {
        nonFrUsed += state.size
      }
    }
    guard sumFr > 0 else {
      return
    }

    let frUnit: Float
    if let availableSpace {
      let totalGaps = gap * Float(max(0, trackCount - 1))
      let freeSpace = max(0, availableSpace - totalGaps - nonFrUsed)
      frUnit = freeSpace / max(1.0, sumFr)
    } else {
      var inferredUnit: Float = 0
      for i in 0..<itemCount {
        let item = gridItemsScratch[itemBase + i]
        let span = isColumn ? item.colSpan : item.rowSpan
        let start = isColumn ? item.colStart : item.rowStart
        var spanFr: Float = 0
        var spanNonFr: Float = gap * Float(max(0, span - 1))
        for t in start..<(start + span) {
          let state = gridTracksScratch[trackBase + t]
          if case .fr(let weight) = state.track {
            spanFr += LayoutSanitize.finiteNonNegative(weight)
          } else {
            spanNonFr += state.size
          }
        }
        guard spanFr > 0 else {
          continue
        }
        let needed: Float =
          isColumn
          ? measureGridItemWidth(itemIndex: itemBase + i, box: box, measureLeaf: measureLeaf)
          : measureGridItemHeight(
            itemIndex: itemBase + i,
            cellW: item.resolvedCellW,
            alignItems: alignItems,
            box: box,
            measureLeaf: measureLeaf
          )
        let frNeeded = max(0, needed - spanNonFr)
        inferredUnit = max(inferredUnit, frNeeded / spanFr)
      }
      frUnit = inferredUnit
    }

    for t in 0..<trackCount {
      if case .fr(let weight) = gridTracksScratch[trackBase + t].track {
        gridTracksScratch[trackBase + t].size = LayoutSanitize.finiteNonNegative(weight) * frUnit
      }
    }
  }

  private mutating func measureGridItemWidth(
    itemIndex: Int,
    box: ResolvedBox,
    measureLeaf: LeafMeasure
  ) -> Float {
    let childIdx = gridItemsScratch[itemIndex].slotIndex
    let childStyle = slots[childIdx].style
    let mH = LayoutSanitize.finiteEdges(childStyle.margin).horizontal
    let input = SolveInput(
      knownWidth: nil,
      knownHeight: nil,
      availableWidth: box.availInnerW.map { max(0, $0 - mH) },
      availableHeight: box.availInnerH,
      parentInnerWidth: box.availInnerW,
      parentInnerHeight: box.availInnerH,
      runMode: .computeSize,
      isRoot: false
    )
    let result = solveNode(childIdx, input: input, measureLeaf: measureLeaf)
    if result.leafMeasured {
      gridItemsScratch[itemIndex].leafMeasured = true
      gridItemsScratch[itemIndex].intrinsicW = result.intrinsicSize.x
      gridItemsScratch[itemIndex].intrinsicH = result.intrinsicSize.y
    }
    return result.size.x + mH
  }

  private mutating func measureGridItemHeight(
    itemIndex: Int,
    cellW: Float,
    alignItems: AlignItems,
    box: ResolvedBox,
    measureLeaf: LeafMeasure
  ) -> Float {
    let childIdx = gridItemsScratch[itemIndex].slotIndex
    let childStyle = slots[childIdx].style
    let margin = LayoutSanitize.finiteEdges(childStyle.margin)
    let mH = margin.horizontal
    let mV = margin.vertical
    let availW = max(0, cellW - mH)
    let align = childStyle.alignSelf ?? alignItems
    let styleW = childStyle.width.resolve(against: cellW)
    let styleH = childStyle.height.resolve(against: box.availInnerH)
    let hasAspectRatio = Self.validAspectRatio(childStyle) != nil

    let knownW: Float?
    if let styleW {
      knownW =
        ResolvedBox.clampAxis(
          styleW,
          minVal: childStyle.minWidth.resolve(against: cellW),
          maxVal: childStyle.maxWidth.resolve(against: cellW)
        ).0
    } else if align == .stretch && !(hasAspectRatio && styleH != nil) {
      knownW =
        ResolvedBox.clampAxis(
          availW,
          minVal: childStyle.minWidth.resolve(against: cellW),
          maxVal: childStyle.maxWidth.resolve(against: cellW)
        ).0
    } else {
      knownW = nil
    }

    let input = SolveInput(
      knownWidth: knownW,
      knownHeight: nil,
      availableWidth: availW,
      availableHeight: box.availInnerH.map { max(0, $0 - mV) },
      parentInnerWidth: cellW,
      parentInnerHeight: box.availInnerH,
      runMode: .computeSize,
      isRoot: false
    )
    let result = solveNode(childIdx, input: input, measureLeaf: measureLeaf)
    if result.leafMeasured {
      gridItemsScratch[itemIndex].leafMeasured = true
      gridItemsScratch[itemIndex].intrinsicW = result.intrinsicSize.x
      gridItemsScratch[itemIndex].intrinsicH = result.intrinsicSize.y
    }
    return result.size.y + mV
  }

  internal func countAutoTracks(trackBase: Int, start: Int, span: Int) -> Int {
    var count = 0
    for i in start..<(start + span) {
      if case .auto = gridTracksScratch[trackBase + i].track {
        count += 1
      }
    }
    return count
  }

  internal func spannedSize(trackBase: Int, start: Int, span: Int, gap: Float) -> Float {
    var total: Float = 0
    for i in start..<(start + span) {
      total += gridTracksScratch[trackBase + i].size
    }
    if span > 1 {
      total += gap * Float(span - 1)
    }
    return total
  }

  internal mutating func computeTrackOffsets(
    trackBase: Int,
    count: Int,
    startOffset: Float,
    gap: Float
  ) -> Float {
    var cursor = startOffset
    for i in 0..<count {
      gridTracksScratch[trackBase + i].offset = cursor
      cursor += gridTracksScratch[trackBase + i].size
      if i + 1 < count {
        cursor += gap
      }
    }
    return cursor - startOffset
  }
}
