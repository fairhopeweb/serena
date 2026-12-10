/// Internal `BitwiseCopyable` arena records, slot storage, and core node dispatch for
/// `LayoutStore`.

internal struct GridTemplateEntry: BitwiseCopyable, Sendable {
  internal var colStart: UInt32
  internal var colCount: UInt32
  internal var rowStart: UInt32
  internal var rowCount: UInt32
  internal var autoRepeatMode: GridAutoRepeatMode
  internal var autoRepeatMin: Float
  internal var autoRepeatMax: GridTrackMax
  internal var alive: Bool

  internal static var empty: GridTemplateEntry {
    GridTemplateEntry(
      colStart: 0,
      colCount: 0,
      rowStart: 0,
      rowCount: 0,
      autoRepeatMode: .none,
      autoRepeatMin: 0,
      autoRepeatMax: .fr(1),
      alive: false
    )
  }
}

internal struct RetainedSlot: BitwiseCopyable, Sendable {
  private static let flagAlive: UInt8 = 1 << 0
  private static let flagDirty: UInt8 = 1 << 1
  private static let flagHasLaidOut: UInt8 = 1 << 2

  internal var slotFlags: UInt8
  internal var styleFlags: StyleCacheFlags
  internal var parent: UInt32
  internal var style: CompactStyle
  internal var childStart: UInt32
  internal var childCount: UInt32
  internal var gridTemplateIndex: UInt32
  internal var measureCacheIndex: UInt32
  internal var layout: LayoutRect
  internal var rawFirstBaseline: Float
  internal var rawLastBaseline: Float
  internal var finalCache: CacheEntry

  internal var alive: Bool {
    get { (slotFlags & Self.flagAlive) != 0 }
    set {
      if newValue { slotFlags |= Self.flagAlive } else { slotFlags &= ~Self.flagAlive }
    }
  }

  internal var dirty: Bool {
    get { (slotFlags & Self.flagDirty) != 0 }
    set {
      if newValue { slotFlags |= Self.flagDirty } else { slotFlags &= ~Self.flagDirty }
    }
  }

  internal var hasLaidOut: Bool {
    get { (slotFlags & Self.flagHasLaidOut) != 0 }
    set {
      if newValue { slotFlags |= Self.flagHasLaidOut } else { slotFlags &= ~Self.flagHasLaidOut }
    }
  }

  internal static func make(style: CompactStyle) -> RetainedSlot {
    RetainedSlot(
      slotFlags: Self.flagAlive | Self.flagDirty,
      styleFlags: StyleCacheFlags.compute(for: style),
      parent: LayoutStore.noIndex,
      style: style,
      childStart: 0,
      childCount: 0,
      gridTemplateIndex: LayoutStore.noIndex,
      measureCacheIndex: LayoutStore.noIndex,
      layout: .zero,
      rawFirstBaseline: .nan,
      rawLastBaseline: .nan,
      finalCache: .empty
    )
  }
}

extension LayoutStore {
  internal func liveSlotIndex(_ id: LayoutNodeID) -> Int? {
    let idx = Int(id.rawValue)
    guard idx >= 0 && idx < slots.count && slots[idx].alive else {
      return nil
    }
    return idx
  }

  internal mutating func solveNode(
    _ nodeIdx: Int,
    input: borrowing SolveInput,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver? = nil
  ) -> SolveResult {
    guard solveDepth < Self.maxSolveDepth else {
      return .zero
    }
    let header = checkNodeEntry(nodeIdx, input: input)
    if header.hit {
      return header.cached
    }

    solveDepth += 1
    let result: SolveResult
    if header.display == .custom {
      result = solveCustomContainer(
        nodeIdx, input: input, measureLeaf: measureLeaf, customContainer: customContainer)
    } else if header.isLeaf {
      result = solveLeaf(nodeIdx, input: input, measureLeaf: measureLeaf)
    } else {
      switch header.display {
      case .flex:
        result = solveFlex(
          nodeIdx, input: input, measureLeaf: measureLeaf, customContainer: customContainer)
      case .grid:
        result = solveGrid(
          nodeIdx, input: input, measureLeaf: measureLeaf, customContainer: customContainer)
      case .block:
        result = solveBlock(
          nodeIdx, input: input, measureLeaf: measureLeaf, customContainer: customContainer)
      case .none, .custom:
        result = .zero
      }
    }
    solveDepth -= 1

    storeSolvedNode(nodeIdx, display: header.display, input: input, result: result)
    return result
  }

  private mutating func checkNodeEntry(
    _ nodeIdx: Int,
    input: borrowing SolveInput
  ) -> (hit: Bool, isLeaf: Bool, display: DisplayMode, cached: SolveResult) {
    let display = slots[nodeIdx].style.display
    if display == .none {
      if input.runMode == .performLayout {
        collapseDisplayNone(nodeIdx)
      }
      return (true, false, .none, .zero)
    }
    let flags = slots[nodeIdx].styleFlags
    if input.runMode == .computeSize {
      let mcIdx = slots[nodeIdx].measureCacheIndex
      if mcIdx != Self.noIndex {
        let cached: SolveResult? =
          replayingExplanation
          ? measureCaches[Int(mcIdx)].peek(
            input, styleFlags: flags, overflows: measureCacheOverflows
          )
          : measureCaches[Int(mcIdx)].lookup(
            input, styleFlags: flags, overflows: measureCacheOverflows
          )
        if let cached {
          lastCacheHitCount += 1
          return (true, false, display, cached)
        }
      }
      if !slots[nodeIdx].dirty, slots[nodeIdx].finalCache.matches(input, styleFlags: flags) {
        lastCacheHitCount += 1
        return (true, false, display, slots[nodeIdx].finalCache.result)
      }
    } else if !slots[nodeIdx].dirty, slots[nodeIdx].finalCache.matches(input, styleFlags: flags) {
      lastCacheHitCount += 1
      return (true, false, display, slots[nodeIdx].finalCache.result)
    }
    if input.runMode == .performLayout {
      lastComputedNodeCount += 1
    }
    let isLeaf = slots[nodeIdx].childCount == 0 && display != .grid && display != .custom
    return (false, isLeaf, display, .zero)
  }

  private mutating func storeSolvedNode(
    _ nodeIdx: Int,
    display: DisplayMode,
    input: borrowing SolveInput,
    result: SolveResult
  ) {
    if replayingExplanation {
      if input.runMode == .performLayout && recordExplanations {
        recordNodeExplanation(nodeIdx, display: display, input: input, result: result)
      }
      return
    }
    if input.runMode == .performLayout {
      slots[nodeIdx].dirty = false
      slots[nodeIdx].hasLaidOut = true
      slots[nodeIdx].rawFirstBaseline = result.rawFirstBaseline
      slots[nodeIdx].rawLastBaseline = result.rawLastBaseline
      slots[nodeIdx].finalCache.store(input: input, result: result)
      if recordExplanations {
        recordNodeExplanation(nodeIdx, display: display, input: input, result: result)
      }
    } else {
      let flags = slots[nodeIdx].styleFlags
      let mcIdx = ensureMeasureCache(for: nodeIdx)
      measureCaches[mcIdx].store(
        input: input,
        styleFlags: flags,
        result: result,
        overflows: &measureCacheOverflows,
        freeOverflows: &freeMeasureCacheOverflows
      )
    }
  }

  internal mutating func ensureMeasureCache(for nodeIdx: Int) -> Int {
    let existing = slots[nodeIdx].measureCacheIndex
    if existing != Self.noIndex {
      return Int(existing)
    }
    if let reused = freeMeasureCaches.popLast() {
      measureCaches[Int(reused)].invalidate()
      slots[nodeIdx].measureCacheIndex = reused
      return Int(reused)
    }
    let next = UInt32(measureCaches.count)
    measureCaches.append(.empty)
    slots[nodeIdx].measureCacheIndex = next
    return Int(next)
  }

  internal mutating func invalidateMeasureCache(for nodeIdx: Int) {
    let mcIdx = slots[nodeIdx].measureCacheIndex
    if mcIdx != Self.noIndex {
      measureCaches[Int(mcIdx)].invalidate()
    }
  }

  internal func hasMeasureCacheEntries(for nodeIdx: Int) -> Bool {
    let mcIdx = slots[nodeIdx].measureCacheIndex
    return mcIdx != Self.noIndex && measureCaches[Int(mcIdx)].validMask != 0
  }

  internal mutating func collapseDisplayNone(_ nodeIdx: Int, depth: Int = 0) {
    guard depth < Self.maxSolveDepth else {
      return
    }
    if !replayingExplanation {
      slots[nodeIdx].layout = .zero
      slots[nodeIdx].rawFirstBaseline = .nan
      slots[nodeIdx].rawLastBaseline = .nan
      slots[nodeIdx].dirty = false
      slots[nodeIdx].hasLaidOut = true
      slots[nodeIdx].finalCache.valid = false
      invalidateMeasureCache(for: nodeIdx)
    }
    if recordExplanations {
      ensureExplanationsAllocated()
      explanations[nodeIdx] = ExplanationRecord(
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

    let start = Int(slots[nodeIdx].childStart)
    let count = Int(slots[nodeIdx].childCount)
    for offset in 0..<count {
      let childRaw = childArena[start + offset]
      if let childIdx = liveSlotIndex(LayoutNodeID(rawValue: childRaw)) {
        collapseDisplayNone(childIdx, depth: depth + 1)
      }
    }
  }

  internal mutating func resetParentExplanation(
    _ nodeIdx: Int,
    selfResult: SolveResult,
    rect: LayoutRect
  ) {
    guard recordExplanations else { return }
    ensureExplanationsAllocated()
    explanations[nodeIdx].flags.subtract(ExplanationFlags.parentOwnedMask)
    explanations[nodeIdx].clampedByMinMax = selfResult.clampedByMinMax
    explanations[nodeIdx].flexDelta = 0
    explanations[nodeIdx].gridColStart = 0
    explanations[nodeIdx].gridColSpan = 0
    explanations[nodeIdx].gridRowStart = 0
    explanations[nodeIdx].gridRowSpan = 0
    explanations[nodeIdx].flexLineIndex = 0
    explanations[nodeIdx].finalRect = rect
  }

  internal mutating func recordNodeExplanation(
    _ nodeIdx: Int,
    display: DisplayMode,
    input: borrowing SolveInput,
    result: SolveResult
  ) {
    guard recordExplanations else { return }
    ensureExplanationsAllocated()
    var flags: ExplanationFlags = []
    if result.leafMeasured {
      flags.insert(.leafMeasured)
    }
    if result.aspectRatioApplied {
      flags.insert(.aspectRatioApplied)
    }
    explanations[nodeIdx] = ExplanationRecord(
      valid: true,
      display: display,
      availableWidth: input.availableWidth.definiteValue ?? .nan,
      availableHeight: input.availableHeight.definiteValue ?? .nan,
      intrinsicWidth: result.intrinsicWidth,
      intrinsicHeight: result.intrinsicHeight,
      clampedByMinMax: result.clampedByMinMax,
      flexDelta: 0,
      finalRect: LayoutRect(x: 0, y: 0, width: result.sizeX, height: result.sizeY),
      flags: flags,
      gridColStart: 0,
      gridColSpan: 0,
      gridRowStart: 0,
      gridRowSpan: 0,
      flexLineIndex: 0
    )
  }
}

extension LayoutStore {
  internal func filterValidChildren(
    _ children: [LayoutNodeID],
    for parent: LayoutNodeID
  ) -> [LayoutNodeID] {
    guard !children.isEmpty else {
      return []
    }
    if children.count <= 8 {
      return filterValidChildrenSmall(children, for: parent)
    }
    var forbidden: Set<UInt32> = [parent.rawValue]
    var ancestor = slots[Int(parent.rawValue)].parent
    var steps = 0
    let maxSteps = slots.count
    while ancestor != Self.noIndex && steps < maxSteps {
      forbidden.insert(ancestor)
      let aIdx = Int(ancestor)
      guard aIdx >= 0 && aIdx < slots.count && slots[aIdx].alive else {
        break
      }
      ancestor = slots[aIdx].parent
      steps += 1
    }

    var accepted: [LayoutNodeID] = []
    accepted.reserveCapacity(children.count)
    for child in children {
      guard liveSlotIndex(child) != nil else {
        continue
      }
      if forbidden.insert(child.rawValue).inserted {
        accepted.append(child)
      }
    }
    return accepted
  }

  private func filterValidChildrenSmall(
    _ children: [LayoutNodeID],
    for parent: LayoutNodeID
  ) -> [LayoutNodeID] {
    var accepted: [LayoutNodeID] = []
    accepted.reserveCapacity(children.count)
    for child in children {
      let raw = child.rawValue
      guard liveSlotIndex(child) != nil, raw != parent.rawValue else {
        continue
      }
      var duplicate = false
      for existing in accepted where existing.rawValue == raw {
        duplicate = true
        break
      }
      if duplicate || isAncestor(raw, of: parent.rawValue) {
        continue
      }
      accepted.append(child)
    }
    return accepted
  }

  private func isAncestor(_ candidate: UInt32, of nodeRaw: UInt32) -> Bool {
    var cursor = slots[Int(nodeRaw)].parent
    var steps = 0
    let maxSteps = slots.count
    while cursor != Self.noIndex && steps < maxSteps {
      if cursor == candidate {
        return true
      }
      let cIdx = Int(cursor)
      guard cIdx >= 0 && cIdx < slots.count && slots[cIdx].alive else {
        break
      }
      cursor = slots[cIdx].parent
      steps += 1
    }
    return false
  }

  internal mutating func detachFromOtherParent(childRaw: UInt32, newParentRaw: UInt32) {
    guard let childIdx = liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else {
      return
    }
    let oldParentRaw = slots[childIdx].parent
    guard oldParentRaw != Self.noIndex && oldParentRaw != newParentRaw else {
      return
    }
    if let oldParentIdx = liveSlotIndex(LayoutNodeID(rawValue: oldParentRaw)) {
      removeChildRaw(childRaw, fromParentIndex: oldParentIdx)
      markDirty(LayoutNodeID(rawValue: oldParentRaw))
    }
    slots[childIdx].parent = Self.noIndex
  }

  internal mutating func appendGridTracks(
    columns: [GridTrack],
    rows: [GridTrack],
    autoRepeatMode: GridAutoRepeatMode = .none,
    autoRepeatMin: Float = 0,
    autoRepeatMax: GridTrackMax = .fr(1)
  ) -> GridTemplateEntry {
    let colStart = UInt32(gridTrackArena.count)
    for track in columns {
      gridTrackArena.append(track)
    }
    let rowStart = UInt32(gridTrackArena.count)
    for track in rows {
      gridTrackArena.append(track)
    }
    return GridTemplateEntry(
      colStart: colStart,
      colCount: UInt32(columns.count),
      rowStart: rowStart,
      rowCount: UInt32(rows.count),
      autoRepeatMode: autoRepeatMode,
      autoRepeatMin: autoRepeatMin,
      autoRepeatMax: autoRepeatMax,
      alive: true
    )
  }

  internal mutating func compactGridTrackArena() {
    var compacted = UniqueArray<GridTrack>(capacity: max(16, liveGridTracks))
    for idx in 0..<gridTemplates.count where gridTemplates[idx].alive {
      let entry = gridTemplates[idx]
      let newColStart = UInt32(compacted.count)
      for offset in 0..<Int(entry.colCount) {
        compacted.append(gridTrackArena[Int(entry.colStart) + offset])
      }
      let newRowStart = UInt32(compacted.count)
      for offset in 0..<Int(entry.rowCount) {
        compacted.append(gridTrackArena[Int(entry.rowStart) + offset])
      }
      gridTemplates[idx].colStart = newColStart
      gridTemplates[idx].rowStart = newRowStart
    }
    gridTrackArena = compacted
  }

  internal func childrenMatchSlice(_ children: [LayoutNodeID], start: Int) -> Bool {
    for i in 0..<children.count {
      if childArena[start + i] != children[i].rawValue {
        return false
      }
    }
    return true
  }

  internal mutating func attachParent(_ parentRaw: UInt32, toChildRaw childRaw: UInt32) {
    guard let childIdx = liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else {
      return
    }
    slots[childIdx].parent = parentRaw
  }

  internal mutating func removeChildRaw(_ targetRaw: UInt32, fromParentIndex pIdx: Int) {
    let start = Int(slots[pIdx].childStart)
    let count = Int(slots[pIdx].childCount)
    var writeOffset = 0
    var removed = 0
    for readOffset in 0..<count {
      let childRaw = childArena[start + readOffset]
      if childRaw == targetRaw {
        removed += 1
      } else {
        childArena[start + writeOffset] = childRaw
        writeOffset += 1
      }
    }
    slots[pIdx].childCount = UInt32(writeOffset)
    liveChildLinks -= removed
  }

  internal mutating func compactChildArena() {
    var compacted = UniqueArray<UInt32>(capacity: max(16, liveChildLinks))
    for idx in 0..<slots.count where slots[idx].alive && slots[idx].childCount > 0 {
      let oldStart = Int(slots[idx].childStart)
      let count = Int(slots[idx].childCount)
      let newStart = UInt32(compacted.count)
      for offset in 0..<count {
        compacted.append(childArena[oldStart + offset])
      }
      slots[idx].childStart = newStart
    }
    childArena = compacted
  }

  internal func gridTemplateMatches(
    _ entryIdx: Int,
    columns: [GridTrack],
    rows: [GridTrack]
  ) -> Bool {
    let entry = gridTemplates[entryIdx]
    guard Int(entry.colCount) == columns.count && Int(entry.rowCount) == rows.count else {
      return false
    }
    let colStart = Int(entry.colStart)
    for i in 0..<columns.count where gridTrackArena[colStart + i] != columns[i] {
      return false
    }
    let rowStart = Int(entry.rowStart)
    for i in 0..<rows.count where gridTrackArena[rowStart + i] != rows[i] {
      return false
    }
    return true
  }
}
