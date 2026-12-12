/// Work performed by a single layout request. Counts are executions, not distinct identities:
/// one node can receive several size probes before final placement. Cache hits are not solves.
package struct LayoutPassStats: BitwiseCopyable, Sendable, Equatable {
  package internal(set) var rootSolves = 0
  package internal(set) var subtreeSolves = 0
  package internal(set) var measuredNodes = 0
  package internal(set) var computedNodes = 0
  package internal(set) var leafMeasurements = 0
  package internal(set) var cacheHits = 0
}

/// Owns reusable stack segments and per-pass state. The retained tree is supplied by exclusive
/// access for the duration of a solve; the solver cannot retain it or recycle node identities.
internal struct LayoutSolver: ~Copyable, Sendable {
  internal static let maxSolveDepth = 512
  internal var solveDepth = 0
  internal var replayingExplanation = false
  internal var stats = LayoutPassStats()
  internal var flexItemsScratch: UniqueArray<FlexItem>
  internal var flexLinesScratch: UniqueArray<FlexLine>
  internal var gridItemsScratch: UniqueArray<GridItemState>
  internal var gridTracksScratch: UniqueArray<GridTrackState>
  internal var gridOccupiedScratch: UniqueArray<UInt8>

  init(reserveScratch: Bool = true) {
    flexItemsScratch = UniqueArray(capacity: reserveScratch ? 32 : 0)
    flexLinesScratch = UniqueArray(capacity: reserveScratch ? 8 : 0)
    gridItemsScratch = UniqueArray(capacity: reserveScratch ? 32 : 0)
    gridTracksScratch = UniqueArray(capacity: reserveScratch ? 16 : 0)
    gridOccupiedScratch = UniqueArray(capacity: reserveScratch ? 64 : 0)
  }

  internal mutating func computeLayout(
    in arena: inout LayoutArena,
    root: LayoutNodeID,
    pending: LayoutInvalidation,
    availableWidth: Float,
    availableHeight: Float,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    stats = LayoutPassStats()
    guard let rootIdx = arena.liveSlotIndex(root) else {
      return
    }

    let availW: AvailableSpace =
      availableWidth.isFinite ? .definite(max(0, availableWidth)) : .maxContent
    let availH: AvailableSpace =
      availableHeight.isFinite ? .definite(max(0, availableHeight)) : .maxContent
    let parentInnerW: Float? = availableWidth.isFinite ? max(0, availableWidth) : nil
    let parentInnerH: Float? = availableHeight.isFinite ? max(0, availableHeight) : nil
    let style = arena.slots[rootIdx].style

    if style.display == .none {
      collapseDisplayNone(in: &arena, rootIdx)
      return
    }

    let input = SolveInput(
      knownWidth: nil,
      knownHeight: nil,
      availableWidth: availW,
      availableHeight: availH,
      parentInnerWidth: parentInnerW,
      parentInnerHeight: parentInnerH,
      runMode: .performLayout,
      isRoot: true
    )

    let previous = arena.slots[rootIdx].finalCache
    if previous.valid && !previous.matches(input, styleFlags: []) {
      // A changed viewport requires a root pass even if the root itself has fixed dimensions.
      arena.slots[rootIdx].dirty = true
    } else if case .single(let edited) = pending, customContainer == nil,
      previous.valid, availableWidth.isFinite, availableHeight.isFinite,
      solveRegion(in: &arena, edited: edited, root: rootIdx, measureLeaf: measureLeaf)
    {
      return
    }

    let result = solveNode(
      in: &arena,
      rootIdx,
      input: input,
      measureLeaf: measureLeaf,
      customContainer: customContainer
    )
    let isRTL = style.layoutDirection.isRTL
    let rootMarginX = isRTL ? style.margin.trailing : style.margin.leading
    let rootRect = LayoutRect(
      x: LayoutSanitize.finiteOrZero(rootMarginX),
      y: LayoutSanitize.finiteOrZero(style.margin.top),
      width: result.size.x,
      height: result.size.y
    )
    arena.slots[rootIdx].layout = rootRect
    if arena.recordExplanations {
      arena.resetParentExplanation(rootIdx, selfResult: result, rect: rootRect)
      arena.explanations[rootIdx].flags.insert(.isRoot)
    }
  }

  internal mutating func solveNode(
    in arena: inout LayoutArena,
    _ nodeIdx: Int,
    input: borrowing SolveInput,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver? = nil
  ) -> SolveResult {
    guard solveDepth < Self.maxSolveDepth else {
      return .zero
    }
    let header = checkNodeEntry(in: &arena, nodeIdx, input: input)
    if header.hit {
      return header.cached
    }

    stats.measuredNodes += 1
    if input.isRoot { stats.rootSolves += 1 }
    solveDepth += 1
    let result: SolveResult
    if header.display == .custom {
      result = solveCustomContainer(
        in: &arena,
        nodeIdx, input: input, measureLeaf: measureLeaf, customContainer: customContainer)
    } else if header.isLeaf {
      result = solveLeaf(in: &arena, nodeIdx, input: input, measureLeaf: measureLeaf)
    } else {
      switch header.display {
      case .flex:
        result = solveFlex(
          in: &arena,
          nodeIdx, input: input, measureLeaf: measureLeaf, customContainer: customContainer)
      case .grid:
        result = solveGrid(
          in: &arena,
          nodeIdx, input: input, measureLeaf: measureLeaf, customContainer: customContainer)
      case .block:
        result = solveBlock(
          in: &arena,
          nodeIdx, input: input, measureLeaf: measureLeaf, customContainer: customContainer)
      case .none, .custom:
        result = .zero
      }
    }
    solveDepth -= 1

    storeSolvedNode(in: &arena, nodeIdx, display: header.display, input: input, result: result)
    return result
  }

  private mutating func checkNodeEntry(
    in arena: inout LayoutArena,
    _ nodeIdx: Int,
    input: borrowing SolveInput
  ) -> (hit: Bool, isLeaf: Bool, display: DisplayMode, cached: SolveResult) {
    let display = arena.slots[nodeIdx].style.display
    if display == .none {
      if input.runMode == .performLayout {
        collapseDisplayNone(in: &arena, nodeIdx)
      }
      return (true, false, .none, .zero)
    }
    let flags = arena.slots[nodeIdx].styleFlags
    if input.runMode == .computeSize {
      let mcIdx = arena.slots[nodeIdx].measureCacheIndex
      if mcIdx != LayoutStore.noIndex {
        let cached: SolveResult? =
          replayingExplanation
          ? arena.measureCaches[Int(mcIdx)].peek(
            input, styleFlags: flags, overflows: arena.measureCacheOverflows
          )
          : arena.measureCaches[Int(mcIdx)].lookup(
            input, styleFlags: flags, overflows: arena.measureCacheOverflows
          )
        if let cached {
          stats.cacheHits += 1
          return (true, false, display, cached)
        }
      }
    }
    if !arena.slots[nodeIdx].dirty,
      arena.slots[nodeIdx].finalCache.matches(input, styleFlags: flags)
    {
      stats.cacheHits += 1
      return (true, false, display, arena.slots[nodeIdx].finalCache.result)
    }
    if input.runMode == .performLayout {
      stats.computedNodes += 1
    }
    let isLeaf = arena.slots[nodeIdx].childCount == 0 && display != .grid && display != .custom
    return (false, isLeaf, display, .zero)
  }

  private mutating func storeSolvedNode(
    in arena: inout LayoutArena,
    _ nodeIdx: Int,
    display: DisplayMode,
    input: borrowing SolveInput,
    result: SolveResult
  ) {
    if replayingExplanation {
      if input.runMode == .performLayout && arena.recordExplanations {
        arena.recordNodeExplanation(nodeIdx, display: display, input: input, result: result)
      }
      return
    }
    if input.runMode == .performLayout {
      arena.slots[nodeIdx].dirty = false
      arena.slots[nodeIdx].hasLaidOut = true
      arena.slots[nodeIdx].rawFirstBaseline = result.rawFirstBaseline
      arena.slots[nodeIdx].rawLastBaseline = result.rawLastBaseline
      arena.slots[nodeIdx].finalCache.store(input: input, result: result)
      if arena.recordExplanations {
        arena.recordNodeExplanation(nodeIdx, display: display, input: input, result: result)
      }
    } else {
      let flags = arena.slots[nodeIdx].styleFlags
      let mcIdx = arena.ensureMeasureCache(for: nodeIdx)
      arena.measureCaches[mcIdx].store(
        input: input,
        styleFlags: flags,
        result: result,
        overflows: &arena.measureCacheOverflows,
        freeOverflows: &arena.freeMeasureCacheOverflows
      )
    }
  }

  internal mutating func collapseDisplayNone(
    in arena: inout LayoutArena, _ nodeIdx: Int, depth: Int = 0
  ) {
    guard depth < Self.maxSolveDepth else {
      return
    }
    if !replayingExplanation {
      arena.slots[nodeIdx].layout = .zero
      arena.slots[nodeIdx].rawFirstBaseline = .nan
      arena.slots[nodeIdx].rawLastBaseline = .nan
      arena.slots[nodeIdx].dirty = false
      arena.slots[nodeIdx].hasLaidOut = true
      arena.slots[nodeIdx].finalCache.valid = false
      arena.invalidateMeasureCache(for: nodeIdx)
    }
    if arena.recordExplanations {
      arena.ensureExplanationsAllocated()
      arena.explanations[nodeIdx] = ExplanationRecord(
        valid: true,
        display: .none,
        availableWidth: .nan,
        availableHeight: .nan,
        intrinsicWidth: 0,
        intrinsicHeight: 0,
        clampedByMinMax: false,
        flexDelta: 0,
        finalRect: .zero,
        flags: [.displayNone],
        gridColStart: 0,
        gridColSpan: 0,
        gridRowStart: 0,
        gridRowSpan: 0,
        flexLineIndex: 0
      )
    }

    let start = Int(arena.slots[nodeIdx].childStart)
    let count = Int(arena.slots[nodeIdx].childCount)
    for offset in 0..<count {
      let childRaw = arena.childArena[start + offset]
      if let childIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: childRaw)) {
        collapseDisplayNone(in: &arena, childIdx, depth: depth + 1)
      }
    }
  }

}
