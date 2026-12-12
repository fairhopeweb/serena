/// Lazy explanation storage management, grid auto-repeat configuration, and on-demand replay for
/// `LayoutStore.explain(node:)`.

extension LayoutStore {
  /// Configures `repeat(auto-fill / auto-fit, minmax(minTrack, maxTrack))` column repetition
  /// on CSS Grid node `id`.
  package mutating func setGridColumnAutoRepeat(
    mode: GridAutoRepeatMode,
    minTrack: Float,
    maxTrack: GridTrackMax = .fr(1),
    for id: LayoutNodeID
  ) {
    guard let idx = arena.liveSlotIndex(id) else {
      return
    }
    let safeMin = LayoutSanitize.finiteNonNegative(minTrack)
    let existingIdx = arena.slots[idx].gridTemplateIndex
    if existingIdx != Self.noIndex {
      let prev = arena.gridTemplates[Int(existingIdx)]
      if prev.autoRepeatMode == mode && prev.autoRepeatMin == safeMin
        && prev.autoRepeatMax == maxTrack
      {
        return
      }
      arena.gridTemplates[Int(existingIdx)].autoRepeatMode = mode
      arena.gridTemplates[Int(existingIdx)].autoRepeatMin = safeMin
      arena.gridTemplates[Int(existingIdx)].autoRepeatMax = maxTrack
    } else {
      let entry = GridTemplateEntry(
        colStart: 0,
        colCount: 0,
        rowStart: 0,
        rowCount: 0,
        autoRepeatMode: mode,
        autoRepeatMin: safeMin,
        autoRepeatMax: maxTrack,
        alive: true
      )
      if let reused = freeGridTemplates.popLast() {
        arena.gridTemplates[Int(reused)] = entry
        arena.slots[idx].gridTemplateIndex = reused
      } else {
        let newIndex = UInt32(arena.gridTemplates.count)
        arena.gridTemplates.append(entry)
        arena.slots[idx].gridTemplateIndex = newIndex
      }
    }
    markDirty(id)
  }

  /// Returns a diagnostic explanation for why `node` received its computed layout rect.
  ///
  /// When `recordExplanations` was `false` during `computeLayout`, lazily enables explanation
  /// recording and reconstructs the node's explanation on demand from retained caches without
  /// altering computed layout rects or cache hit counters.
  package mutating func explain(node: LayoutNodeID) -> LayoutExplanation? {
    guard let idx = arena.liveSlotIndex(node) else {
      return nil
    }
    if arena.recordExplanations && idx < arena.explanations.count && arena.explanations[idx].valid {
      return arena.explanations[idx].materialize(nodeID: node)
    }
    guard arena.slots[idx].hasLaidOut else {
      return nil
    }
    recordExplanations = true
    solver.populateExplanationOnDemand(in: &arena, idx)
    if idx < arena.explanations.count && arena.explanations[idx].valid {
      return arena.explanations[idx].materialize(nodeID: node)
    }
    return makeEphemeralFallbackExplanation(idx, nodeID: node)
  }

  private func makeEphemeralFallbackExplanation(
    _ idx: Int,
    nodeID: LayoutNodeID
  ) -> LayoutExplanation {
    let slot = arena.slots[idx]
    let record = ExplanationRecord(
      valid: true,
      display: slot.style.display,
      availableWidth: .nan,
      availableHeight: .nan,
      intrinsicWidth: slot.layout.width,
      intrinsicHeight: slot.layout.height,
      clampedByMinMax: false,
      flexDelta: 0,
      finalRect: slot.layout,
      flags: slot.parent == Self.noIndex ? [.isRoot] : [],
      gridColStart: 0,
      gridColSpan: 0,
      gridRowStart: 0,
      gridRowSpan: 0,
      flexLineIndex: 0
    )
    return record.materialize(nodeID: nodeID)
  }

}

extension LayoutSolver {
  internal mutating func populateExplanationOnDemand(in arena: inout LayoutArena, _ idx: Int) {
    if isCollapsedByDisplayNone(in: arena, idx) {
      arena.explanations[idx] = ExplanationRecord(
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
      return
    }

    seedExplanationFromCache(in: &arena, idx)
    let parentRaw = arena.slots[idx].parent
    if parentRaw == LayoutStore.noIndex {
      if arena.explanations[idx].valid {
        arena.explanations[idx].flags.insert(.isRoot)
      }
      return
    }

    guard let pIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: parentRaw)) else {
      return
    }
    let parentDisplay = arena.slots[pIdx].style.display
    guard parentDisplay == .flex || parentDisplay == .grid || parentDisplay == .block,
      !arena.slots[pIdx].dirty,
      arena.slots[pIdx].finalCache.valid
    else {
      return
    }

    replayParentExplanation(in: &arena, pIdx, display: parentDisplay)
  }

  private func isCollapsedByDisplayNone(in arena: borrowing LayoutArena, _ idx: Int) -> Bool {
    var cursor = UInt32(idx)
    var steps = 0
    let limit = arena.slots.count
    while cursor != LayoutStore.noIndex && steps < limit {
      let curIdx = Int(cursor)
      guard curIdx < arena.slots.count && arena.slots[curIdx].alive else {
        break
      }
      if arena.slots[curIdx].style.display == .none {
        return true
      }
      cursor = arena.slots[curIdx].parent
      steps += 1
    }
    return false
  }

  private mutating func seedExplanationFromCache(in arena: inout LayoutArena, _ idx: Int) {
    let slot = arena.slots[idx]
    guard !slot.dirty, slot.finalCache.valid else {
      return
    }
    let input = slot.finalCache.reconstructedInput(runMode: .performLayout)
    arena.recordNodeExplanation(
      idx, display: slot.style.display, input: input, result: slot.finalCache.result
    )
    arena.explanations[idx].finalRect = slot.layout
    if input.isRoot {
      arena.explanations[idx].flags.insert(.isRoot)
    }
  }

  private mutating func replayParentExplanation(
    in arena: inout LayoutArena, _ pIdx: Int, display: DisplayMode
  ) {
    let start = Int(arena.slots[pIdx].childStart)
    let count = Int(arena.slots[pIdx].childCount)
    var cachedLeaves: [UInt32: LeafMeasurement] = [:]

    replayingExplanation = true
    defer { replayingExplanation = false }

    for offset in 0..<count {
      let raw = arena.childArena[start + offset]
      guard let cIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: raw)) else { continue }
      if arena.slots[cIdx].style.display == .none {
        collapseDisplayNone(in: &arena, cIdx)
        continue
      }
      seedExplanationFromCache(in: &arena, cIdx)
      if !arena.slots[cIdx].dirty, arena.slots[cIdx].finalCache.valid {
        let cs = arena.slots[cIdx].style
        let pad = LayoutSanitize.finiteEdgesNonNegative(cs.padding)
        let border = LayoutSanitize.finiteEdgesNonNegative(cs.border)
        let fc = arena.slots[cIdx].finalCache
        let contentW = max(0, fc.resultIntrinsicW - pad.horizontal - border.horizontal)
        let contentH = max(0, fc.resultIntrinsicH - pad.vertical - border.vertical)
        let fb =
          arena.slots[cIdx].rawFirstBaseline.isFinite
          ? (arena.slots[cIdx].rawFirstBaseline - pad.top - border.top)
          : nil
        let lb =
          arena.slots[cIdx].rawLastBaseline.isFinite
          ? (arena.slots[cIdx].rawLastBaseline - pad.top - border.top)
          : nil
        cachedLeaves[raw] = LeafMeasurement(
          size: SIMD2(contentW, contentH), firstBaseline: fb, lastBaseline: lb
        )
      }
    }

    let savedStats = stats
    let parentInput = arena.slots[pIdx].finalCache.reconstructedInput(runMode: .performLayout)
    let measureLeaf: LeafMeasure = { id, _, _ in cachedLeaves[id.rawValue] ?? .zero }

    solveDepth += 1
    switch display {
    case .flex:
      _ = solveFlex(
        in: &arena, pIdx, input: parentInput, measureLeaf: measureLeaf, customContainer: nil)
    case .grid:
      _ = solveGrid(
        in: &arena, pIdx, input: parentInput, measureLeaf: measureLeaf, customContainer: nil)
    case .block:
      _ = solveBlock(
        in: &arena, pIdx, input: parentInput, measureLeaf: measureLeaf, customContainer: nil)
    case .none, .custom:
      break
    }
    solveDepth -= 1

    stats = savedStats
  }
}

extension MeasureCache {
  /// Read-only lookup used during explanation replay so clock/reference bits stay untouched.
  internal func peek(
    _ input: borrowing SolveInput,
    styleFlags: StyleCacheFlags,
    overflows: borrowing UniqueArray<MeasureCacheOverflow>
  ) -> SolveResult? {
    var mask = validMask
    guard mask != 0 else { return nil }
    while mask != 0 {
      let i = mask.trailingZeroBitCount
      mask &= mask &- 1
      if i < Self.inlineCapacity {
        if inlineEntries[i].matches(input, styleFlags: styleFlags) {
          return inlineEntries[i].result
        }
      } else if overflowIndex != LayoutStore.noIndex {
        let entry = overflows[Int(overflowIndex)].entries[i - Self.inlineCapacity]
        if entry.matches(input, styleFlags: styleFlags) {
          return entry.result
        }
      }
    }
    return nil
  }
}
