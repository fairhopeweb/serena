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
    guard let idx = liveSlotIndex(id) else {
      return
    }
    let safeMin = LayoutSanitize.finiteNonNegative(minTrack)
    let existingIdx = slots[idx].gridTemplateIndex
    if existingIdx != Self.noIndex {
      let prev = gridTemplates[Int(existingIdx)]
      if prev.autoRepeatMode == mode && prev.autoRepeatMin == safeMin
        && prev.autoRepeatMax == maxTrack
      {
        return
      }
      gridTemplates[Int(existingIdx)].autoRepeatMode = mode
      gridTemplates[Int(existingIdx)].autoRepeatMin = safeMin
      gridTemplates[Int(existingIdx)].autoRepeatMax = maxTrack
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
        gridTemplates[Int(reused)] = entry
        slots[idx].gridTemplateIndex = reused
      } else {
        let newIndex = UInt32(gridTemplates.count)
        gridTemplates.append(entry)
        slots[idx].gridTemplateIndex = newIndex
      }
    }
    markDirty(id)
  }

  internal mutating func ensureExplanationsAllocated() {
    while explanations.count < slots.count {
      explanations.append(.empty)
    }
  }

  /// Returns a diagnostic explanation for why `node` received its computed layout rect.
  ///
  /// When `recordExplanations` was `false` during `computeLayout`, lazily enables explanation
  /// recording and reconstructs the node's explanation on demand from retained caches without
  /// altering computed layout rects or cache hit counters.
  package mutating func explain(node: LayoutNodeID) -> LayoutExplanation? {
    guard let idx = liveSlotIndex(node) else {
      return nil
    }
    if recordExplanations && idx < explanations.count && explanations[idx].valid {
      return explanations[idx].materialize(nodeID: node)
    }
    guard slots[idx].hasLaidOut else {
      return nil
    }
    if !recordExplanations {
      recordExplanations = true
    } else {
      ensureExplanationsAllocated()
    }
    populateExplanationOnDemand(idx)
    if idx < explanations.count && explanations[idx].valid {
      return explanations[idx].materialize(nodeID: node)
    }
    return makeEphemeralFallbackExplanation(idx, nodeID: node)
  }

  private func makeEphemeralFallbackExplanation(
    _ idx: Int,
    nodeID: LayoutNodeID
  ) -> LayoutExplanation {
    let slot = slots[idx]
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

  private mutating func populateExplanationOnDemand(_ idx: Int) {
    if isCollapsedByDisplayNone(idx) {
      explanations[idx] = ExplanationRecord(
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

    seedExplanationFromCache(idx)
    let parentRaw = slots[idx].parent
    if parentRaw == Self.noIndex {
      if explanations[idx].valid {
        explanations[idx].flags.insert(.isRoot)
      }
      return
    }

    guard let pIdx = liveSlotIndex(LayoutNodeID(rawValue: parentRaw)) else {
      return
    }
    let parentDisplay = slots[pIdx].style.display
    guard parentDisplay == .flex || parentDisplay == .grid || parentDisplay == .block,
      !slots[pIdx].dirty,
      slots[pIdx].finalCache.valid
    else {
      return
    }

    replayParentExplanation(pIdx, display: parentDisplay)
  }

  private func isCollapsedByDisplayNone(_ idx: Int) -> Bool {
    var cursor = UInt32(idx)
    var steps = 0
    let limit = slots.count
    while cursor != Self.noIndex && steps < limit {
      let curIdx = Int(cursor)
      guard curIdx < slots.count && slots[curIdx].alive else {
        break
      }
      if slots[curIdx].style.display == .none {
        return true
      }
      cursor = slots[curIdx].parent
      steps += 1
    }
    return false
  }

  private mutating func seedExplanationFromCache(_ idx: Int) {
    let slot = slots[idx]
    guard slot.finalCache.valid else {
      return
    }
    let input = slot.finalCache.reconstructedInput(runMode: .performLayout)
    recordNodeExplanation(
      idx, display: slot.style.display, input: input, result: slot.finalCache.result
    )
    explanations[idx].finalRect = slot.layout
    if input.isRoot {
      explanations[idx].flags.insert(.isRoot)
    }
  }

  private mutating func replayParentExplanation(_ pIdx: Int, display: DisplayMode) {
    let start = Int(slots[pIdx].childStart)
    let count = Int(slots[pIdx].childCount)
    var cachedLeaves: [UInt32: LeafMeasurement] = [:]

    replayingExplanation = true
    defer { replayingExplanation = false }

    for offset in 0..<count {
      let raw = childArena[start + offset]
      guard let cIdx = liveSlotIndex(LayoutNodeID(rawValue: raw)) else { continue }
      if slots[cIdx].style.display == .none {
        collapseDisplayNone(cIdx)
        continue
      }
      seedExplanationFromCache(cIdx)
      if slots[cIdx].finalCache.valid {
        let cs = slots[cIdx].style
        let pad = LayoutSanitize.finiteEdgesNonNegative(cs.padding)
        let border = LayoutSanitize.finiteEdgesNonNegative(cs.border)
        let fc = slots[cIdx].finalCache
        let contentW = max(0, fc.resultIntrinsicW - pad.horizontal - border.horizontal)
        let contentH = max(0, fc.resultIntrinsicH - pad.vertical - border.vertical)
        let fb =
          slots[cIdx].rawFirstBaseline.isFinite
          ? (slots[cIdx].rawFirstBaseline - pad.top - border.top)
          : nil
        let lb =
          slots[cIdx].rawLastBaseline.isFinite
          ? (slots[cIdx].rawLastBaseline - pad.top - border.top)
          : nil
        cachedLeaves[raw] = LeafMeasurement(
          size: SIMD2(contentW, contentH), firstBaseline: fb, lastBaseline: lb
        )
      }
    }

    let savedHits = lastCacheHitCount
    let savedComputed = lastComputedNodeCount
    let parentInput = slots[pIdx].finalCache.reconstructedInput(runMode: .performLayout)
    let measureLeaf: LeafMeasure = { id, _, _ in cachedLeaves[id.rawValue] ?? .zero }

    solveDepth += 1
    switch display {
    case .flex:
      _ = solveFlex(pIdx, input: parentInput, measureLeaf: measureLeaf, customContainer: nil)
    case .grid:
      _ = solveGrid(pIdx, input: parentInput, measureLeaf: measureLeaf, customContainer: nil)
    case .block:
      _ = solveBlock(pIdx, input: parentInput, measureLeaf: measureLeaf, customContainer: nil)
    case .none, .custom:
      break
    }
    solveDepth -= 1

    lastCacheHitCount = savedHits
    lastComputedNodeCount = savedComputed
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
