/// Flexbox cross-axis sizing, typographic baseline line alignment, cross-axis stretching, and
/// multi-line `alignContent` distribution.

extension LayoutSolver {
  internal mutating func resolveFlexLinesCrossSizes(
    in arena: inout LayoutArena,
    lineBase: Int,
    lineCount: Int,
    itemBase: Int,
    axis: borrowing FlexAxisContext,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    let parentW = axis.isRow ? axis.definiteInnerMain : axis.definiteInnerCross
    let parentH = axis.isRow ? axis.definiteInnerCross : axis.definiteInnerMain

    for l in 0..<lineCount {
      let line = flexLinesScratch[lineBase + l]
      var maxLineCross: Float = 0
      var firstMaxAscent: Float = 0
      var firstMaxDescent: Float = 0
      var lastMaxAscent: Float = 0
      var lastMaxDescent: Float = 0
      var hasFirstBaseline = false
      var hasLastBaseline = false

      for i in 0..<line.itemCount {
        let idx = itemBase + line.itemOffset + i
        let clampedCross = measureFlexItemCross(
          in: &arena,
          idx: idx,
          axis: axis,
          parentW: parentW,
          parentH: parentH,
          measureLeaf: measureLeaf,
          customContainer: customContainer
        )
        let item = flexItemsScratch[idx]
        let hasAutoCross = item.autoCrossStart || item.autoCrossEnd
        let physTop = axis.wrap == .wrapReverse ? item.marginCrossEnd : item.marginCrossStart
        let physBottom = axis.wrap == .wrapReverse ? item.marginCrossStart : item.marginCrossEnd
        if axis.isRow && !hasAutoCross && item.effectiveAlign == .firstBaseline {
          let b = item.firstBaseline.isFinite ? item.firstBaseline : clampedCross
          firstMaxAscent = max(firstMaxAscent, physTop + b)
          firstMaxDescent = max(firstMaxDescent, (clampedCross - b) + physBottom)
          hasFirstBaseline = true
        } else if axis.isRow && !hasAutoCross && item.effectiveAlign == .lastBaseline {
          let b = item.lastBaseline.isFinite ? item.lastBaseline : clampedCross
          lastMaxAscent = max(lastMaxAscent, physTop + b)
          lastMaxDescent = max(lastMaxDescent, (clampedCross - b) + physBottom)
          hasLastBaseline = true
        } else {
          maxLineCross = max(maxLineCross, clampedCross + item.marginCross)
        }
      }

      if hasFirstBaseline {
        maxLineCross = max(maxLineCross, firstMaxAscent + firstMaxDescent)
      }
      if hasLastBaseline {
        maxLineCross = max(maxLineCross, lastMaxAscent + lastMaxDescent)
      }

      let lineCross: Float
      if axis.wrap == .noWrap, lineCount == 1, let defCross = axis.definiteInnerCross {
        lineCross = defCross
      } else {
        lineCross = maxLineCross
      }
      flexLinesScratch[lineBase + l].crossSize = lineCross
      flexLinesScratch[lineBase + l].firstMaxAscent = firstMaxAscent
      flexLinesScratch[lineBase + l].firstMaxDescent = firstMaxDescent
      flexLinesScratch[lineBase + l].lastMaxAscent = lastMaxAscent
      flexLinesScratch[lineBase + l].lastMaxDescent = lastMaxDescent
      flexLinesScratch[lineBase + l].hasFirstBaselineItems = hasFirstBaseline
      flexLinesScratch[lineBase + l].hasLastBaselineItems = hasLastBaseline
      stretchFlexLineItems(in: &arena, lineBase: lineBase + l, itemBase: itemBase)
    }
  }

  private mutating func measureFlexItemCross(
    in arena: inout LayoutArena,
    idx: Int,
    axis: borrowing FlexAxisContext,
    parentW: Float?,
    parentH: Float?,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) -> Float {
    let item = flexItemsScratch[idx]
    let childStyle = arena.slots[item.slotIndex].style
    let minC: Float? = item.minCross.isNaN ? nil : item.minCross
    let maxC: Float? = item.maxCross.isNaN ? nil : item.maxCross
    let needsRowBaseline =
      axis.isRow
      && (item.effectiveAlign == .firstBaseline || item.effectiveAlign == .lastBaseline)

    let rawCross: Float
    let hasDefiniteStyleCross = !item.styleCross.isNaN
    if hasDefiniteStyleCross {
      rawCross = item.styleCross
    } else if let ratio = Self.validAspectRatio(childStyle) {
      rawCross = axis.isRow ? (item.targetMain / ratio) : (item.targetMain * ratio)
    } else {
      let probeAvailCross = axis.availInnerCross.subtracting(item.marginCross)
      let probeInput = SolveInput(
        knownWidth: axis.isRow ? item.targetMain : nil,
        knownHeight: axis.isRow ? nil : item.targetMain,
        availableWidth: axis.isRow ? .definite(item.targetMain) : probeAvailCross,
        availableHeight: axis.isRow ? probeAvailCross : .definite(item.targetMain),
        parentInnerWidth: parentW,
        parentInnerHeight: parentH,
        runMode: .computeSize,
        isRoot: false
      )
      let measured = solveNode(
        in: &arena,
        item.slotIndex, input: probeInput, measureLeaf: measureLeaf,
        customContainer: customContainer
      )
      rawCross = axis.isRow ? measured.size.y : measured.size.x
      flexItemsScratch[idx].firstBaseline = measured.rawFirstBaseline
      flexItemsScratch[idx].lastBaseline = measured.rawLastBaseline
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
    if needsRowBaseline
      && (hasDefiniteStyleCross || didClamp || flexItemsScratch[idx].firstBaseline.isNaN)
    {
      probeItemBaseline(
        in: &arena,
        idx: idx,
        knownW: axis.isRow ? item.targetMain : clampedCross,
        knownH: axis.isRow ? clampedCross : item.targetMain,
        parentW: parentW,
        parentH: parentH,
        measureLeaf: measureLeaf,
        customContainer: customContainer
      )
    }
    return clampedCross
  }

  private mutating func probeItemBaseline(
    in arena: inout LayoutArena,
    idx: Int,
    knownW: Float,
    knownH: Float,
    parentW: Float?,
    parentH: Float?,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    let slotIdx = flexItemsScratch[idx].slotIndex
    let style = arena.slots[slotIdx].style
    let isLeaf =
      arena.slots[slotIdx].childCount == 0 && style.display != .grid
      && style.display != .custom
    if isLeaf {
      let pad = LayoutSanitize.finiteEdgesNonNegative(style.padding)
      let border = LayoutSanitize.finiteEdgesNonNegative(style.border)
      let insetH = pad.horizontal + border.horizontal
      let insetV = pad.vertical + border.vertical
      let insetTop = pad.top + border.top
      stats.leafMeasurements += 1
      let measured = measureLeaf(
        LayoutNodeID(rawValue: UInt32(slotIdx)),
        .definite(max(0, knownW - insetH)),
        .definite(max(0, knownH - insetV))
      )
      if let fb = measured.firstBaseline, fb.isFinite {
        flexItemsScratch[idx].firstBaseline = insetTop + fb
      }
      if let lb = measured.lastBaseline ?? measured.firstBaseline, lb.isFinite {
        flexItemsScratch[idx].lastBaseline = insetTop + lb
      }
      return
    }
    let probeInput = SolveInput(
      knownWidth: knownW,
      knownHeight: knownH,
      availableWidth: .definite(knownW),
      availableHeight: .definite(knownH),
      parentInnerWidth: parentW,
      parentInnerHeight: parentH,
      runMode: .computeSize,
      isRoot: false
    )
    let measured = solveNode(
      in: &arena,
      slotIdx, input: probeInput, measureLeaf: measureLeaf, customContainer: customContainer
    )
    flexItemsScratch[idx].firstBaseline = measured.rawFirstBaseline
    flexItemsScratch[idx].lastBaseline = measured.rawLastBaseline
  }

  internal mutating func stretchFlexLineItems(
    in arena: inout LayoutArena, lineBase: Int, itemBase: Int
  ) {
    let line = flexLinesScratch[lineBase]
    for i in 0..<line.itemCount {
      let idx = itemBase + line.itemOffset + i
      let item = flexItemsScratch[idx]
      let childStyle = arena.slots[item.slotIndex].style
      let hasAutoCross = item.autoCrossStart || item.autoCrossEnd
      let blockedByAspectRatio =
        Self.validAspectRatio(childStyle) != nil && (!item.styleMain.isNaN || item.targetMain > 0)
      if item.effectiveAlign == .stretch
        && !hasAutoCross
        && item.styleCross.isNaN
        && !blockedByAspectRatio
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

  /// Finalizes line cross sizes and returns `(leadingCross, betweenCross)` for `alignContent`.
  internal mutating func finalizeFlexLineCrossSizes(
    in arena: inout LayoutArena,
    lineBase: Int,
    lineCount: Int,
    itemBase: Int,
    axis: FlexAxisContext,
    finalInnerCross: Float
  ) -> (Float, Float) {
    guard lineCount > 0 else {
      return (0, axis.crossGap)
    }
    if axis.wrap == .noWrap && lineCount == 1 {
      if abs(flexLinesScratch[lineBase].crossSize - finalInnerCross) > 1e-4 {
        flexLinesScratch[lineBase].crossSize = finalInnerCross
        stretchFlexLineItems(in: &arena, lineBase: lineBase, itemBase: itemBase)
      }
      return (0, axis.crossGap)
    }

    var totalLinesCross = axis.crossGap * Float(max(0, lineCount - 1))
    for l in 0..<lineCount {
      totalLinesCross += flexLinesScratch[lineBase + l].crossSize
    }
    let freeCross = finalInnerCross - totalLinesCross
    if axis.alignContent == .stretch && freeCross > 1e-4 {
      let extraPerLine = freeCross / Float(lineCount)
      for l in 0..<lineCount {
        flexLinesScratch[lineBase + l].crossSize += extraPerLine
        stretchFlexLineItems(in: &arena, lineBase: lineBase + l, itemBase: itemBase)
      }
      return (0, axis.crossGap)
    }
    return Self.alignContentSpacing(
      mode: axis.alignContent,
      freeCross: freeCross,
      baseGap: axis.crossGap,
      count: lineCount
    )
  }

  private static func alignContentSpacing(
    mode: AlignContent,
    freeCross: Float,
    baseGap: Float,
    count: Int
  ) -> (Float, Float) {
    let positiveFree = max(0, freeCross)
    switch mode {
    case .start, .stretch:
      return (0, baseGap)
    case .end:
      return (freeCross, baseGap)
    case .center:
      return (freeCross * 0.5, baseGap)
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
      return (freeCross * 0.5, baseGap)
    case .spaceEvenly:
      if count > 0 && positiveFree > 0 {
        let extra = positiveFree / Float(count + 1)
        return (extra, baseGap + extra)
      }
      return (freeCross * 0.5, baseGap)
    }
  }
}
