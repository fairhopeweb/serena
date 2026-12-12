/// CSS Grid row track sizing, per-row baseline accumulation, and intrinsic item measurement.

extension LayoutSolver {
  internal mutating func resolveGridRows(
    in arena: inout LayoutArena,
    itemBase: Int,
    itemCount: Int,
    metrics: GridMetrics,
    targetH: Float?,
    box: borrowing ResolvedBox,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      guard item.rowSpan == 1 else { continue }
      let tIdx = metrics.rowBase + item.rowStart
      let track = gridTracksScratch[tIdx].track
      let cs = arena.slots[item.slotIndex].style
      let align = cs.alignSelf ?? metrics.alignItems
      let wantsBaseline = align == .firstBaseline || align == .lastBaseline
      guard Self.trackNeedsRowMeasurement(track) || wantsBaseline else { continue }

      let measured = measureGridItemHeight(
        in: &arena,
        itemIndex: itemBase + i, cellW: item.resolvedCellW, metrics: metrics,
        wantsBaseline: wantsBaseline, isAutoRow: Self.isUnboundedAutoRow(track),
        box: box, measureLeaf: measureLeaf, customContainer: customContainer
      )
      applySingleRowTrackContribution(
        trackIndex: tIdx,
        outerH: measured.outerH,
        itemH: measured.itemH,
        firstB: measured.firstB,
        lastB: measured.lastB,
        mTop: measured.mTop,
        mBottom: measured.mBottom,
        align: align,
        hasAutoVerticalMargin: cs.autoMargins.contains(.top) || cs.autoMargins.contains(.bottom)
      )
    }

    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      guard item.rowSpan > 1 else { continue }
      distributeSpanningRowContribution(
        in: &arena,
        itemIndex: itemBase + i, metrics: metrics, box: box,
        measureLeaf: measureLeaf, customContainer: customContainer
      )
    }

    maximizeNonFrTracks(
      trackBase: metrics.rowBase,
      trackCount: metrics.rowCount,
      gap: metrics.rowGap,
      availableSpace: targetH,
      forceMinMode: box.availInnerH.isMinContent
    )
    distributeFrTracks(
      in: &arena,
      trackBase: metrics.rowBase,
      trackCount: metrics.rowCount,
      gap: metrics.rowGap,
      availableSpace: targetH,
      isColumn: false,
      metrics: metrics,
      itemBase: itemBase,
      itemCount: itemCount,
      box: box,
      measureLeaf: measureLeaf,
      customContainer: customContainer
    )
  }

  private mutating func distributeSpanningRowContribution(
    in arena: inout LayoutArena,
    itemIndex: Int,
    metrics: GridMetrics,
    box: borrowing ResolvedBox,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    let item = gridItemsScratch[itemIndex]
    var intrinsicCount = 0
    var frWeightSum: Float = 0
    for r in item.rowStart..<(item.rowStart + item.rowSpan) {
      let track = gridTracksScratch[metrics.rowBase + r].track
      if Self.trackHasIntrinsicMin(track) { intrinsicCount += 1 }
      if let w = Self.trackFrWeight(track) { frWeightSum += w }
    }
    guard intrinsicCount > 0 || frWeightSum > 0 else { return }

    let measured = measureGridItemHeight(
      in: &arena,
      itemIndex: itemIndex, cellW: item.resolvedCellW, metrics: metrics,
      wantsBaseline: false, isAutoRow: true,
      box: box, measureLeaf: measureLeaf, customContainer: customContainer
    )
    let currentH = spannedBaseSize(
      trackBase: metrics.rowBase, start: item.rowStart, span: item.rowSpan, gap: metrics.rowGap
    )
    guard measured.outerH > currentH + 1e-4 else { return }
    let deficit = measured.outerH - currentH

    if intrinsicCount > 0 {
      let share = deficit / Float(intrinsicCount)
      for r in item.rowStart..<(item.rowStart + item.rowSpan) {
        let idx = metrics.rowBase + r
        if Self.trackHasIntrinsicMin(gridTracksScratch[idx].track) {
          var nextBase = gridTracksScratch[idx].baseSize + share
          if case .fitContent(let cap) = gridTracksScratch[idx].track {
            nextBase = min(nextBase, LayoutSanitize.finiteNonNegative(cap))
          }
          gridTracksScratch[idx].baseSize = nextBase
          gridTracksScratch[idx].growthLimit = max(gridTracksScratch[idx].growthLimit, nextBase)
        }
      }
    } else if frWeightSum > 0 {
      for r in item.rowStart..<(item.rowStart + item.rowSpan) {
        let idx = metrics.rowBase + r
        if let w = Self.trackFrWeight(gridTracksScratch[idx].track) {
          gridTracksScratch[idx].baseSize += deficit * (w / frWeightSum)
        }
      }
    }
  }

  private mutating func applySingleRowTrackContribution(
    trackIndex: Int,
    outerH: Float,
    itemH: Float,
    firstB: Float,
    lastB: Float,
    mTop: Float,
    mBottom: Float,
    align: AlignItems,
    hasAutoVerticalMargin: Bool
  ) {
    let track = gridTracksScratch[trackIndex].track
    let requiredH = accumulateRowBaseline(
      trackIndex: trackIndex, outerH: outerH, itemH: itemH,
      firstB: firstB, lastB: lastB, mTop: mTop, mBottom: mBottom,
      align: align, hasAutoVerticalMargin: hasAutoVerticalMargin
    )

    switch track {
    case .points:
      break
    case .percent:
      if gridTracksScratch[trackIndex].growthLimit.isInfinite {
        gridTracksScratch[trackIndex].baseSize = max(
          gridTracksScratch[trackIndex].baseSize, requiredH)
      }
    case .fitContent(let cap):
      let safeCap = LayoutSanitize.finiteNonNegative(cap)
      let clamped = min(safeCap, requiredH)
      gridTracksScratch[trackIndex].baseSize = max(
        gridTracksScratch[trackIndex].baseSize, clamped)
      gridTracksScratch[trackIndex].growthLimit = max(
        gridTracksScratch[trackIndex].growthLimit, clamped)
    case .minmax(let minT, let maxT):
      if case .points = minT {
      } else if case .percent = minT {
      } else {
        gridTracksScratch[trackIndex].baseSize = max(
          gridTracksScratch[trackIndex].baseSize, requiredH)
      }
      switch maxT {
      case .auto, .maxContent, .minContent:
        let lim = gridTracksScratch[trackIndex].growthLimit
        let updated = lim.isFinite ? max(lim, requiredH) : requiredH
        gridTracksScratch[trackIndex].growthLimit = max(
          gridTracksScratch[trackIndex].baseSize, updated)
      case .fitContent(let cap):
        let safeCap = LayoutSanitize.finiteNonNegative(cap)
        let candidate = max(gridTracksScratch[trackIndex].baseSize, min(safeCap, requiredH))
        gridTracksScratch[trackIndex].growthLimit = max(
          gridTracksScratch[trackIndex].growthLimit, candidate)
      case .points, .percent, .fr:
        gridTracksScratch[trackIndex].growthLimit = max(
          gridTracksScratch[trackIndex].growthLimit, gridTracksScratch[trackIndex].baseSize)
      }
    case .auto, .minContent, .maxContent, .fr:
      gridTracksScratch[trackIndex].baseSize = max(
        gridTracksScratch[trackIndex].baseSize, requiredH)
    }
  }

  private mutating func accumulateRowBaseline(
    trackIndex: Int,
    outerH: Float,
    itemH: Float,
    firstB: Float,
    lastB: Float,
    mTop: Float,
    mBottom: Float,
    align: AlignItems,
    hasAutoVerticalMargin: Bool
  ) -> Float {
    guard !hasAutoVerticalMargin else { return outerH }
    if align == .firstBaseline {
      let b = firstB.isFinite ? firstB : itemH
      gridTracksScratch[trackIndex].firstMaxAscent = max(
        gridTracksScratch[trackIndex].firstMaxAscent, mTop + b
      )
      gridTracksScratch[trackIndex].firstMaxDescent = max(
        gridTracksScratch[trackIndex].firstMaxDescent, (itemH - b) + mBottom
      )
      gridTracksScratch[trackIndex].hasFirstBaseline = true
      return max(
        outerH,
        gridTracksScratch[trackIndex].firstMaxAscent
          + gridTracksScratch[trackIndex].firstMaxDescent
      )
    }
    if align == .lastBaseline {
      let b = lastB.isFinite ? lastB : itemH
      gridTracksScratch[trackIndex].lastMaxAscent = max(
        gridTracksScratch[trackIndex].lastMaxAscent, mTop + b
      )
      gridTracksScratch[trackIndex].lastMaxDescent = max(
        gridTracksScratch[trackIndex].lastMaxDescent, (itemH - b) + mBottom
      )
      gridTracksScratch[trackIndex].hasLastBaseline = true
      return max(
        outerH,
        gridTracksScratch[trackIndex].lastMaxAscent
          + gridTracksScratch[trackIndex].lastMaxDescent
      )
    }
    return outerH
  }
}

extension LayoutSolver {
  private static func isUnboundedAutoRow(_ track: GridTrack) -> Bool {
    switch track {
    case .auto, .minContent, .maxContent, .fitContent:
      return true
    case .minmax(_, .auto), .minmax(_, .maxContent), .minmax(_, .minContent),
      .minmax(_, .fitContent):
      return true
    default:
      return false
    }
  }

  internal mutating func measureGridItemWidth(
    in arena: inout LayoutArena,
    itemIndex: Int,
    availMode: AvailableSpace,
    box: borrowing ResolvedBox,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) -> Float {
    let childIdx = gridItemsScratch[itemIndex].slotIndex
    let cs = arena.slots[childIdx].style
    let pm = LayoutSanitize.physicalMargins(cs.margin, auto: cs.autoMargins, isRTL: false)
    let mH = pm.left + pm.right
    // Use `.maxContent` height for intrinsic `.minContent` column probes (or when container
    // height is indefinite) so `measureCaches` hit across computeSize and performLayout passes.
    let hasDefH = box.definiteH != nil
    let probeAvailH: AvailableSpace =
      (availMode.isMinContent || !hasDefH) ? .maxContent : box.availInnerH
    let input = SolveInput(
      knownWidth: nil,
      knownHeight: nil,
      availableWidth: availMode,
      availableHeight: probeAvailH,
      parentInnerWidth: box.availInnerW.definiteValue,
      parentInnerHeight: box.availInnerH.definiteValue,
      runMode: .computeSize,
      isRoot: false
    )
    let result = solveNode(
      in: &arena,
      childIdx, input: input, measureLeaf: measureLeaf, customContainer: customContainer
    )
    if result.leafMeasured {
      gridItemsScratch[itemIndex].leafMeasured = true
      gridItemsScratch[itemIndex].intrinsicW = result.intrinsicSize.x
      gridItemsScratch[itemIndex].intrinsicH = result.intrinsicSize.y
    }
    return result.size.x + mH
  }

  internal mutating func measureGridItemHeight(
    in arena: inout LayoutArena,
    itemIndex: Int,
    cellW: Float,
    metrics: GridMetrics,
    wantsBaseline: Bool = false,
    isAutoRow: Bool = false,
    box: borrowing ResolvedBox,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) -> (outerH: Float, itemH: Float, firstB: Float, lastB: Float, mTop: Float, mBottom: Float) {
    let childIdx = gridItemsScratch[itemIndex].slotIndex
    let cs = arena.slots[childIdx].style
    let pm = LayoutSanitize.physicalMargins(cs.margin, auto: cs.autoMargins, isRTL: metrics.isRTL)
    let mH = pm.left + pm.right
    let mV = pm.top + pm.bottom
    let availW = max(0, cellW - mH)
    let justify = cs.justifySelf ?? metrics.justifyItems
    let styleW = cs.width.resolve(against: cellW)
    let styleH = cs.height.resolve(against: box.availInnerH.definiteValue)
    let hasAspectRatio = Self.validAspectRatio(cs) != nil

    let knownW: Float?
    if let styleW {
      knownW =
        ResolvedBox.clampAxis(
          styleW,
          minVal: cs.minWidth.resolve(against: cellW),
          maxVal: cs.maxWidth.resolve(against: cellW)
        ).0
    } else if justify == .stretch && !pm.autoLeft && !pm.autoRight
      && !(hasAspectRatio && styleH != nil)
    {
      knownW =
        ResolvedBox.clampAxis(
          availW,
          minVal: cs.minWidth.resolve(against: cellW),
          maxVal: cs.maxWidth.resolve(against: cellW)
        ).0
    } else {
      knownW = nil
    }

    let probeAvailH: AvailableSpace = isAutoRow ? .maxContent : box.availInnerH.subtracting(mV)
    let input = SolveInput(
      knownWidth: knownW,
      knownHeight: nil,
      availableWidth: .definite(availW),
      availableHeight: probeAvailH,
      parentInnerWidth: cellW,
      parentInnerHeight: box.availInnerH.definiteValue,
      runMode: .computeSize,
      isRoot: false
    )
    let result = solveNode(
      in: &arena,
      childIdx, input: input, measureLeaf: measureLeaf, customContainer: customContainer
    )

    var firstB = result.rawFirstBaseline
    var lastB = result.rawLastBaseline
    if wantsBaseline && firstB.isNaN && arena.slots[childIdx].childCount == 0
      && cs.display != .grid && cs.display != .custom
    {
      (firstB, lastB) = probeGridLeafBaselines(
        childIdx: childIdx, cs: cs, size: result.size, measureLeaf: measureLeaf
      )
    }

    gridItemsScratch[itemIndex].measuredH = result.size.y
    gridItemsScratch[itemIndex].firstBaseline = firstB
    gridItemsScratch[itemIndex].lastBaseline = lastB
    if result.leafMeasured {
      gridItemsScratch[itemIndex].leafMeasured = true
      gridItemsScratch[itemIndex].intrinsicW = result.intrinsicSize.x
      gridItemsScratch[itemIndex].intrinsicH = result.intrinsicSize.y
    }
    return (result.size.y + mV, result.size.y, firstB, lastB, pm.top, pm.bottom)
  }

  private mutating func probeGridLeafBaselines(
    childIdx: Int,
    cs: borrowing CompactStyle,
    size: SIMD2<Float>,
    measureLeaf: LeafMeasure
  ) -> (Float, Float) {
    let pad = LayoutSanitize.finiteEdgesNonNegative(cs.padding)
    let border = LayoutSanitize.finiteEdgesNonNegative(cs.border)
    let insetH = pad.horizontal + border.horizontal
    let insetV = pad.vertical + border.vertical
    let insetTop = pad.top + border.top
    stats.leafMeasurements += 1
    let leafMeasured = measureLeaf(
      LayoutNodeID(rawValue: UInt32(childIdx)),
      .definite(max(0, size.x - insetH)),
      .definite(max(0, size.y - insetV))
    )
    let fb = leafMeasured.firstBaseline.flatMap { $0.isFinite ? (insetTop + $0) : nil } ?? .nan
    let lb =
      (leafMeasured.lastBaseline ?? leafMeasured.firstBaseline)
      .flatMap { $0.isFinite ? (insetTop + $0) : nil } ?? .nan
    return (fb, lb)
  }
}
