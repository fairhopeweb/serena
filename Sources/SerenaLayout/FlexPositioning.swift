/// Flexbox main-axis freeze distribution, cross-axis sizing, and final line positioning.

extension LayoutStore {
  internal mutating func resolveFlexLinesMainSizes(
    lineBase: Int,
    lineCount: Int,
    itemBase: Int,
    axis: FlexAxisContext
  ) {
    for l in 0..<lineCount {
      let line = flexLinesScratch[lineBase + l]
      let gaps = axis.mainGap * Float(max(0, line.itemCount - 1))
      var sumHypothetical = gaps
      for i in 0..<line.itemCount {
        let item = flexItemsScratch[itemBase + line.itemOffset + i]
        sumHypothetical += item.hypotheticalMain + item.marginMain
      }

      let lineAvailMain: Float
      if let defMain = axis.definiteInnerMain {
        lineAvailMain = defMain
      } else if lineCount > 1, let availMain = axis.availInnerMain {
        lineAvailMain = availMain
      } else if let availMain = axis.availInnerMain, sumHypothetical > availMain {
        let (clampedAvail, _) = ResolvedBox.clampAxis(
          availMain,
          minVal: axis.minInnerMain,
          maxVal: axis.maxInnerMain
        )
        lineAvailMain = clampedAvail
      } else {
        let (clampedSum, _) = ResolvedBox.clampAxis(
          sumHypothetical,
          minVal: axis.minInnerMain,
          maxVal: axis.maxInnerMain
        )
        lineAvailMain = clampedSum
      }

      resolveSingleFlexLine(
        itemStart: itemBase + line.itemOffset,
        count: line.itemCount,
        availableMain: lineAvailMain,
        gaps: gaps,
        sumHypothetical: sumHypothetical
      )

      var usedMain = gaps
      for i in 0..<line.itemCount {
        let item = flexItemsScratch[itemBase + line.itemOffset + i]
        usedMain += item.targetMain + item.marginMain
      }
      flexLinesScratch[lineBase + l].usedMain = usedMain
    }
  }

  private mutating func resolveSingleFlexLine(
    itemStart: Int,
    count: Int,
    availableMain: Float,
    gaps: Float,
    sumHypothetical: Float
  ) {
    let isGrowing = sumHypothetical < availableMain
    let exactFit = abs(availableMain - sumHypothetical) < 1e-4

    var unfrozenCount = 0
    for i in 0..<count {
      let idx = itemStart + i
      let item = flexItemsScratch[idx]
      let inflexible =
        exactFit
        || (isGrowing && item.flexGrow <= 0)
        || (!isGrowing && item.flexShrink <= 0)
        || (isGrowing && item.flexBaseSize > item.hypotheticalMain)
        || (!isGrowing && item.flexBaseSize < item.hypotheticalMain)
      flexItemsScratch[idx].frozen = inflexible
      flexItemsScratch[idx].targetMain = item.hypotheticalMain
      if !inflexible {
        unfrozenCount += 1
      }
    }

    var initialFreeSpace = availableMain - gaps
    for i in 0..<count {
      let item = flexItemsScratch[itemStart + i]
      let basis = item.frozen ? item.targetMain : item.flexBaseSize
      initialFreeSpace -= (basis + item.marginMain)
    }

    var iterations = 0
    while unfrozenCount > 0 && iterations <= count {
      iterations += 1
      let stepFrozen = runFlexFreezeStep(
        itemStart: itemStart,
        count: count,
        availableMain: availableMain,
        gaps: gaps,
        initialFreeSpace: initialFreeSpace,
        isGrowing: isGrowing
      )
      if stepFrozen <= 0 {
        break
      }
      unfrozenCount -= stepFrozen
    }

    for i in 0..<count {
      let idx = itemStart + i
      let item = flexItemsScratch[idx]
      flexItemsScratch[idx].flexDelta = item.targetMain - item.hypotheticalMain
    }
  }

  private mutating func runFlexFreezeStep(
    itemStart: Int,
    count: Int,
    availableMain: Float,
    gaps: Float,
    initialFreeSpace: Float,
    isGrowing: Bool
  ) -> Int {
    var remainingFree = availableMain - gaps
    var sumFlex: Float = 0
    var sumScaledShrink: Float = 0

    for i in 0..<count {
      let item = flexItemsScratch[itemStart + i]
      if item.frozen {
        remainingFree -= (item.targetMain + item.marginMain)
      } else {
        remainingFree -= (item.flexBaseSize + item.marginMain)
        sumFlex += isGrowing ? item.flexGrow : item.flexShrink
        sumScaledShrink += item.flexShrink * item.flexBaseSize
      }
    }

    if sumFlex < 1.0 && sumFlex > 0 {
      let scaledInitial = initialFreeSpace * sumFlex
      if abs(scaledInitial) < abs(remainingFree) {
        remainingFree = scaledInitial
      }
    }

    var totalViolation: Float = 0
    for i in 0..<count {
      let idx = itemStart + i
      guard !flexItemsScratch[idx].frozen else {
        continue
      }
      let item = flexItemsScratch[idx]
      var rawTarget = item.flexBaseSize
      if isGrowing && remainingFree > 0 && sumFlex > 0 {
        rawTarget += remainingFree * (item.flexGrow / sumFlex)
      } else if !isGrowing && remainingFree < 0 && sumScaledShrink > 0 {
        rawTarget += remainingFree * ((item.flexShrink * item.flexBaseSize) / sumScaledShrink)
      }
      let minM: Float? = item.minMain.isNaN ? nil : item.minMain
      let maxM: Float? = item.maxMain.isNaN ? nil : item.maxMain
      let (clamped, _) = ResolvedBox.clampAxis(rawTarget, minVal: minM, maxVal: maxM)
      let violation = clamped - rawTarget
      flexItemsScratch[idx].targetMain = clamped
      flexItemsScratch[idx].lastViolation = violation
      totalViolation += violation
    }

    if abs(totalViolation) < 1e-4 {
      for i in 0..<count where !flexItemsScratch[itemStart + i].frozen {
        flexItemsScratch[itemStart + i].frozen = true
      }
      return 0
    }

    var newlyFrozen = 0
    for i in 0..<count {
      let idx = itemStart + i
      guard !flexItemsScratch[idx].frozen else {
        continue
      }
      let item = flexItemsScratch[idx]
      let hitMin = totalViolation > 0 && item.lastViolation > 1e-4
      let hitMax = totalViolation < 0 && item.lastViolation < -1e-4
      if hitMin || hitMax {
        flexItemsScratch[idx].frozen = true
        if hitMax || !item.minMain.isNaN {
          flexItemsScratch[idx].clampedByMinMax = true
        }
        newlyFrozen += 1
      }
    }
    if newlyFrozen == 0 {
      for i in 0..<count where !flexItemsScratch[itemStart + i].frozen {
        flexItemsScratch[itemStart + i].frozen = true
      }
    }
    return newlyFrozen
  }

  internal mutating func resolveFlexLinesCrossSizes(
    lineBase: Int,
    lineCount: Int,
    itemBase: Int,
    axis: FlexAxisContext,
    measureLeaf: LeafMeasure
  ) {
    let parentW = axis.isRow ? axis.definiteInnerMain : axis.definiteInnerCross
    let parentH = axis.isRow ? axis.definiteInnerCross : axis.definiteInnerMain

    for l in 0..<lineCount {
      let line = flexLinesScratch[lineBase + l]
      var maxLineCross: Float = 0

      for i in 0..<line.itemCount {
        let idx = itemBase + line.itemOffset + i
        let item = flexItemsScratch[idx]
        let childStyle = slots[item.slotIndex].style
        let minC: Float? = item.minCross.isNaN ? nil : item.minCross
        let maxC: Float? = item.maxCross.isNaN ? nil : item.maxCross

        let rawCross: Float
        if !item.styleCross.isNaN {
          rawCross = item.styleCross
        } else if let ratio = Self.validAspectRatio(childStyle) {
          rawCross = axis.isRow ? (item.targetMain / ratio) : (item.targetMain * ratio)
        } else {
          let probeAvailCross = axis.availInnerCross.map { max(0, $0 - item.marginCross) }
          let probeInput = SolveInput(
            knownWidth: axis.isRow ? item.targetMain : nil,
            knownHeight: axis.isRow ? nil : item.targetMain,
            availableWidth: axis.isRow ? item.targetMain : probeAvailCross,
            availableHeight: axis.isRow ? probeAvailCross : item.targetMain,
            parentInnerWidth: parentW,
            parentInnerHeight: parentH,
            runMode: .computeSize,
            isRoot: false
          )
          let measured = solveNode(item.slotIndex, input: probeInput, measureLeaf: measureLeaf)
          rawCross = axis.isRow ? measured.size.y : measured.size.x
          if measured.leafMeasured {
            flexItemsScratch[idx].leafMeasured = true
            flexItemsScratch[idx].intrinsicW = measured.intrinsicSize.x
            flexItemsScratch[idx].intrinsicH = measured.intrinsicSize.y
          }
        }

        let (clampedCross, didClamp) = ResolvedBox.clampAxis(rawCross, minVal: minC, maxVal: maxC)
        flexItemsScratch[idx].hypotheticalCross = clampedCross
        flexItemsScratch[idx].targetCross = clampedCross
        if didClamp {
          flexItemsScratch[idx].clampedByMinMax = true
        }
        maxLineCross = max(maxLineCross, clampedCross + item.marginCross)
      }

      let lineCross =
        (axis.wrap == .noWrap && lineCount == 1 && axis.definiteInnerCross != nil)
        ? (axis.definiteInnerCross ?? maxLineCross)
        : maxLineCross
      flexLinesScratch[lineBase + l].crossSize = lineCross
      stretchFlexLineItems(lineBase: lineBase + l, itemBase: itemBase)
    }
  }

  internal mutating func stretchFlexLineItems(lineBase: Int, itemBase: Int) {
    let line = flexLinesScratch[lineBase]
    for i in 0..<line.itemCount {
      let idx = itemBase + line.itemOffset + i
      let item = flexItemsScratch[idx]
      let childStyle = slots[item.slotIndex].style
      if item.effectiveAlign == .stretch
        && item.styleCross.isNaN
        && Self.validAspectRatio(childStyle) == nil
      {
        let minC: Float? = item.minCross.isNaN ? nil : item.minCross
        let maxC: Float? = item.maxCross.isNaN ? nil : item.maxCross
        let (stretched, didClamp) = ResolvedBox.clampAxis(
          max(0, line.crossSize - item.marginCross),
          minVal: minC,
          maxVal: maxC
        )
        flexItemsScratch[idx].targetCross = stretched
        flexItemsScratch[idx].stretchedCross = true
        if didClamp {
          flexItemsScratch[idx].clampedByMinMax = true
        }
      }
    }
  }

  internal mutating func positionFlexLines(
    lineBase: Int,
    lineCount: Int,
    itemBase: Int,
    axis: FlexAxisContext,
    finalInnerMain: Float,
    finalInnerW: Float,
    finalInnerH: Float,
    measureLeaf: LeafMeasure
  ) {
    let parentDefW = axis.isRow ? axis.definiteInnerMain : axis.definiteInnerCross
    let parentDefH = axis.isRow ? axis.definiteInnerCross : axis.definiteInnerMain
    var crossCursor = axis.insetCrossStart

    for l in 0..<lineCount {
      let line = flexLinesScratch[lineBase + l]
      let freeMain = finalInnerMain - line.usedMain
      let (leading, between) = Self.justifySpacing(
        mode: axis.justifyContent,
        freeMain: freeMain,
        baseGap: axis.mainGap,
        count: line.itemCount
      )
      var mainCursor = axis.insetMainStart + leading

      for i in 0..<line.itemCount {
        let item = flexItemsScratch[itemBase + line.itemOffset + i]
        let crossOffset = Self.alignOffset(
          mode: item.effectiveAlign,
          lineCross: line.crossSize,
          itemCross: item.targetCross,
          marginStart: item.marginCrossStart,
          marginEnd: item.marginCrossEnd
        )

        let mainPos = mainCursor + item.marginMainStart
        let crossPos = crossCursor + crossOffset
        let itemX = axis.isRow ? mainPos : crossPos
        let itemY = axis.isRow ? crossPos : mainPos
        let itemW = axis.isRow ? item.targetMain : item.targetCross
        let itemH = axis.isRow ? item.targetCross : item.targetMain

        let childInput = SolveInput(
          knownWidth: itemW,
          knownHeight: itemH,
          availableWidth: finalInnerW,
          availableHeight: finalInnerH,
          parentInnerWidth: parentDefW,
          parentInnerHeight: parentDefH,
          runMode: .performLayout,
          isRoot: false
        )
        let childResult = solveNode(item.slotIndex, input: childInput, measureLeaf: measureLeaf)
        let rect = LayoutRect(
          x: itemX,
          y: itemY,
          width: childResult.size.x,
          height: childResult.size.y
        )
        slots[item.slotIndex].layout = rect

        resetParentExplanation(item.slotIndex, selfResult: childResult, rect: rect)
        explanations[item.slotIndex].flexDelta = item.flexDelta
        explanations[item.slotIndex].clampedByMinMax =
          explanations[item.slotIndex].clampedByMinMax || item.clampedByMinMax
        explanations[item.slotIndex].flags.insert(.flexItem)
        if axis.isRow {
          explanations[item.slotIndex].flags.insert(.flexRowItem)
        }
        if item.stretchedCross {
          explanations[item.slotIndex].flags.insert(.stretchedCrossAxis)
        }
        if item.leafMeasured {
          explanations[item.slotIndex].flags.insert(.leafMeasured)
          if !childResult.leafMeasured {
            explanations[item.slotIndex].intrinsicWidth = item.intrinsicW
            explanations[item.slotIndex].intrinsicHeight = item.intrinsicH
          }
        }
        if lineCount > 1 {
          explanations[item.slotIndex].flags.insert(.wrappedFlexLine)
          explanations[item.slotIndex].flexLineIndex = item.lineIndex
        }

        mainCursor += item.marginMainStart + item.targetMain + item.marginMainEnd + between
      }
      crossCursor += line.crossSize + axis.crossGap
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

  private static func alignOffset(
    mode: AlignItems,
    lineCross: Float,
    itemCross: Float,
    marginStart: Float,
    marginEnd: Float
  ) -> Float {
    switch mode {
    case .start, .stretch:
      return marginStart
    case .center:
      return marginStart + (lineCross - itemCross - marginStart - marginEnd) * 0.5
    case .end:
      return lineCross - itemCross - marginEnd
    }
  }
}
