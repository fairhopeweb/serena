/// Internal `BitwiseCopyable` arena records, cache entries, and core node dispatch for
/// `LayoutStore`.

internal enum RunMode: UInt8, BitwiseCopyable, Sendable, Equatable {
  case computeSize = 0
  case performLayout = 1
}

internal struct SolveInput: BitwiseCopyable, Sendable {
  internal var knownWidth: Float?
  internal var knownHeight: Float?
  internal var availableWidth: Float?
  internal var availableHeight: Float?
  internal var parentInnerWidth: Float?
  internal var parentInnerHeight: Float?
  internal var runMode: RunMode
  internal var isRoot: Bool
}

internal struct SolveResult: BitwiseCopyable, Sendable {
  internal var size: SIMD2<Float>
  internal var intrinsicSize: SIMD2<Float>
  internal var clampedByMinMax: Bool
  internal var aspectRatioApplied: Bool
  internal var leafMeasured: Bool

  internal static var zero: SolveResult {
    SolveResult(
      size: .zero,
      intrinsicSize: .zero,
      clampedByMinMax: false,
      aspectRatioApplied: false,
      leafMeasured: false
    )
  }
}

internal struct CacheEntry: BitwiseCopyable, Sendable {
  internal var valid: Bool
  internal var knownWidth: Float
  internal var knownHeight: Float
  internal var availableWidth: Float
  internal var availableHeight: Float
  internal var parentInnerWidth: Float
  internal var parentInnerHeight: Float
  internal var isRoot: Bool
  internal var result: SolveResult

  internal static var empty: CacheEntry {
    CacheEntry(
      valid: false,
      knownWidth: .nan,
      knownHeight: .nan,
      availableWidth: .nan,
      availableHeight: .nan,
      parentInnerWidth: .nan,
      parentInnerHeight: .nan,
      isRoot: false,
      result: .zero
    )
  }

  internal func matches(_ input: SolveInput) -> Bool {
    guard valid && isRoot == input.isRoot else {
      return false
    }
    return Self.matchOptional(knownWidth, input.knownWidth)
      && Self.matchOptional(knownHeight, input.knownHeight)
      && Self.matchOptional(availableWidth, input.availableWidth)
      && Self.matchOptional(availableHeight, input.availableHeight)
      && Self.matchOptional(parentInnerWidth, input.parentInnerWidth)
      && Self.matchOptional(parentInnerHeight, input.parentInnerHeight)
  }

  internal mutating func store(input: SolveInput, result: SolveResult) {
    guard Self.areOptionalInputsFinite(input) else {
      valid = false
      return
    }
    valid = true
    knownWidth = input.knownWidth ?? .nan
    knownHeight = input.knownHeight ?? .nan
    availableWidth = input.availableWidth ?? .nan
    availableHeight = input.availableHeight ?? .nan
    parentInnerWidth = input.parentInnerWidth ?? .nan
    parentInnerHeight = input.parentInnerHeight ?? .nan
    isRoot = input.isRoot
    self.result = result
  }

  private static func areOptionalInputsFinite(_ input: SolveInput) -> Bool {
    isOptionalFinite(input.knownWidth)
      && isOptionalFinite(input.knownHeight)
      && isOptionalFinite(input.availableWidth)
      && isOptionalFinite(input.availableHeight)
      && isOptionalFinite(input.parentInnerWidth)
      && isOptionalFinite(input.parentInnerHeight)
  }

  private static func isOptionalFinite(_ value: Float?) -> Bool {
    guard let value else { return true }
    return value.isFinite
  }

  private static func matchOptional(_ cached: Float, _ incoming: Float?) -> Bool {
    switch incoming {
    case .none:
      return cached.isNaN
    case .some(let value):
      return value.isFinite && !cached.isNaN && cached == value
    }
  }
}

/// Fixed 4-slot inline cache ring preventing multi-probe Flex/Grid `computeSize` thrashing
/// with zero heap allocations and full `BitwiseCopyable` layout.
internal struct MeasureCacheRing: BitwiseCopyable, Sendable {
  internal var entries: InlineArray<4, CacheEntry>
  internal var nextSlot: UInt8

  internal static var empty: Self {
    Self(entries: InlineArray(repeating: .empty), nextSlot: 0)
  }

  internal func lookup(_ input: SolveInput) -> SolveResult? {
    if entries[0].matches(input) { return entries[0].result }
    if entries[1].matches(input) { return entries[1].result }
    if entries[2].matches(input) { return entries[2].result }
    if entries[3].matches(input) { return entries[3].result }
    return nil
  }

  internal mutating func store(input: SolveInput, result: SolveResult) {
    if !entries[0].valid || entries[0].matches(input) {
      entries[0].store(input: input, result: result)
      return
    }
    if !entries[1].valid || entries[1].matches(input) {
      entries[1].store(input: input, result: result)
      return
    }
    if !entries[2].valid || entries[2].matches(input) {
      entries[2].store(input: input, result: result)
      return
    }
    if !entries[3].valid || entries[3].matches(input) {
      entries[3].store(input: input, result: result)
      return
    }
    let slot = Int(nextSlot & 3)
    entries[slot].store(input: input, result: result)
    nextSlot &+= 1
  }

  internal mutating func invalidate() {
    entries[0].valid = false
    entries[1].valid = false
    entries[2].valid = false
    entries[3].valid = false
    nextSlot = 0
  }
}

internal struct GridTemplateEntry: BitwiseCopyable, Sendable {
  internal var colStart: UInt32
  internal var colCount: UInt32
  internal var rowStart: UInt32
  internal var rowCount: UInt32
  internal var alive: Bool

  internal static var empty: GridTemplateEntry {
    GridTemplateEntry(colStart: 0, colCount: 0, rowStart: 0, rowCount: 0, alive: false)
  }
}

internal struct RetainedSlot: BitwiseCopyable, Sendable {
  internal var alive: Bool
  internal var dirty: Bool
  internal var parent: UInt32
  internal var style: CompactStyle
  internal var childStart: UInt32
  internal var childCount: UInt32
  internal var gridTemplateIndex: UInt32
  internal var layout: LayoutRect
  internal var finalCache: CacheEntry
  internal var measureCache: MeasureCacheRing

  internal static func make(style: CompactStyle) -> RetainedSlot {
    RetainedSlot(
      alive: true,
      dirty: true,
      parent: LayoutStore.noIndex,
      style: style,
      childStart: 0,
      childCount: 0,
      gridTemplateIndex: LayoutStore.noIndex,
      layout: .zero,
      finalCache: .empty,
      measureCache: .empty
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
    input: SolveInput,
    measureLeaf: LeafMeasure
  ) -> SolveResult {
    guard solveDepth < Self.maxSolveDepth else {
      return .zero
    }
    let style = slots[nodeIdx].style
    if style.display == .none {
      if input.runMode == .performLayout {
        collapseDisplayNone(nodeIdx)
      }
      return .zero
    }

    if input.runMode == .computeSize {
      if let cached = slots[nodeIdx].measureCache.lookup(input) {
        lastCacheHitCount += 1
        return cached
      }
      if !slots[nodeIdx].dirty && slots[nodeIdx].finalCache.matches(input) {
        lastCacheHitCount += 1
        return slots[nodeIdx].finalCache.result
      }
    } else if !slots[nodeIdx].dirty && slots[nodeIdx].finalCache.matches(input) {
      lastCacheHitCount += 1
      return slots[nodeIdx].finalCache.result
    }

    if input.runMode == .performLayout {
      lastComputedNodeCount += 1
    }

    solveDepth += 1
    let result: SolveResult
    let isLeaf = slots[nodeIdx].childCount == 0 && style.display != .grid
    if isLeaf {
      result = solveLeaf(nodeIdx, input: input, measureLeaf: measureLeaf)
    } else {
      switch style.display {
      case .flex:
        result = solveFlex(nodeIdx, input: input, measureLeaf: measureLeaf)
      case .grid:
        result = solveGrid(nodeIdx, input: input, measureLeaf: measureLeaf)
      case .block:
        result = solveBlock(nodeIdx, input: input, measureLeaf: measureLeaf)
      case .none:
        result = .zero
      }
    }
    solveDepth -= 1

    if input.runMode == .performLayout {
      slots[nodeIdx].dirty = false
      slots[nodeIdx].finalCache.store(input: input, result: result)
      recordNodeExplanation(nodeIdx, style: style, input: input, result: result)
    } else {
      slots[nodeIdx].measureCache.store(input: input, result: result)
    }
    return result
  }

  internal mutating func collapseDisplayNone(_ nodeIdx: Int, depth: Int = 0) {
    guard depth < Self.maxSolveDepth else {
      return
    }
    slots[nodeIdx].layout = .zero
    slots[nodeIdx].dirty = false
    slots[nodeIdx].finalCache.valid = false
    slots[nodeIdx].measureCache.invalidate()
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
    style: CompactStyle,
    input: SolveInput,
    result: SolveResult
  ) {
    var flags: ExplanationFlags = []
    if result.leafMeasured {
      flags.insert(.leafMeasured)
    }
    if result.aspectRatioApplied {
      flags.insert(.aspectRatioApplied)
    }
    explanations[nodeIdx] = ExplanationRecord(
      valid: true,
      display: style.display,
      availableWidth: input.availableWidth ?? .nan,
      availableHeight: input.availableHeight ?? .nan,
      intrinsicWidth: result.intrinsicSize.x,
      intrinsicHeight: result.intrinsicSize.y,
      clampedByMinMax: result.clampedByMinMax,
      flexDelta: 0,
      finalRect: LayoutRect(x: 0, y: 0, width: result.size.x, height: result.size.y),
      flags: flags,
      gridColStart: 0,
      gridColSpan: 0,
      gridRowStart: 0,
      gridRowSpan: 0,
      flexLineIndex: 0
    )
  }

  internal func filterValidChildren(
    _ children: [LayoutNodeID],
    for parent: LayoutNodeID
  ) -> [LayoutNodeID] {
    guard !children.isEmpty else {
      return []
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
    rows: [GridTrack]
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
