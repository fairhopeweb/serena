/// CSS Grid column track initialization and intrinsic/spanning column resolution.

extension LayoutSolver {
  internal static func makeInitialTrackState(
    _ track: GridTrack,
    percentRef: Float?
  ) -> GridTrackState {
    switch track {
    case .points(let pts):
      let p = LayoutSanitize.finiteNonNegative(pts)
      return GridTrackState.make(track: track, baseSize: p, growthLimit: p)
    case .percent(let frac):
      if let ref = percentRef, frac.isFinite, ref.isFinite {
        let p = max(0, ref * frac)
        return GridTrackState.make(track: track, baseSize: p, growthLimit: p)
      }
      return GridTrackState.make(track: track, baseSize: 0, growthLimit: .infinity)
    case .auto, .minContent, .maxContent, .fr:
      return GridTrackState.make(track: track, baseSize: 0, growthLimit: .infinity)
    case .fitContent:
      return GridTrackState.make(track: track, baseSize: 0, growthLimit: 0)
    case .minmax(let minT, let maxT):
      let base: Float
      switch minT {
      case .points(let pts):
        base = LayoutSanitize.finiteNonNegative(pts)
      case .percent(let frac):
        base = (percentRef != nil && frac.isFinite) ? max(0, (percentRef ?? 0) * frac) : 0
      case .auto, .minContent, .maxContent:
        base = 0
      }
      let limit: Float
      switch maxT {
      case .points(let pts):
        limit = LayoutSanitize.finiteNonNegative(pts)
      case .percent(let frac):
        limit =
          (percentRef != nil && frac.isFinite) ? max(0, (percentRef ?? 0) * frac) : .infinity
      case .fitContent:
        limit = base
      case .fr, .auto, .minContent, .maxContent:
        limit = .infinity
      }
      return GridTrackState.make(track: track, baseSize: base, growthLimit: max(base, limit))
    }
  }

  internal mutating func resolveGridColumns(
    in arena: inout LayoutArena,
    itemBase: Int,
    itemCount: Int,
    metrics: GridMetrics,
    targetW: Float?,
    box: borrowing ResolvedBox,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    let forceMinMode = box.availInnerW.isMinContent
    let unconstrainedMax = targetW == nil && !forceMinMode

    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      guard item.colSpan == 1 else { continue }
      let tIdx = metrics.colBase + item.colStart
      if gridTracksScratch[tIdx].collapsed { continue }
      applySingleItemToColumnTrack(
        in: &arena,
        itemIndex: itemBase + i,
        trackIndex: tIdx,
        forceMinMode: forceMinMode,
        unconstrainedMax: unconstrainedMax,
        box: box,
        measureLeaf: measureLeaf,
        customContainer: customContainer
      )
    }

    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      guard item.colSpan > 1 else { continue }
      distributeSpanningColumnContribution(
        in: &arena,
        itemIndex: itemBase + i,
        metrics: metrics,
        forceMinMode: forceMinMode,
        unconstrainedMax: unconstrainedMax,
        box: box,
        measureLeaf: measureLeaf,
        customContainer: customContainer
      )
    }

    maximizeNonFrTracks(
      trackBase: metrics.colBase,
      trackCount: metrics.colCount,
      gap: metrics.colGap,
      availableSpace: targetW,
      forceMinMode: forceMinMode
    )

    distributeFrTracks(
      in: &arena,
      trackBase: metrics.colBase,
      trackCount: metrics.colCount,
      gap: metrics.colGap,
      availableSpace: targetW,
      isColumn: true,
      metrics: metrics,
      itemBase: itemBase,
      itemCount: itemCount,
      box: box,
      measureLeaf: measureLeaf,
      customContainer: customContainer
    )
  }

  private mutating func applySingleItemToColumnTrack(
    in arena: inout LayoutArena,
    itemIndex: Int,
    trackIndex: Int,
    forceMinMode: Bool,
    unconstrainedMax: Bool,
    box: borrowing ResolvedBox,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    let track = gridTracksScratch[trackIndex].track
    switch track {
    case .points:
      return
    case .percent:
      guard gridTracksScratch[trackIndex].growthLimit.isInfinite else { return }
      let w = measureGridItemWidth(
        in: &arena,
        itemIndex: itemIndex, availMode: forceMinMode ? .minContent : .maxContent,
        box: box, measureLeaf: measureLeaf, customContainer: customContainer
      )
      gridTracksScratch[trackIndex].baseSize = max(gridTracksScratch[trackIndex].baseSize, w)
    case .minContent:
      let w = measureGridItemWidth(
        in: &arena,
        itemIndex: itemIndex, availMode: .minContent,
        box: box, measureLeaf: measureLeaf, customContainer: customContainer
      )
      gridTracksScratch[trackIndex].baseSize = max(gridTracksScratch[trackIndex].baseSize, w)
      gridTracksScratch[trackIndex].growthLimit = gridTracksScratch[trackIndex].baseSize
    case .maxContent:
      let w = measureGridItemWidth(
        in: &arena,
        itemIndex: itemIndex, availMode: .maxContent,
        box: box, measureLeaf: measureLeaf, customContainer: customContainer
      )
      gridTracksScratch[trackIndex].baseSize = max(gridTracksScratch[trackIndex].baseSize, w)
      gridTracksScratch[trackIndex].growthLimit = gridTracksScratch[trackIndex].baseSize
    case .auto:
      let mode: AvailableSpace = forceMinMode ? .minContent : .maxContent
      let w = measureGridItemWidth(
        in: &arena,
        itemIndex: itemIndex, availMode: mode,
        box: box, measureLeaf: measureLeaf, customContainer: customContainer
      )
      gridTracksScratch[trackIndex].baseSize = max(gridTracksScratch[trackIndex].baseSize, w)
    case .fitContent(let cap):
      let safeCap = LayoutSanitize.finiteNonNegative(cap)
      let minW = measureGridItemWidth(
        in: &arena,
        itemIndex: itemIndex, availMode: .minContent,
        box: box, measureLeaf: measureLeaf, customContainer: customContainer
      )
      let maxW =
        forceMinMode
        ? minW
        : measureGridItemWidth(
          in: &arena,
          itemIndex: itemIndex, availMode: .maxContent,
          box: box, measureLeaf: measureLeaf, customContainer: customContainer
        )
      let clampedMin = min(safeCap, minW)
      let clampedMax = min(safeCap, maxW)
      gridTracksScratch[trackIndex].baseSize = max(
        gridTracksScratch[trackIndex].baseSize, clampedMin)
      gridTracksScratch[trackIndex].growthLimit = max(
        gridTracksScratch[trackIndex].growthLimit,
        max(gridTracksScratch[trackIndex].baseSize, clampedMax)
      )
    case .fr:
      guard !unconstrainedMax else { return }
      let minW = measureGridItemWidth(
        in: &arena,
        itemIndex: itemIndex, availMode: .minContent,
        box: box, measureLeaf: measureLeaf, customContainer: customContainer
      )
      gridTracksScratch[trackIndex].baseSize = max(gridTracksScratch[trackIndex].baseSize, minW)
    case .minmax(let minT, let maxT):
      applySingleItemToMinMaxColumn(
        in: &arena,
        itemIndex: itemIndex, trackIndex: trackIndex, minT: minT, maxT: maxT,
        forceMinMode: forceMinMode, box: box,
        measureLeaf: measureLeaf, customContainer: customContainer
      )
    }
  }
}

extension LayoutSolver {
  private mutating func applySingleItemToMinMaxColumn(
    in arena: inout LayoutArena,
    itemIndex: Int,
    trackIndex: Int,
    minT: GridTrackMin,
    maxT: GridTrackMax,
    forceMinMode: Bool,
    box: borrowing ResolvedBox,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    var cachedMin: Float? = nil
    var cachedMax: Float? = nil

    switch minT {
    case .points, .percent:
      break
    case .minContent, .auto:
      let w = measureGridItemWidth(
        in: &arena,
        itemIndex: itemIndex, availMode: .minContent,
        box: box, measureLeaf: measureLeaf, customContainer: customContainer
      )
      cachedMin = w
      gridTracksScratch[trackIndex].baseSize = max(gridTracksScratch[trackIndex].baseSize, w)
    case .maxContent:
      let w = measureGridItemWidth(
        in: &arena,
        itemIndex: itemIndex, availMode: .maxContent,
        box: box, measureLeaf: measureLeaf, customContainer: customContainer
      )
      cachedMax = w
      gridTracksScratch[trackIndex].baseSize = max(gridTracksScratch[trackIndex].baseSize, w)
    }

    applySingleItemToMinMaxColumnMax(
      in: &arena,
      itemIndex: itemIndex,
      trackIndex: trackIndex,
      maxT: maxT,
      forceMinMode: forceMinMode,
      cachedMin: cachedMin,
      cachedMax: cachedMax,
      box: box,
      measureLeaf: measureLeaf,
      customContainer: customContainer
    )
  }

  private mutating func applySingleItemToMinMaxColumnMax(
    in arena: inout LayoutArena,
    itemIndex: Int,
    trackIndex: Int,
    maxT: GridTrackMax,
    forceMinMode: Bool,
    cachedMin: Float?,
    cachedMax: Float?,
    box: borrowing ResolvedBox,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    switch maxT {
    case .points, .percent, .fr:
      break
    case .minContent:
      let w: Float
      if let cachedMin {
        w = cachedMin
      } else {
        w = measureGridItemWidth(
          in: &arena,
          itemIndex: itemIndex, availMode: .minContent,
          box: box, measureLeaf: measureLeaf, customContainer: customContainer
        )
      }
      let lim = gridTracksScratch[trackIndex].growthLimit
      let updated = lim.isFinite ? max(lim, w) : w
      gridTracksScratch[trackIndex].growthLimit = max(
        gridTracksScratch[trackIndex].baseSize, updated)
    case .maxContent, .auto:
      let w: Float
      if forceMinMode {
        if let cachedMin {
          w = cachedMin
        } else {
          w = measureGridItemWidth(
            in: &arena,
            itemIndex: itemIndex, availMode: .minContent,
            box: box, measureLeaf: measureLeaf, customContainer: customContainer
          )
        }
      } else if let cachedMax {
        w = cachedMax
      } else {
        w = measureGridItemWidth(
          in: &arena,
          itemIndex: itemIndex, availMode: .maxContent,
          box: box, measureLeaf: measureLeaf, customContainer: customContainer
        )
      }
      let lim = gridTracksScratch[trackIndex].growthLimit
      let updated = lim.isFinite ? max(lim, w) : w
      gridTracksScratch[trackIndex].growthLimit = max(
        gridTracksScratch[trackIndex].baseSize, updated)
    case .fitContent(let cap):
      let safeCap = LayoutSanitize.finiteNonNegative(cap)
      let maxW: Float
      if let cachedMax {
        maxW = cachedMax
      } else {
        maxW = measureGridItemWidth(
          in: &arena,
          itemIndex: itemIndex, availMode: forceMinMode ? .minContent : .maxContent,
          box: box, measureLeaf: measureLeaf, customContainer: customContainer
        )
      }
      let candidate = max(gridTracksScratch[trackIndex].baseSize, min(safeCap, maxW))
      gridTracksScratch[trackIndex].growthLimit = max(
        gridTracksScratch[trackIndex].growthLimit, candidate)
    }
  }

  private mutating func distributeSpanningColumnContribution(
    in arena: inout LayoutArena,
    itemIndex: Int,
    metrics: GridMetrics,
    forceMinMode: Bool,
    unconstrainedMax: Bool,
    box: borrowing ResolvedBox,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    let item = gridItemsScratch[itemIndex]
    var intrinsicCount = 0
    var frWeightSum: Float = 0
    for c in item.colStart..<(item.colStart + item.colSpan) {
      let state = gridTracksScratch[metrics.colBase + c]
      if state.collapsed { continue }
      if Self.trackHasIntrinsicMin(state.track) { intrinsicCount += 1 }
      if let w = Self.trackFrWeight(state.track) { frWeightSum += w }
    }
    guard intrinsicCount > 0 || frWeightSum > 0 else { return }

    let availMode: AvailableSpace =
      (forceMinMode || (intrinsicCount == 0 && !unconstrainedMax)) ? .minContent : .maxContent
    let outerW = measureGridItemWidth(
      in: &arena,
      itemIndex: itemIndex, availMode: availMode,
      box: box, measureLeaf: measureLeaf, customContainer: customContainer
    )
    let currentW = spannedBaseSize(
      trackBase: metrics.colBase, start: item.colStart, span: item.colSpan, gap: metrics.colGap
    )
    guard outerW > currentW + 1e-4 else { return }
    let deficit = outerW - currentW

    if intrinsicCount > 0 {
      let share = deficit / Float(intrinsicCount)
      for c in item.colStart..<(item.colStart + item.colSpan) {
        let idx = metrics.colBase + c
        if !gridTracksScratch[idx].collapsed
          && Self.trackHasIntrinsicMin(gridTracksScratch[idx].track)
        {
          var nextBase = gridTracksScratch[idx].baseSize + share
          if case .fitContent(let cap) = gridTracksScratch[idx].track {
            nextBase = min(nextBase, LayoutSanitize.finiteNonNegative(cap))
          }
          gridTracksScratch[idx].baseSize = nextBase
          gridTracksScratch[idx].growthLimit = max(gridTracksScratch[idx].growthLimit, nextBase)
        }
      }
    } else if frWeightSum > 0 {
      for c in item.colStart..<(item.colStart + item.colSpan) {
        let idx = metrics.colBase + c
        if !gridTracksScratch[idx].collapsed,
          let w = Self.trackFrWeight(gridTracksScratch[idx].track)
        {
          gridTracksScratch[idx].baseSize += deficit * (w / frWeightSum)
          gridTracksScratch[idx].growthLimit = max(
            gridTracksScratch[idx].growthLimit, gridTracksScratch[idx].baseSize
          )
        }
      }
    }
  }
}
