/// Pure-Swift CSS Grid layout solver operating over `LayoutSolver`'s `UniqueArray` scratch stacks.

internal struct GridItemState: BitwiseCopyable, Sendable {
  internal var slotIndex: Int
  internal var colStart: Int
  internal var colSpan: Int
  internal var rowStart: Int
  internal var rowSpan: Int
  internal var resolvedCellW: Float
  internal var measuredH: Float
  internal var firstBaseline: Float
  internal var lastBaseline: Float
  internal var leafMeasured: Bool
  internal var intrinsicW: Float
  internal var intrinsicH: Float
}

internal struct GridTrackState: BitwiseCopyable, Sendable {
  internal static let flagCollapsed: UInt8 = 1 << 0
  internal static let flagHasFirstBaseline: UInt8 = 1 << 1
  internal static let flagHasLastBaseline: UInt8 = 1 << 2
  internal static let flagFrFrozen: UInt8 = 1 << 3

  internal var track: GridTrack
  internal var baseSize: Float
  internal var growthLimit: Float
  internal var size: Float
  internal var offset: Float
  internal var firstMaxAscent: Float
  internal var firstMaxDescent: Float
  internal var lastMaxAscent: Float
  internal var lastMaxDescent: Float
  internal var flags: UInt8

  internal var collapsed: Bool {
    get { (flags & Self.flagCollapsed) != 0 }
    set { setFlag(Self.flagCollapsed, newValue) }
  }
  internal var hasFirstBaseline: Bool {
    get { (flags & Self.flagHasFirstBaseline) != 0 }
    set { setFlag(Self.flagHasFirstBaseline, newValue) }
  }
  internal var hasLastBaseline: Bool {
    get { (flags & Self.flagHasLastBaseline) != 0 }
    set { setFlag(Self.flagHasLastBaseline, newValue) }
  }
  internal var frFrozen: Bool {
    get { (flags & Self.flagFrFrozen) != 0 }
    set { setFlag(Self.flagFrFrozen, newValue) }
  }

  private mutating func setFlag(_ mask: UInt8, _ value: Bool) {
    if value { flags |= mask } else { flags &= ~mask }
  }

  internal static func make(track: GridTrack, baseSize: Float, growthLimit: Float) -> GridTrackState
  {
    GridTrackState(
      track: track,
      baseSize: baseSize,
      growthLimit: max(baseSize, growthLimit),
      size: baseSize,
      offset: 0,
      firstMaxAscent: 0,
      firstMaxDescent: 0,
      lastMaxAscent: 0,
      lastMaxDescent: 0,
      flags: 0
    )
  }
}

internal struct GridMetrics: BitwiseCopyable {
  internal var colBase: Int
  internal var colCount: Int
  internal var rowBase: Int
  internal var rowCount: Int
  internal var colGap: Float
  internal var rowGap: Float
  internal var alignItems: AlignItems
  internal var justifyItems: AlignItems
  internal var isRTL: Bool
}

extension LayoutSolver {
  internal static let maxGridAutoRepeatTracks = 4_096
  internal static let maxGridOccupiedCells = 262_144

  internal mutating func solveGrid(
    in arena: inout LayoutArena,
    _ nodeIdx: Int,
    input: borrowing SolveInput,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver? = nil
  ) -> SolveResult {
    let box = Self.resolveBox(style: arena.slots[nodeIdx].style, input: input, isContainer: true)
    let itemBase = gridItemsScratch.count
    let trackBase = gridTracksScratch.count
    let setup = setupGridTracksAndPlacement(
      in: &arena,
      nodeIdx: nodeIdx, box: box, trackBase: trackBase, itemBase: itemBase, runMode: input.runMode
    )

    resolveGridColumns(
      in: &arena,
      itemBase: itemBase, itemCount: setup.itemCount, metrics: setup.metrics,
      targetW: setup.targetW, box: box, measureLeaf: measureLeaf, customContainer: customContainer
    )
    updateGridResolvedCellWidths(
      itemBase: itemBase, itemCount: setup.itemCount,
      colBase: setup.metrics.colBase, colGap: setup.metrics.colGap
    )
    resolveGridRows(
      in: &arena,
      itemBase: itemBase, itemCount: setup.itemCount, metrics: setup.metrics,
      targetH: setup.targetH, box: box, measureLeaf: measureLeaf, customContainer: customContainer
    )

    let finalized = finalizeGridGeometry(metrics: setup.metrics, box: box)
    let baselines: (first: Float?, last: Float?)
    if input.runMode == .performLayout {
      baselines = positionGridItems(
        in: &arena,
        itemBase: itemBase, itemCount: setup.itemCount, metrics: setup.metrics,
        measureLeaf: measureLeaf, customContainer: customContainer
      )
      positionAbsoluteChildren(
        in: &arena,
        parentIdx: nodeIdx, parentSize: finalized.finalSize,
        measureLeaf: measureLeaf, customContainer: customContainer
      )
    } else {
      baselines = computeGridProbeBaselines(
        in: arena,
        itemBase: itemBase, itemCount: setup.itemCount, metrics: setup.metrics
      )
    }

    if setup.occCount > 0 { gridOccupiedScratch.removeLast(setup.occCount) }
    let totalTracks = setup.metrics.colCount + setup.metrics.rowCount
    if totalTracks > 0 { gridTracksScratch.removeLast(totalTracks) }
    if setup.itemCount > 0 { gridItemsScratch.removeLast(setup.itemCount) }

    return SolveResult(
      size: finalized.finalSize,
      intrinsicSize: finalized.intrinsicSize,
      clampedByMinMax: finalized.clamped,
      aspectRatioApplied: box.aspectRatioApplied,
      leafMeasured: false,
      firstBaseline: baselines.first,
      lastBaseline: baselines.last
    )
  }

  private mutating func setupGridTracksAndPlacement(
    in arena: inout LayoutArena,
    nodeIdx: Int,
    box: borrowing ResolvedBox,
    trackBase: Int,
    itemBase: Int,
    runMode: RunMode
  ) -> (itemCount: Int, occCount: Int, metrics: GridMetrics, targetW: Float?, targetH: Float?) {
    let style = arena.slots[nodeIdx].style
    let colGap = LayoutSanitize.finiteNonNegative(style.columnGap)
    let rowGap = LayoutSanitize.finiteNonNegative(style.rowGap)
    let tmplIdx = arena.slots[nodeIdx].gridTemplateIndex
    let repeatInfo = computeGridAutoRepeatColumns(
      in: arena, tmplIdx: tmplIdx, box: box, colGap: colGap)
    let explicitRowCount =
      tmplIdx != LayoutStore.noIndex ? Int(arena.gridTemplates[Int(tmplIdx)].rowCount) : 0

    let placement = placeGridItems(
      in: &arena,
      nodeIdx: nodeIdx, baseColCount: repeatInfo.colCount,
      minRows: explicitRowCount, runMode: runMode
    )
    let colCount = placement.colCount
    let rowCount = max(explicitRowCount, placement.rowCount)
    let insetH = box.insetH
    let insetV = box.insetV
    let availWFallback = box.availInnerW.definiteValue
    let targetW = box.definiteW.map { max(0, $0 - insetH) } ?? availWFallback
    let targetH = box.definiteH.map { max(0, $0 - insetV) }

    appendColumnTracks(
      in: &arena,
      tmplIdx: tmplIdx, colCount: colCount, repeatInfo: repeatInfo, percentRef: targetW
    )
    if repeatInfo.mode == .autoFit {
      collapseEmptyAutoFitColumns(
        colBase: trackBase, repeatCount: repeatInfo.colCount,
        itemBase: itemBase, itemCount: placement.itemCount
      )
    }
    let rowBase = gridTracksScratch.count
    appendRowTracks(in: &arena, tmplIdx: tmplIdx, rowCount: rowCount, percentRef: targetH)

    let metrics = GridMetrics(
      colBase: trackBase,
      colCount: colCount,
      rowBase: rowBase,
      rowCount: rowCount,
      colGap: colGap,
      rowGap: rowGap,
      alignItems: style.alignItems,
      justifyItems: style.justifyItems,
      isRTL: style.layoutDirection.isRTL
    )
    return (placement.itemCount, placement.occCount, metrics, targetW, targetH)
  }

  private mutating func updateGridResolvedCellWidths(
    itemBase: Int,
    itemCount: Int,
    colBase: Int,
    colGap: Float
  ) {
    for i in 0..<itemCount {
      let item = gridItemsScratch[itemBase + i]
      gridItemsScratch[itemBase + i].resolvedCellW = spannedSize(
        trackBase: colBase, start: item.colStart, span: item.colSpan, gap: colGap
      )
    }
  }

  private mutating func finalizeGridGeometry(
    metrics: GridMetrics,
    box: borrowing ResolvedBox
  ) -> (finalSize: SIMD2<Float>, intrinsicSize: SIMD2<Float>, clamped: Bool) {
    let totalColSize = totalTracksSpan(
      trackBase: metrics.colBase, count: metrics.colCount, gap: metrics.colGap
    )
    let totalRowSize = computeTrackOffsetsLTR(
      trackBase: metrics.rowBase, count: metrics.rowCount,
      startOffset: box.insetTop, gap: metrics.rowGap
    )
    let intrinsicW = totalColSize + box.insetH
    let intrinsicH = totalRowSize + box.insetV
    let (finalW, wClamped) = box.clampWidth(box.definiteW ?? intrinsicW)
    let (finalH, hClamped) = box.clampHeight(box.definiteH ?? intrinsicH)

    if metrics.isRTL {
      computeTrackOffsetsRTL(
        trackBase: metrics.colBase, count: metrics.colCount,
        startRightEdge: finalW - box.insetRight, gap: metrics.colGap
      )
    } else {
      _ = computeTrackOffsetsLTR(
        trackBase: metrics.colBase, count: metrics.colCount,
        startOffset: box.insetLeft, gap: metrics.colGap
      )
    }
    return (
      SIMD2(finalW, finalH),
      SIMD2(intrinsicW, intrinsicH),
      box.clampedByMinMax || wClamped || hClamped
    )
  }

  private func computeGridAutoRepeatColumns(
    in arena: borrowing LayoutArena,
    tmplIdx: UInt32,
    box: borrowing ResolvedBox,
    colGap: Float
  ) -> (mode: GridAutoRepeatMode, colCount: Int, minTrack: Float, maxTrack: GridTrackMax) {
    guard tmplIdx != LayoutStore.noIndex else {
      return (.none, 1, 0, .fr(1))
    }
    let entry = arena.gridTemplates[Int(tmplIdx)]
    if entry.autoRepeatMode != .none {
      let safeMin = max(1, LayoutSanitize.finiteNonNegative(entry.autoRepeatMin))
      let insetH = box.insetH
      let availFallback = box.availInnerW.definiteValue
      let availW = box.definiteW.map { max(0, $0 - insetH) } ?? availFallback
      let count: Int
      if let availW, availW.isFinite {
        let raw = ((availW + colGap) / (safeMin + colGap)).rounded(.down)
        let bounded = raw.isFinite ? min(Float(Self.maxGridAutoRepeatTracks), max(1, raw)) : 1
        count = Int(bounded)
      } else {
        count = 1
      }
      return (entry.autoRepeatMode, count, safeMin, entry.autoRepeatMax)
    }
    return (.none, max(1, Int(entry.colCount)), 0, .fr(1))
  }

  private mutating func collapseEmptyAutoFitColumns(
    colBase: Int,
    repeatCount: Int,
    itemBase: Int,
    itemCount: Int
  ) {
    for c in 0..<repeatCount {
      var occupied = false
      for i in 0..<itemCount {
        let item = gridItemsScratch[itemBase + i]
        if c >= item.colStart && c < item.colStart + item.colSpan {
          occupied = true
          break
        }
      }
      if !occupied {
        gridTracksScratch[colBase + c].collapsed = true
        gridTracksScratch[colBase + c].baseSize = 0
        gridTracksScratch[colBase + c].growthLimit = 0
        gridTracksScratch[colBase + c].size = 0
      }
    }
  }

  private mutating func appendColumnTracks(
    in arena: inout LayoutArena,
    tmplIdx: UInt32,
    colCount: Int,
    repeatInfo: (mode: GridAutoRepeatMode, colCount: Int, minTrack: Float, maxTrack: GridTrackMax),
    percentRef: Float?
  ) {
    if repeatInfo.mode != .none {
      let repTrack = GridTrack.minmax(min: .points(repeatInfo.minTrack), max: repeatInfo.maxTrack)
      for c in 0..<colCount {
        let track: GridTrack = c < repeatInfo.colCount ? repTrack : .auto
        gridTracksScratch.append(Self.makeInitialTrackState(track, percentRef: percentRef))
      }
      return
    }
    let explicitCols =
      tmplIdx != LayoutStore.noIndex ? Int(arena.gridTemplates[Int(tmplIdx)].colCount) : 0
    let colStart =
      tmplIdx != LayoutStore.noIndex ? Int(arena.gridTemplates[Int(tmplIdx)].colStart) : 0
    for c in 0..<colCount {
      let track: GridTrack = c < explicitCols ? arena.gridTrackArena[colStart + c] : .auto
      gridTracksScratch.append(Self.makeInitialTrackState(track, percentRef: percentRef))
    }
  }

  private mutating func appendRowTracks(
    in arena: inout LayoutArena, tmplIdx: UInt32, rowCount: Int, percentRef: Float?
  ) {
    let explicitRows =
      tmplIdx != LayoutStore.noIndex ? Int(arena.gridTemplates[Int(tmplIdx)].rowCount) : 0
    let rowStart =
      tmplIdx != LayoutStore.noIndex ? Int(arena.gridTemplates[Int(tmplIdx)].rowStart) : 0
    for r in 0..<rowCount {
      let track: GridTrack = r < explicitRows ? arena.gridTrackArena[rowStart + r] : .auto
      gridTracksScratch.append(Self.makeInitialTrackState(track, percentRef: percentRef))
    }
  }
}
