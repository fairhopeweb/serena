/// Flexbox CSS §9.7 main-axis freeze distribution and line available-space resolution.

extension LayoutSolver {
  internal mutating func resolveFlexLinesMainSizes(
    in arena: inout LayoutArena,
    lineBase: Int,
    lineCount: Int,
    itemBase: Int,
    axis: borrowing FlexAxisContext,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    for l in 0..<lineCount {
      let line = flexLinesScratch[lineBase + l]
      let itemStart = itemBase + line.itemOffset
      let gaps = axis.mainGap * Float(max(0, line.itemCount - 1))
      var sumHypothetical = gaps
      for i in 0..<line.itemCount {
        let item = flexItemsScratch[itemStart + i]
        sumHypothetical += item.hypotheticalMain + item.marginMain
      }

      let lineAvailMain = Self.computeLineAvailableMain(
        axis: axis,
        lineCount: lineCount,
        sumHypothetical: sumHypothetical
      )

      if lineHasDistinctPriorities(itemStart: itemStart, count: line.itemCount) {
        resolvePriorityFlexLine(
          in: &arena,
          itemStart: itemStart,
          count: line.itemCount,
          availableMain: lineAvailMain,
          gaps: gaps,
          axis: axis,
          measureLeaf: measureLeaf,
          customContainer: customContainer
        )
      } else {
        if sumHypothetical > lineAvailMain + 1e-4 {
          applyAutoMinSizesForShrinkingLine(
            in: &arena,
            itemStart: itemStart,
            count: line.itemCount,
            axis: axis,
            measureLeaf: measureLeaf,
            customContainer: customContainer
          )
        }
        resolveSingleFlexLine(
          itemStart: itemStart,
          count: line.itemCount,
          availableMain: lineAvailMain,
          gaps: gaps,
          sumHypothetical: sumHypothetical
        )
      }

      var usedMain = gaps
      for i in 0..<line.itemCount {
        let item = flexItemsScratch[itemStart + i]
        usedMain += item.targetMain + item.marginMain
      }
      flexLinesScratch[lineBase + l].usedMain = usedMain
    }
  }

  private static func computeLineAvailableMain(
    axis: borrowing FlexAxisContext,
    lineCount: Int,
    sumHypothetical: Float
  ) -> Float {
    if let defMain = axis.definiteInnerMain {
      return defMain
    }
    if axis.availInnerMain.isMinContent {
      return ResolvedBox.clampAxis(
        0, minVal: axis.minInnerMain, maxVal: axis.maxInnerMain
      ).0
    }
    if lineCount > 1, let availMain = axis.availInnerMain.definiteValue {
      return availMain
    }
    if let availMain = axis.availInnerMain.definiteValue, sumHypothetical > availMain {
      return ResolvedBox.clampAxis(
        availMain, minVal: axis.minInnerMain, maxVal: axis.maxInnerMain
      ).0
    }
    return ResolvedBox.clampAxis(
      sumHypothetical, minVal: axis.minInnerMain, maxVal: axis.maxInnerMain
    ).0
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
      if !inflexible { unfrozenCount += 1 }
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
      if stepFrozen <= 0 { break }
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
      guard !flexItemsScratch[idx].frozen else { continue }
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
      guard !flexItemsScratch[idx].frozen else { continue }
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
}
