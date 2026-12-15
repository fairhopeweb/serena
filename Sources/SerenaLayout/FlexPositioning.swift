/// Flexbox RTL/reverse/baseline-aware final line positioning and baseline propagation.

extension LayoutSolver {
  internal mutating func positionFlexLines(
    in arena: inout LayoutArena,
    lineBase: Int,
    lineCount: Int,
    itemBase: Int,
    axis: borrowing FlexAxisContext,
    finalSize: SIMD2<Float>,
    finalInnerMain: Float,
    crossLeading: Float,
    crossBetween: Float,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) -> (first: Float?, last: Float?) {
    let parentDefW = axis.isRow ? axis.definiteInnerMain : axis.definiteInnerCross
    let parentDefH = axis.isRow ? axis.definiteInnerCross : axis.definiteInnerMain
    let finalInnerW = max(0, finalSize.x - axis.insetH)
    let finalInnerH = max(0, finalSize.y - axis.insetV)
    var crossCursor = crossLeading
    var firstB: Float? = nil
    var lastB: Float? = nil
    var minY: Float = Float.greatestFiniteMagnitude
    var maxY: Float = -Float.greatestFiniteMagnitude

    for l in 0..<lineCount {
      let lineStep = prepareFlexLinePlacement(
        lineIdx: lineBase + l, itemBase: itemBase, axis: axis,
        finalSize: finalSize, finalInnerMain: finalInnerMain, crossCursor: crossCursor
      )
      var mainCursor = lineStep.leading

      for i in 0..<lineStep.itemCount {
        let idx = itemBase + lineStep.itemOffset + i
        let step = prepareFlexItemPlacement(
          idx: idx, lineIdx: lineBase + l, mainCursor: mainCursor,
          autoShare: lineStep.autoShare, between: lineStep.between,
          linePhysicalStart: lineStep.linePhysicalStart, axis: axis, finalSize: finalSize
        )
        let childInput = SolveInput(
          knownWidth: step.w,
          knownHeight: step.h,
          availableWidth: .definite(finalInnerW),
          availableHeight: .definite(finalInnerH),
          parentInnerWidth: parentDefW,
          parentInnerHeight: parentDefH,
          runMode: .performLayout,
          isRoot: false
        )
        let childResult = solveNode(
          in: &arena,
          step.slotIndex, input: childInput, measureLeaf: measureLeaf,
          customContainer: customContainer
        )
        finishFlexItemPlacement(
          in: &arena,
          idx: idx, slotIdx: step.slotIndex, x: step.x, y: step.y,
          childResult: childResult, isRow: axis.isRow, lineCount: lineCount,
          firstB: &firstB, lastB: &lastB, minY: &minY, maxY: &maxY
        )
        mainCursor = step.nextMainCursor
      }
      crossCursor += lineStep.crossSize + crossBetween
    }

    return (firstB, lastB)
  }

  private func prepareFlexLinePlacement(
    lineIdx: Int,
    itemBase: Int,
    axis: borrowing FlexAxisContext,
    finalSize: SIMD2<Float>,
    finalInnerMain: Float,
    crossCursor: Float
  ) -> (
    itemOffset: Int, itemCount: Int, crossSize: Float,
    leading: Float, between: Float, autoShare: Float, linePhysicalStart: Float
  ) {
    let line = flexLinesScratch[lineIdx]
    let freeMain = finalInnerMain - line.usedMain
    let (leading, between, autoShare) = computeMainSpacing(
      itemBase: itemBase, line: line, freeMain: freeMain, axis: axis
    )
    let linePhysicalStart = Self.linePhysicalCrossOrigin(
      lineCrossStart: crossCursor,
      lineCrossSize: line.crossSize,
      axis: axis,
      finalSize: finalSize
    )
    return (
      line.itemOffset, line.itemCount, line.crossSize,
      leading, between, autoShare, linePhysicalStart
    )
  }

  private func prepareFlexItemPlacement(
    idx: Int,
    lineIdx: Int,
    mainCursor: Float,
    autoShare: Float,
    between: Float,
    linePhysicalStart: Float,
    axis: borrowing FlexAxisContext,
    finalSize: SIMD2<Float>
  ) -> (slotIndex: Int, x: Float, y: Float, w: Float, h: Float, nextMainCursor: Float) {
    let item = flexItemsScratch[idx]
    let line = flexLinesScratch[lineIdx]
    let mStart = item.marginMainStart + (item.autoMainStart ? autoShare : 0)
    let mEnd = item.marginMainEnd + (item.autoMainEnd ? autoShare : 0)
    let itemW = axis.isRow ? item.targetMain : item.targetCross
    let itemH = axis.isRow ? item.targetCross : item.targetMain
    let (itemX, itemY) = Self.computePhysicalItemOrigin(
      mainPos: mainCursor + mStart,
      linePhysicalStart: linePhysicalStart,
      line: line,
      item: item,
      itemW: itemW,
      itemH: itemH,
      axis: axis,
      finalSize: finalSize
    )
    let nextCursor = mainCursor + mStart + item.targetMain + mEnd + between
    return (item.slotIndex, itemX, itemY, itemW, itemH, nextCursor)
  }

  private mutating func finishFlexItemPlacement(
    in arena: inout LayoutArena,
    idx: Int,
    slotIdx: Int,
    x: Float,
    y: Float,
    childResult: SolveResult,
    isRow: Bool,
    lineCount: Int,
    firstB: inout Float?,
    lastB: inout Float?,
    minY: inout Float,
    maxY: inout Float
  ) {
    let resolvedFirst: Float
    if childResult.firstBaseline != nil {
      resolvedFirst = childResult.rawFirstBaseline
      flexItemsScratch[idx].firstBaseline = resolvedFirst
    } else if flexItemsScratch[idx].firstBaseline.isFinite {
      resolvedFirst = flexItemsScratch[idx].firstBaseline
      arena.slots[slotIdx].rawFirstBaseline = resolvedFirst
    } else {
      resolvedFirst = .nan
    }
    let resolvedLast: Float
    if childResult.lastBaseline != nil {
      resolvedLast = childResult.rawLastBaseline
      flexItemsScratch[idx].lastBaseline = resolvedLast
    } else if flexItemsScratch[idx].lastBaseline.isFinite {
      resolvedLast = flexItemsScratch[idx].lastBaseline
      arena.slots[slotIdx].rawLastBaseline = resolvedLast
    } else {
      resolvedLast = .nan
    }
    if resolvedFirst.isFinite && !flexItemsScratch[idx].excludesBaseline {
      let candidate = y + resolvedFirst
      if candidate < minY {
        minY = candidate
        firstB = candidate
      }
    }
    if resolvedLast.isFinite && !flexItemsScratch[idx].excludesBaseline {
      let candidate = y + resolvedLast
      if candidate > maxY {
        maxY = candidate
        lastB = candidate
      }
    }

    let rect = LayoutRect(x: x, y: y, width: childResult.size.x, height: childResult.size.y)
    if !replayingExplanation {
      arena.slots[slotIdx].layout = rect
    }

    if arena.recordExplanations {
      let item = flexItemsScratch[idx]
      arena.resetParentExplanation(slotIdx, selfResult: childResult, rect: rect)
      arena.explanations[slotIdx].flexDelta = item.flexDelta
      arena.explanations[slotIdx].clampedByMinMax =
        arena.explanations[slotIdx].clampedByMinMax || item.clampedByMinMax
      arena.explanations[slotIdx].flags.insert(.flexItem)
      if isRow { arena.explanations[slotIdx].flags.insert(.flexRowItem) }
      if item.stretchedCross { arena.explanations[slotIdx].flags.insert(.stretchedCrossAxis) }
      if item.leafMeasured {
        arena.explanations[slotIdx].flags.insert(.leafMeasured)
        if !childResult.leafMeasured {
          arena.explanations[slotIdx].intrinsicWidth = item.intrinsicW
          arena.explanations[slotIdx].intrinsicHeight = item.intrinsicH
        }
      }
      if lineCount > 1 {
        arena.explanations[slotIdx].flags.insert(.wrappedFlexLine)
        arena.explanations[slotIdx].flexLineIndex = item.lineIndex
      }
    }
  }
}

extension LayoutSolver {
  internal func computeFlexProbeBaselines(
    lineBase: Int,
    lineCount: Int,
    itemBase: Int,
    axis: borrowing FlexAxisContext,
    finalSize: SIMD2<Float>,
    finalInnerMain: Float,
    crossLeading: Float,
    crossBetween: Float
  ) -> (first: Float?, last: Float?) {
    guard lineCount > 0 else { return (nil, nil) }
    var hasAnyBaseline = false
    for l in 0..<lineCount {
      let line = flexLinesScratch[lineBase + l]
      for i in 0..<line.itemCount {
        let item = flexItemsScratch[itemBase + line.itemOffset + i]
        if item.firstBaseline.isFinite || item.lastBaseline.isFinite {
          hasAnyBaseline = true
          break
        }
      }
      if hasAnyBaseline { break }
    }
    guard hasAnyBaseline else { return (nil, nil) }

    var firstB: Float? = nil
    var lastB: Float? = nil
    var minY: Float = Float.greatestFiniteMagnitude
    var maxY: Float = -Float.greatestFiniteMagnitude
    var crossCursor = crossLeading

    for l in 0..<lineCount {
      let line = flexLinesScratch[lineBase + l]
      let freeMain = finalInnerMain - line.usedMain
      let (leading, between, autoShare) = computeMainSpacing(
        itemBase: itemBase, line: line, freeMain: freeMain, axis: axis
      )
      var mainCursor = leading
      let linePhysicalStart = Self.linePhysicalCrossOrigin(
        lineCrossStart: crossCursor, lineCrossSize: line.crossSize,
        axis: axis, finalSize: finalSize
      )

      for i in 0..<line.itemCount {
        let item = flexItemsScratch[itemBase + line.itemOffset + i]
        let mStart = item.marginMainStart + (item.autoMainStart ? autoShare : 0)
        let mEnd = item.marginMainEnd + (item.autoMainEnd ? autoShare : 0)
        let itemW = axis.isRow ? item.targetMain : item.targetCross
        let itemH = axis.isRow ? item.targetCross : item.targetMain
        let (_, itemY) = Self.computePhysicalItemOrigin(
          mainPos: mainCursor + mStart, linePhysicalStart: linePhysicalStart,
          line: line, item: item, itemW: itemW, itemH: itemH,
          axis: axis, finalSize: finalSize
        )
        if item.firstBaseline.isFinite && !item.excludesBaseline {
          let candidateFirst = itemY + item.firstBaseline
          if candidateFirst < minY {
            minY = candidateFirst
            firstB = candidateFirst
          }
        }
        if item.lastBaseline.isFinite && !item.excludesBaseline {
          let candidateLast = itemY + item.lastBaseline
          if candidateLast > maxY {
            maxY = candidateLast
            lastB = candidateLast
          }
        }
        mainCursor += mStart + item.targetMain + mEnd + between
      }
      crossCursor += line.crossSize + crossBetween
    }
    return (firstB, lastB)
  }

  private func computeMainSpacing(
    itemBase: Int,
    line: FlexLine,
    freeMain: Float,
    axis: borrowing FlexAxisContext
  ) -> (leading: Float, between: Float, autoShare: Float) {
    var autoCount = 0
    for i in 0..<line.itemCount {
      let item = flexItemsScratch[itemBase + line.itemOffset + i]
      if item.autoMainStart { autoCount += 1 }
      if item.autoMainEnd { autoCount += 1 }
    }
    if autoCount > 0 && freeMain > 0 {
      return (0, axis.mainGap, freeMain / Float(autoCount))
    }
    let (leading, between) = Self.justifySpacing(
      mode: axis.justifyContent, freeMain: freeMain, baseGap: axis.mainGap, count: line.itemCount
    )
    return (leading, between, 0)
  }

  private static func linePhysicalCrossOrigin(
    lineCrossStart: Float,
    lineCrossSize: Float,
    axis: borrowing FlexAxisContext,
    finalSize: SIMD2<Float>
  ) -> Float {
    if axis.isRow {
      return axis.crossReversed
        ? ((finalSize.y - axis.insetBottom) - lineCrossStart - lineCrossSize)
        : (axis.insetTop + lineCrossStart)
    }
    return axis.crossReversed
      ? ((finalSize.x - axis.insetRight) - lineCrossStart - lineCrossSize)
      : (axis.insetLeft + lineCrossStart)
  }

  private static func computePhysicalItemOrigin(
    mainPos: Float,
    linePhysicalStart: Float,
    line: FlexLine,
    item: FlexItem,
    itemW: Float,
    itemH: Float,
    axis: borrowing FlexAxisContext,
    finalSize: SIMD2<Float>
  ) -> (Float, Float) {
    let crossOffset = Self.resolveItemCrossOffset(item: item, line: line, isRow: axis.isRow)
    let isRowBaseline =
      axis.isRow
      && !(item.autoCrossStart || item.autoCrossEnd)
      && (item.effectiveAlign == .firstBaseline || item.effectiveAlign == .lastBaseline)

    let physicalMain: Float
    if axis.isRow {
      physicalMain =
        axis.mainReversed
        ? ((finalSize.x - axis.insetRight) - mainPos - itemW)
        : (axis.insetLeft + mainPos)
    } else {
      physicalMain =
        axis.mainReversed
        ? ((finalSize.y - axis.insetBottom) - mainPos - itemH)
        : (axis.insetTop + mainPos)
    }

    let physicalCross: Float
    if axis.crossReversed && !isRowBaseline {
      physicalCross = linePhysicalStart + line.crossSize - crossOffset - item.targetCross
    } else {
      physicalCross = linePhysicalStart + crossOffset
    }
    return axis.isRow ? (physicalMain, physicalCross) : (physicalCross, physicalMain)
  }

  private static func resolveItemCrossOffset(
    item: FlexItem,
    line: FlexLine,
    isRow: Bool
  ) -> Float {
    if item.autoCrossStart && item.autoCrossEnd {
      return max(0, (line.crossSize - item.targetCross) * 0.5)
    }
    if item.autoCrossStart {
      return max(0, line.crossSize - item.targetCross - item.marginCrossEnd)
    }
    if item.autoCrossEnd {
      return item.marginCrossStart
    }
    if isRow && item.effectiveAlign == .firstBaseline {
      let b = item.firstBaseline.isFinite ? item.firstBaseline : item.targetCross
      return line.firstMaxAscent - b
    }
    if isRow && item.effectiveAlign == .lastBaseline {
      let b = item.lastBaseline.isFinite ? item.lastBaseline : item.targetCross
      return (line.crossSize - line.lastMaxDescent) - b
    }
    switch item.effectiveAlign {
    case .start, .stretch, .firstBaseline:
      return item.marginCrossStart
    case .center:
      return item.marginCrossStart
        + (line.crossSize - item.targetCross - item.marginCrossStart - item.marginCrossEnd) * 0.5
    case .end, .lastBaseline:
      return line.crossSize - item.targetCross - item.marginCrossEnd
    }
  }

  private static func justifySpacing(
    mode: JustifyContent,
    freeMain: Float,
    baseGap: Float,
    count: Int
  ) -> (Float, Float) {
    let positiveFree = max(0, freeMain)
    switch mode {
    case .start:
      return (0, baseGap)
    case .end:
      return (freeMain, baseGap)
    case .center:
      return (freeMain * 0.5, baseGap)
    case .spaceBetween:
      if count > 1 && positiveFree > 0 {
        return (0, baseGap + positiveFree / Float(count - 1))
      }
      return (0, baseGap)
    case .spaceAround:
      if count > 0 && positiveFree > 0 {
        let extra = positiveFree / Float(count)
        return (extra * 0.5, baseGap + extra)
      }
      return (freeMain * 0.5, baseGap)
    case .spaceEvenly:
      if count > 0 && positiveFree > 0 {
        let extra = positiveFree / Float(count + 1)
        return (extra, baseGap + extra)
      }
      return (freeMain * 0.5, baseGap)
    }
  }
}
