/// Dense retained geometry, child and track slices, and measurement and explanation caches.
/// Solver scratch and recursion state have no place in the retained tree.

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

internal struct LayoutArena: ~Copyable, Sendable {
  internal var slots: UniqueArray<RetainedSlot>
  internal var measureCaches = UniqueArray<MeasureCache>()
  internal var freeMeasureCaches = UniqueArray<UInt32>()
  internal var measureCacheOverflows = UniqueArray<MeasureCacheOverflow>()
  internal var freeMeasureCacheOverflows = UniqueArray<UInt32>()
  internal var childArena: UniqueArray<UInt32>
  internal var gridTemplates: UniqueArray<GridTemplateEntry>
  internal var gridTrackArena: UniqueArray<GridTrack>
  internal var explanations: UniqueArray<ExplanationRecord>
  internal var recordExplanations: Bool

  init(capacity: Int, recordExplanations: Bool) {
    slots = UniqueArray(capacity: capacity)
    childArena = UniqueArray(capacity: capacity)
    gridTemplates = UniqueArray(capacity: capacity == 0 ? 0 : 4)
    gridTrackArena = UniqueArray(capacity: capacity == 0 ? 0 : 16)
    explanations = UniqueArray(capacity: recordExplanations ? capacity : 0)
    self.recordExplanations = recordExplanations
  }

  internal func liveSlotIndex(_ id: LayoutNodeID) -> Int? {
    let idx = Int(id.rawValue)
    guard idx >= 0 && idx < slots.count && slots[idx].alive else {
      return nil
    }
    return idx
  }

  internal mutating func ensureExplanationsAllocated() {
    while explanations.count < slots.count {
      explanations.append(.empty)
    }
  }

  internal mutating func ensureMeasureCache(for nodeIdx: Int) -> Int {
    let existing = slots[nodeIdx].measureCacheIndex
    if existing != LayoutStore.noIndex {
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
    if mcIdx != LayoutStore.noIndex {
      measureCaches[Int(mcIdx)].invalidate()
    }
  }

  internal func hasMeasureCacheEntries(for nodeIdx: Int) -> Bool {
    let mcIdx = slots[nodeIdx].measureCacheIndex
    return mcIdx != LayoutStore.noIndex && measureCaches[Int(mcIdx)].validMask != 0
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
    var ancestor = arena.slots[Int(parent.rawValue)].parent
    var steps = 0
    let maxSteps = arena.slots.count
    while ancestor != Self.noIndex && steps < maxSteps {
      forbidden.insert(ancestor)
      let aIdx = Int(ancestor)
      guard aIdx >= 0 && aIdx < arena.slots.count && arena.slots[aIdx].alive else {
        break
      }
      ancestor = arena.slots[aIdx].parent
      steps += 1
    }

    var accepted: [LayoutNodeID] = []
    accepted.reserveCapacity(children.count)
    for child in children {
      guard arena.liveSlotIndex(child) != nil else {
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
      guard arena.liveSlotIndex(child) != nil, raw != parent.rawValue else {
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
    var cursor = arena.slots[Int(nodeRaw)].parent
    var steps = 0
    let maxSteps = arena.slots.count
    while cursor != Self.noIndex && steps < maxSteps {
      if cursor == candidate {
        return true
      }
      let cIdx = Int(cursor)
      guard cIdx >= 0 && cIdx < arena.slots.count && arena.slots[cIdx].alive else {
        break
      }
      cursor = arena.slots[cIdx].parent
      steps += 1
    }
    return false
  }

  internal mutating func detachFromOtherParent(childRaw: UInt32, newParentRaw: UInt32) {
    guard let childIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else {
      return
    }
    let oldParentRaw = arena.slots[childIdx].parent
    guard oldParentRaw != Self.noIndex && oldParentRaw != newParentRaw else {
      return
    }
    if let oldParentIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: oldParentRaw)) {
      removeChildRaw(childRaw, fromParentIndex: oldParentIdx)
      markDirty(LayoutNodeID(rawValue: oldParentRaw))
    }
    arena.slots[childIdx].parent = Self.noIndex
  }

  internal mutating func appendGridTracks(
    columns: [GridTrack],
    rows: [GridTrack],
    autoRepeatMode: GridAutoRepeatMode = .none,
    autoRepeatMin: Float = 0,
    autoRepeatMax: GridTrackMax = .fr(1)
  ) -> GridTemplateEntry {
    let colStart = UInt32(arena.gridTrackArena.count)
    for track in columns {
      arena.gridTrackArena.append(track)
    }
    let rowStart = UInt32(arena.gridTrackArena.count)
    for track in rows {
      arena.gridTrackArena.append(track)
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
    for idx in 0..<arena.gridTemplates.count where arena.gridTemplates[idx].alive {
      let entry = arena.gridTemplates[idx]
      let newColStart = UInt32(compacted.count)
      for offset in 0..<Int(entry.colCount) {
        compacted.append(arena.gridTrackArena[Int(entry.colStart) + offset])
      }
      let newRowStart = UInt32(compacted.count)
      for offset in 0..<Int(entry.rowCount) {
        compacted.append(arena.gridTrackArena[Int(entry.rowStart) + offset])
      }
      arena.gridTemplates[idx].colStart = newColStart
      arena.gridTemplates[idx].rowStart = newRowStart
    }
    arena.gridTrackArena = compacted
  }

  internal func childrenMatchSlice(_ children: [LayoutNodeID], start: Int) -> Bool {
    for i in 0..<children.count {
      if arena.childArena[start + i] != children[i].rawValue {
        return false
      }
    }
    return true
  }

  internal mutating func attachParent(_ parentRaw: UInt32, toChildRaw childRaw: UInt32) {
    guard let childIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else {
      return
    }
    arena.slots[childIdx].parent = parentRaw
  }

  internal mutating func removeChildRaw(_ targetRaw: UInt32, fromParentIndex pIdx: Int) {
    let start = Int(arena.slots[pIdx].childStart)
    let count = Int(arena.slots[pIdx].childCount)
    var writeOffset = 0
    var removed = 0
    for readOffset in 0..<count {
      let childRaw = arena.childArena[start + readOffset]
      if childRaw == targetRaw {
        removed += 1
      } else {
        arena.childArena[start + writeOffset] = childRaw
        writeOffset += 1
      }
    }
    arena.slots[pIdx].childCount = UInt32(writeOffset)
    liveChildLinks -= removed
  }

  internal mutating func compactChildArena() {
    var compacted = UniqueArray<UInt32>(capacity: max(16, liveChildLinks))
    for idx in 0..<arena.slots.count where arena.slots[idx].alive && arena.slots[idx].childCount > 0
    {
      let oldStart = Int(arena.slots[idx].childStart)
      let count = Int(arena.slots[idx].childCount)
      let newStart = UInt32(compacted.count)
      for offset in 0..<count {
        compacted.append(arena.childArena[oldStart + offset])
      }
      arena.slots[idx].childStart = newStart
    }
    arena.childArena = compacted
  }

  internal func gridTemplateMatches(
    _ entryIdx: Int,
    columns: [GridTrack],
    rows: [GridTrack]
  ) -> Bool {
    let entry = arena.gridTemplates[entryIdx]
    guard Int(entry.colCount) == columns.count && Int(entry.rowCount) == rows.count else {
      return false
    }
    let colStart = Int(entry.colStart)
    for i in 0..<columns.count where arena.gridTrackArena[colStart + i] != columns[i] {
      return false
    }
    let rowStart = Int(entry.rowStart)
    for i in 0..<rows.count where arena.gridTrackArena[rowStart + i] != rows[i] {
      return false
    }
    return true
  }
}
