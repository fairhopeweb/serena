/// CSS Grid track maximization, iterative `fr` freeze distribution, and LTR/RTL offset math.

extension LayoutSolver {
  internal mutating func maximizeNonFrTracks(
    trackBase: Int,
    trackCount: Int,
    gap: Float,
    availableSpace: Float?,
    forceMinMode: Bool
  ) {
    for t in 0..<trackCount {
      let state = gridTracksScratch[trackBase + t]
      gridTracksScratch[trackBase + t].size = state.collapsed ? 0 : state.baseSize
    }
    guard !forceMinMode else { return }

    if let availableSpace {
      maximizeConstrainedTracks(
        trackBase: trackBase, trackCount: trackCount, gap: gap, availableSpace: availableSpace
      )
    } else {
      for t in 0..<trackCount {
        let idx = trackBase + t
        let state = gridTracksScratch[idx]
        guard !state.collapsed && Self.trackFrWeight(state.track) == nil else { continue }
        if state.growthLimit.isFinite {
          gridTracksScratch[idx].size = max(state.baseSize, state.growthLimit)
        }
      }
    }
  }

  private mutating func maximizeConstrainedTracks(
    trackBase: Int,
    trackCount: Int,
    gap: Float,
    availableSpace: Float
  ) {
    var used = activeGapTotal(trackBase: trackBase, count: trackCount, gap: gap)
    var growableCount = 0
    for t in 0..<trackCount {
      let state = gridTracksScratch[trackBase + t]
      guard !state.collapsed else { continue }
      used += state.baseSize
      if Self.trackFrWeight(state.track) == nil
        && state.growthLimit.isFinite
        && state.growthLimit > state.baseSize + 1e-4
      {
        growableCount += 1
      }
    }
    var free = max(0, availableSpace - used)
    var iter = 0
    while growableCount > 0 && free > 1e-4 && iter <= trackCount {
      iter += 1
      let share = free / Float(growableCount)
      var consumed: Float = 0
      var nextGrowable = 0
      for t in 0..<trackCount {
        let idx = trackBase + t
        let state = gridTracksScratch[idx]
        guard !state.collapsed && Self.trackFrWeight(state.track) == nil else { continue }
        guard state.growthLimit.isFinite && state.growthLimit > state.size + 1e-4 else { continue }
        let add = min(state.growthLimit - state.size, share)
        gridTracksScratch[idx].size += add
        consumed += add
        if gridTracksScratch[idx].growthLimit > gridTracksScratch[idx].size + 1e-4 {
          nextGrowable += 1
        }
      }
      if consumed <= 1e-5 { break }
      free = max(0, free - consumed)
      growableCount = nextGrowable
    }
  }

  internal mutating func distributeFrTracks(
    in arena: inout LayoutArena,
    trackBase: Int,
    trackCount: Int,
    gap: Float,
    availableSpace: Float?,
    isColumn: Bool,
    metrics: GridMetrics,
    itemBase: Int,
    itemCount: Int,
    box: borrowing ResolvedBox,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    var frCount = 0
    for t in 0..<trackCount {
      let idx = trackBase + t
      gridTracksScratch[idx].frFrozen = false
      if !gridTracksScratch[idx].collapsed
        && Self.trackFrWeight(gridTracksScratch[idx].track) != nil
      {
        frCount += 1
      }
    }
    guard frCount > 0 else { return }

    if let availableSpace {
      distributeConstrainedFrTracks(
        trackBase: trackBase, trackCount: trackCount, gap: gap, availableSpace: availableSpace
      )
    } else {
      distributeUnconstrainedFrTracks(
        in: &arena,
        trackBase: trackBase, trackCount: trackCount, gap: gap, isColumn: isColumn,
        metrics: metrics, itemBase: itemBase, itemCount: itemCount,
        box: box, measureLeaf: measureLeaf, customContainer: customContainer
      )
    }
  }

  private mutating func distributeConstrainedFrTracks(
    trackBase: Int,
    trackCount: Int,
    gap: Float,
    availableSpace: Float
  ) {
    let totalGaps = activeGapTotal(trackBase: trackBase, count: trackCount, gap: gap)
    var guardIter = 0
    while guardIter <= trackCount {
      guardIter += 1
      var usedFixed = totalGaps
      var sumFr: Float = 0
      for t in 0..<trackCount {
        let state = gridTracksScratch[trackBase + t]
        guard !state.collapsed else { continue }
        if let w = Self.trackFrWeight(state.track), !state.frFrozen {
          sumFr += w
        } else {
          usedFixed += state.size
        }
      }
      guard sumFr > 0 else { break }
      let free = max(0, availableSpace - usedFixed)
      let frUnit = free / max(1.0, sumFr)
      var frozeAny = false
      for t in 0..<trackCount {
        let idx = trackBase + t
        let state = gridTracksScratch[idx]
        guard !state.collapsed && !state.frFrozen, let w = Self.trackFrWeight(state.track) else {
          continue
        }
        if w * frUnit < state.baseSize - 1e-4 {
          gridTracksScratch[idx].size = state.baseSize
          gridTracksScratch[idx].frFrozen = true
          frozeAny = true
        }
      }
      if !frozeAny {
        for t in 0..<trackCount {
          let idx = trackBase + t
          let state = gridTracksScratch[idx]
          guard !state.collapsed && !state.frFrozen, let w = Self.trackFrWeight(state.track) else {
            continue
          }
          gridTracksScratch[idx].size = max(state.baseSize, w * frUnit)
        }
        break
      }
    }
  }

  private mutating func distributeUnconstrainedFrTracks(
    in arena: inout LayoutArena,
    trackBase: Int,
    trackCount: Int,
    gap: Float,
    isColumn: Bool,
    metrics: GridMetrics,
    itemBase: Int,
    itemCount: Int,
    box: borrowing ResolvedBox,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    var inferredUnit: Float = 0
    for t in 0..<trackCount {
      let state = gridTracksScratch[trackBase + t]
      if !state.collapsed, let w = Self.trackFrWeight(state.track), w > 0 {
        inferredUnit = max(inferredUnit, state.baseSize / w)
      }
    }
    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      let span = isColumn ? item.colSpan : item.rowSpan
      let start = isColumn ? item.colStart : item.rowStart
      var spanFr: Float = 0
      var spanNonFr = activeSpanGapTotal(trackBase: trackBase, start: start, span: span, gap: gap)
      for t in start..<(start + span) {
        let state = gridTracksScratch[trackBase + t]
        guard !state.collapsed else { continue }
        if let w = Self.trackFrWeight(state.track) {
          spanFr += w
        } else {
          spanNonFr += state.size
        }
      }
      guard spanFr > 0 else { continue }
      let needed: Float
      if isColumn {
        let mode: AvailableSpace = box.availInnerW.isMinContent ? .minContent : .maxContent
        needed = measureGridItemWidth(
          in: &arena,
          itemIndex: itemBase + i, availMode: mode,
          box: box, measureLeaf: measureLeaf, customContainer: customContainer
        )
      } else {
        needed =
          measureGridItemHeight(
            in: &arena,
            itemIndex: itemBase + i, cellW: item.resolvedCellW, metrics: metrics,
            box: box, measureLeaf: measureLeaf, customContainer: customContainer
          ).outerH
      }
      inferredUnit = max(inferredUnit, max(0, needed - spanNonFr) / spanFr)
    }
    for t in 0..<trackCount {
      let idx = trackBase + t
      let state = gridTracksScratch[idx]
      if !state.collapsed, let w = Self.trackFrWeight(state.track) {
        gridTracksScratch[idx].size = max(state.baseSize, w * inferredUnit)
      }
    }
  }

  internal static func trackFrWeight(_ track: GridTrack) -> Float? {
    switch track {
    case .fr(let w):
      return LayoutSanitize.finiteNonNegative(w)
    case .minmax(_, .fr(let w)):
      return LayoutSanitize.finiteNonNegative(w)
    default:
      return nil
    }
  }

  internal static func trackHasIntrinsicMin(_ track: GridTrack) -> Bool {
    switch track {
    case .auto, .minContent, .maxContent, .fitContent:
      return true
    case .minmax(let minT, _):
      switch minT {
      case .auto, .minContent, .maxContent: return true
      case .points, .percent: return false
      }
    case .points, .percent, .fr:
      return false
    }
  }

  internal static func trackNeedsRowMeasurement(_ track: GridTrack) -> Bool {
    if case .points = track { return false }
    return true
  }

  internal func spannedBaseSize(trackBase: Int, start: Int, span: Int, gap: Float) -> Float {
    var total: Float = 0
    var active = 0
    for i in start..<(start + span) {
      let state = gridTracksScratch[trackBase + i]
      if !state.collapsed {
        total += state.baseSize
        active += 1
      }
    }
    if active > 1 { total += gap * Float(active - 1) }
    return total
  }

  internal func spannedSize(trackBase: Int, start: Int, span: Int, gap: Float) -> Float {
    var total: Float = 0
    var active = 0
    for i in start..<(start + span) {
      let state = gridTracksScratch[trackBase + i]
      if !state.collapsed {
        total += state.size
        active += 1
      }
    }
    if active > 1 { total += gap * Float(active - 1) }
    return total
  }

  internal func activeGapTotal(trackBase: Int, count: Int, gap: Float) -> Float {
    var active = 0
    for i in 0..<count where !gridTracksScratch[trackBase + i].collapsed {
      active += 1
    }
    return active > 1 ? gap * Float(active - 1) : 0
  }

  private func activeSpanGapTotal(trackBase: Int, start: Int, span: Int, gap: Float) -> Float {
    var active = 0
    for i in start..<(start + span) where !gridTracksScratch[trackBase + i].collapsed {
      active += 1
    }
    return active > 1 ? gap * Float(active - 1) : 0
  }

  internal func totalTracksSpan(trackBase: Int, count: Int, gap: Float) -> Float {
    spannedSize(trackBase: trackBase, start: 0, span: count, gap: gap)
  }

  internal mutating func computeTrackOffsetsLTR(
    trackBase: Int,
    count: Int,
    startOffset: Float,
    gap: Float
  ) -> Float {
    var cursor = startOffset
    var placedAny = false
    for i in 0..<count {
      let idx = trackBase + i
      if gridTracksScratch[idx].collapsed {
        gridTracksScratch[idx].offset = cursor
        continue
      }
      if placedAny { cursor += gap }
      gridTracksScratch[idx].offset = cursor
      cursor += gridTracksScratch[idx].size
      placedAny = true
    }
    return cursor - startOffset
  }

  internal mutating func computeTrackOffsetsRTL(
    trackBase: Int,
    count: Int,
    startRightEdge: Float,
    gap: Float
  ) {
    var cursor = startRightEdge
    var placedAny = false
    for i in 0..<count {
      let idx = trackBase + i
      if gridTracksScratch[idx].collapsed {
        gridTracksScratch[idx].offset = cursor
        continue
      }
      if placedAny { cursor -= gap }
      cursor -= gridTracksScratch[idx].size
      gridTracksScratch[idx].offset = cursor
      placedAny = true
    }
  }
}
