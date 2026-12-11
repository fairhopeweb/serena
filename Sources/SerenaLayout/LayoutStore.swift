/// Leaf intrinsic measurement callback invoked during layout for leaf nodes without children.
///
/// Receives `(nodeID, availableContentWidth, availableContentHeight)` and returns the intrinsic
/// content size and optional typographic baselines in points (excluding padding and border).
package typealias LeafMeasure = (LayoutNodeID, AvailableSpace, AvailableSpace) -> LeafMeasurement

/// Custom container layout solver invoked during `computeLayout` for `DisplayMode.custom` nodes.
///
/// Receives `(containerID, availableContentWidth, availableContentHeight, &driver)` and returns
/// the container's content-box `LeafMeasurement`. During `.performLayout`, the callback places
/// children directly onto the live `LayoutStore` via `driver.placeChild(...)` with full cache
/// reuse and zero ephemeral store allocations.
package typealias CustomContainerSolver = (
  LayoutNodeID, AvailableSpace, AvailableSpace, inout CustomLayoutDriver
) -> LeafMeasurement

/// Pure-Swift retained layout arena backed exclusively by Swift 6.4 `UniqueArray` buffers.
///
/// Stores dense `RetainedSlot`s, flat child slices, grid templates, incremental dirty caches,
/// solver scratch stacks, and zero-ARC explanation records with no CoW checks or ARC traffic
/// in the hot layout solvers.
package struct LayoutStore: ~Copyable, Sendable {
  internal static let noIndex: UInt32 = .max
  internal static let maxSolveDepth = 512

  internal var slots: UniqueArray<RetainedSlot>
  internal var measureCaches: UniqueArray<MeasureCache>
  internal var freeMeasureCaches: UniqueArray<UInt32>
  internal var measureCacheOverflows: UniqueArray<MeasureCacheOverflow>
  internal var freeMeasureCacheOverflows: UniqueArray<UInt32>
  internal var freeSlots: UniqueArray<UInt32>
  internal var childArena: UniqueArray<UInt32>
  internal var gridTemplates: UniqueArray<GridTemplateEntry>
  internal var freeGridTemplates: UniqueArray<UInt32>
  internal var gridTrackArena: UniqueArray<GridTrack>
  internal var explanations: UniqueArray<ExplanationRecord>

  // Stack-segmented reusable solver scratch arenas (zero heap allocations in steady state).
  internal var flexItemsScratch: UniqueArray<FlexItem>
  internal var flexLinesScratch: UniqueArray<FlexLine>
  internal var gridItemsScratch: UniqueArray<GridItemState>
  internal var gridTracksScratch: UniqueArray<GridTrackState>
  internal var gridOccupiedScratch: UniqueArray<UInt8>

  /// When `false` (default), `explanations` stays empty (`capacity == 0`) during `computeLayout`
  /// and allocates/computes lazily on demand when `explain(node:)` is called.
  package var recordExplanations: Bool {
    didSet {
      if recordExplanations {
        ensureExplanationsAllocated()
      }
    }
  }
  package private(set) var liveNodeCount: Int
  package internal(set) var lastCacheHitCount: Int
  package internal(set) var lastComputedNodeCount: Int
  internal var liveChildLinks: Int
  internal var liveGridTracks: Int
  internal var solveDepth: Int
  internal var replayingExplanation: Bool

  /// Number of allocated `ExplanationRecord` entries currently stored (`0` while lazy).
  package var explanationCount: Int {
    explanations.count
  }

  /// Capacity of the backing `explanations` buffer (`0` until explanations are requested).
  package var explanationCapacity: Int {
    explanations.capacity
  }

  /// Estimated total retained heap bytes across `LayoutStore` arena buffers.
  package var estimatedArenaBytes: UInt64 {
    let slotBytes = UInt64(slots.capacity) &* UInt64(MemoryLayout<RetainedSlot>.stride)
    let cacheBytes =
      UInt64(measureCaches.capacity) &* UInt64(MemoryLayout<MeasureCache>.stride)
      &+ UInt64(measureCacheOverflows.capacity) &* UInt64(MemoryLayout<MeasureCacheOverflow>.stride)
    let childBytes = UInt64(childArena.capacity) &* UInt64(MemoryLayout<UInt32>.stride)
    let expBytes = UInt64(explanations.capacity) &* UInt64(MemoryLayout<ExplanationRecord>.stride)
    let gridBytes =
      UInt64(gridTemplates.capacity) &* UInt64(MemoryLayout<GridTemplateEntry>.stride)
      &+ UInt64(gridTrackArena.capacity) &* UInt64(MemoryLayout<GridTrack>.stride)
    return slotBytes &+ cacheBytes &+ childBytes &+ expBytes &+ gridBytes
  }

  package init(capacity: Int = 32, recordExplanations: Bool = false) {
    let cap = max(4, capacity)
    self.slots = UniqueArray<RetainedSlot>(capacity: cap)
    self.measureCaches = UniqueArray<MeasureCache>()
    self.freeMeasureCaches = UniqueArray<UInt32>()
    self.measureCacheOverflows = UniqueArray<MeasureCacheOverflow>()
    self.freeMeasureCacheOverflows = UniqueArray<UInt32>()
    self.freeSlots = UniqueArray<UInt32>(capacity: 8)
    self.childArena = UniqueArray<UInt32>(capacity: cap)
    self.gridTemplates = UniqueArray<GridTemplateEntry>(capacity: 4)
    self.freeGridTemplates = UniqueArray<UInt32>(capacity: 4)
    self.gridTrackArena = UniqueArray<GridTrack>(capacity: 16)
    self.explanations =
      recordExplanations
      ? UniqueArray<ExplanationRecord>(capacity: cap)
      : UniqueArray<ExplanationRecord>()
    self.flexItemsScratch = UniqueArray<FlexItem>(capacity: 32)
    self.flexLinesScratch = UniqueArray<FlexLine>(capacity: 8)
    self.gridItemsScratch = UniqueArray<GridItemState>(capacity: 32)
    self.gridTracksScratch = UniqueArray<GridTrackState>(capacity: 16)
    self.gridOccupiedScratch = UniqueArray<UInt8>(capacity: 64)
    self.recordExplanations = recordExplanations
    self.liveNodeCount = 0
    self.lastCacheHitCount = 0
    self.lastComputedNodeCount = 0
    self.liveChildLinks = 0
    self.liveGridTracks = 0
    self.solveDepth = 0
    self.replayingExplanation = false
  }

  /// Zero-allocation empty sentinel used only for ownership swaps into `CustomLayoutDriver`.
  internal init(emptySentinel: ()) {
    self.slots = UniqueArray<RetainedSlot>()
    self.measureCaches = UniqueArray<MeasureCache>()
    self.freeMeasureCaches = UniqueArray<UInt32>()
    self.measureCacheOverflows = UniqueArray<MeasureCacheOverflow>()
    self.freeMeasureCacheOverflows = UniqueArray<UInt32>()
    self.freeSlots = UniqueArray<UInt32>()
    self.childArena = UniqueArray<UInt32>()
    self.gridTemplates = UniqueArray<GridTemplateEntry>()
    self.freeGridTemplates = UniqueArray<UInt32>()
    self.gridTrackArena = UniqueArray<GridTrack>()
    self.explanations = UniqueArray<ExplanationRecord>()
    self.flexItemsScratch = UniqueArray<FlexItem>()
    self.flexLinesScratch = UniqueArray<FlexLine>()
    self.gridItemsScratch = UniqueArray<GridItemState>()
    self.gridTracksScratch = UniqueArray<GridTrackState>()
    self.gridOccupiedScratch = UniqueArray<UInt8>()
    self.recordExplanations = false
    self.liveNodeCount = 0
    self.lastCacheHitCount = 0
    self.lastComputedNodeCount = 0
    self.liveChildLinks = 0
    self.liveGridTracks = 0
    self.solveDepth = 0
    self.replayingExplanation = false
  }

  /// Adds a new layout node with the given style and returns its dense `LayoutNodeID`.
  package mutating func addNode(style: CompactStyle = CompactStyle()) -> LayoutNodeID {
    liveNodeCount += 1
    if let reused = freeSlots.popLast() {
      let idx = Int(reused)
      slots[idx] = RetainedSlot.make(style: style)
      if recordExplanations {
        ensureExplanationsAllocated()
        explanations[idx] = .empty
      }
      return LayoutNodeID(rawValue: reused)
    }
    let raw = UInt32(slots.count)
    slots.append(RetainedSlot.make(style: style))
    if recordExplanations {
      ensureExplanationsAllocated()
    }
    return LayoutNodeID(rawValue: raw)
  }

  /// Updates the style of `id`. Skips dirtying if the new style equals the stored style.
  package mutating func setStyle(_ style: CompactStyle, for id: LayoutNodeID) {
    guard let idx = liveSlotIndex(id) else {
      return
    }
    if slots[idx].style == style {
      return
    }
    slots[idx].style = style
    slots[idx].styleFlags = StyleCacheFlags.compute(for: style)
    markDirty(id)
  }

  /// Returns the current style of `id`, or `nil` if the node does not exist.
  package func style(of id: LayoutNodeID) -> CompactStyle? {
    guard let idx = liveSlotIndex(id) else {
      return nil
    }
    return slots[idx].style
  }
}

extension LayoutStore {
  /// Replaces the ordered child list of `parent`, propagating dirty state only on changes.
  ///
  /// Invalid/dead node IDs, duplicates, self-parenting, and ancestor cycles are filtered out.
  /// Reparenting a child detaches it from its previous live parent and marks that parent dirty.
  package mutating func setChildren(_ children: [LayoutNodeID], for parent: LayoutNodeID) {
    guard let pIdx = liveSlotIndex(parent) else {
      return
    }
    let filtered = filterValidChildren(children, for: parent)
    let oldStart = Int(slots[pIdx].childStart)
    let oldCount = Int(slots[pIdx].childCount)
    if oldCount == filtered.count && childrenMatchSlice(filtered, start: oldStart) {
      return
    }

    for offset in 0..<oldCount {
      let oldChildRaw = childArena[oldStart + offset]
      if let oldChildIdx = liveSlotIndex(LayoutNodeID(rawValue: oldChildRaw)),
        slots[oldChildIdx].parent == parent.rawValue
      {
        slots[oldChildIdx].parent = Self.noIndex
      }
    }
    liveChildLinks -= oldCount

    for child in filtered {
      detachFromOtherParent(childRaw: child.rawValue, newParentRaw: parent.rawValue)
    }

    let newCount = filtered.count
    if newCount == 0 {
      slots[pIdx].childCount = 0
    } else if newCount <= oldCount {
      for i in 0..<newCount {
        let childRaw = filtered[i].rawValue
        childArena[oldStart + i] = childRaw
        attachParent(parent.rawValue, toChildRaw: childRaw)
      }
      slots[pIdx].childCount = UInt32(newCount)
    } else {
      let newStart = UInt32(childArena.count)
      for i in 0..<newCount {
        let childRaw = filtered[i].rawValue
        childArena.append(childRaw)
        attachParent(parent.rawValue, toChildRaw: childRaw)
      }
      slots[pIdx].childStart = newStart
      slots[pIdx].childCount = UInt32(newCount)
    }
    liveChildLinks += newCount

    if childArena.count > max(256, liveChildLinks * 4) {
      compactChildArena()
    }
    markDirty(parent)
  }

  /// Sets explicit CSS Grid column and row track templates for `id`.
  package mutating func setGridTemplate(
    columns: [GridTrack],
    rows: [GridTrack] = [],
    for id: LayoutNodeID
  ) {
    guard let idx = liveSlotIndex(id) else {
      return
    }
    let existingIdx = slots[idx].gridTemplateIndex
    if existingIdx != Self.noIndex
      && gridTemplateMatches(Int(existingIdx), columns: columns, rows: rows)
    {
      return
    }

    let newTrackTotal = columns.count + rows.count
    let entry: GridTemplateEntry
    if existingIdx != Self.noIndex {
      let prev = gridTemplates[Int(existingIdx)]
      let prevTotal = Int(prev.colCount) + Int(prev.rowCount)
      liveGridTracks -= prevTotal
      if newTrackTotal <= prevTotal {
        let base = Int(prev.colStart)
        for i in 0..<columns.count {
          gridTrackArena[base + i] = columns[i]
        }
        for i in 0..<rows.count {
          gridTrackArena[base + columns.count + i] = rows[i]
        }
        entry = GridTemplateEntry(
          colStart: prev.colStart,
          colCount: UInt32(columns.count),
          rowStart: prev.colStart + UInt32(columns.count),
          rowCount: UInt32(rows.count),
          autoRepeatMode: prev.autoRepeatMode,
          autoRepeatMin: prev.autoRepeatMin,
          autoRepeatMax: prev.autoRepeatMax,
          alive: true
        )
      } else {
        entry = appendGridTracks(
          columns: columns,
          rows: rows,
          autoRepeatMode: prev.autoRepeatMode,
          autoRepeatMin: prev.autoRepeatMin,
          autoRepeatMax: prev.autoRepeatMax
        )
      }
      gridTemplates[Int(existingIdx)] = entry
    } else {
      entry = appendGridTracks(columns: columns, rows: rows)
      if let reused = freeGridTemplates.popLast() {
        gridTemplates[Int(reused)] = entry
        slots[idx].gridTemplateIndex = reused
      } else {
        let newIndex = UInt32(gridTemplates.count)
        gridTemplates.append(entry)
        slots[idx].gridTemplateIndex = newIndex
      }
    }

    liveGridTracks += newTrackTotal
    if gridTrackArena.count > max(256, liveGridTracks * 4) {
      compactGridTrackArena()
    }
    markDirty(id)
  }

  /// Removes `id` from its parent, detaches its children, and recycles its slot.
  package mutating func removeNode(_ id: LayoutNodeID) {
    guard let idx = liveSlotIndex(id) else {
      return
    }
    detachNodeFromParentAndChildren(id, idx: idx)
    recycleNodeResources(idx)

    slots[idx].alive = false
    slots[idx].dirty = true
    slots[idx].hasLaidOut = false
    slots[idx].parent = Self.noIndex
    slots[idx].childCount = 0
    slots[idx].gridTemplateIndex = Self.noIndex
    slots[idx].layout = .zero
    slots[idx].rawFirstBaseline = .nan
    slots[idx].rawLastBaseline = .nan
    slots[idx].finalCache.valid = false
    if idx < explanations.count {
      explanations[idx] = .empty
    }
    freeSlots.append(id.rawValue)
    liveNodeCount -= 1
  }

  private mutating func detachNodeFromParentAndChildren(_ id: LayoutNodeID, idx: Int) {
    let parentRaw = slots[idx].parent
    if parentRaw != Self.noIndex, let pIdx = liveSlotIndex(LayoutNodeID(rawValue: parentRaw)) {
      removeChildRaw(id.rawValue, fromParentIndex: pIdx)
      markDirty(LayoutNodeID(rawValue: parentRaw))
    }
    let cStart = Int(slots[idx].childStart)
    let cCount = Int(slots[idx].childCount)
    for offset in 0..<cCount {
      let cRaw = childArena[cStart + offset]
      if let cIdx = liveSlotIndex(LayoutNodeID(rawValue: cRaw)),
        slots[cIdx].parent == id.rawValue
      {
        slots[cIdx].parent = Self.noIndex
      }
    }
    liveChildLinks -= cCount
  }

  private mutating func recycleNodeResources(_ idx: Int) {
    let tmplIdx = slots[idx].gridTemplateIndex
    if tmplIdx != Self.noIndex {
      let prev = gridTemplates[Int(tmplIdx)]
      liveGridTracks -= Int(prev.colCount) + Int(prev.rowCount)
      gridTemplates[Int(tmplIdx)].alive = false
      freeGridTemplates.append(tmplIdx)
    }
    let mcIdx = slots[idx].measureCacheIndex
    if mcIdx != Self.noIndex {
      let ovIdx = measureCaches[Int(mcIdx)].overflowIndex
      if ovIdx != Self.noIndex {
        freeMeasureCacheOverflows.append(ovIdx)
        measureCaches[Int(mcIdx)].overflowIndex = Self.noIndex
      }
      measureCaches[Int(mcIdx)].invalidate()
      freeMeasureCaches.append(mcIdx)
      slots[idx].measureCacheIndex = Self.noIndex
    }
  }

  /// Marks `id` and all of its ancestors dirty, invalidating their layout caches.
  package mutating func markDirty(_ id: LayoutNodeID) {
    var current = id.rawValue
    var steps = 0
    let maxSteps = slots.count
    while current != Self.noIndex && steps < maxSteps {
      let idx = Int(current)
      guard idx < slots.count && slots[idx].alive else {
        break
      }
      let parent = slots[idx].parent
      if steps > 0
        && slots[idx].dirty
        && !slots[idx].finalCache.valid
        && !hasMeasureCacheEntries(for: idx)
        && (parent == Self.noIndex
          || (Int(parent) < slots.count && slots[Int(parent)].alive && slots[Int(parent)].dirty))
      {
        break
      }
      slots[idx].dirty = true
      slots[idx].finalCache.valid = false
      invalidateMeasureCache(for: idx)
      current = parent
      steps += 1
    }
  }

  /// Returns whether `id` currently requires re-layout.
  package func isDirty(_ id: LayoutNodeID) -> Bool {
    guard let idx = liveSlotIndex(id) else {
      return false
    }
    return slots[idx].dirty
  }
}

extension LayoutStore {
  /// Computes layout for the tree rooted at `root` within `(availableWidth, availableHeight)`.
  package mutating func computeLayout(
    root: LayoutNodeID,
    availableWidth: Float,
    availableHeight: Float,
    measureLeaf: LeafMeasure = { _, _, _ in .zero },
    customContainer: CustomContainerSolver? = nil
  ) {
    guard let rootIdx = liveSlotIndex(root) else {
      return
    }
    lastCacheHitCount = 0
    lastComputedNodeCount = 0

    let availW: AvailableSpace =
      availableWidth.isFinite ? .definite(max(0, availableWidth)) : .maxContent
    let availH: AvailableSpace =
      availableHeight.isFinite ? .definite(max(0, availableHeight)) : .maxContent
    let parentInnerW: Float? = availableWidth.isFinite ? max(0, availableWidth) : nil
    let parentInnerH: Float? = availableHeight.isFinite ? max(0, availableHeight) : nil
    let style = slots[rootIdx].style

    if style.display == .none {
      collapseDisplayNone(rootIdx)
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

    let result = solveNode(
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
    slots[rootIdx].layout = rootRect
    if recordExplanations {
      resetParentExplanation(rootIdx, selfResult: result, rect: rootRect)
      explanations[rootIdx].flags.insert(.isRoot)
    }
  }

  /// Visits each live direct child of `id` in order with zero heap allocation.
  package func forEachChild(of id: LayoutNodeID, _ body: (LayoutNodeID) -> Void) {
    guard let idx = liveSlotIndex(id) else { return }
    let start = Int(slots[idx].childStart)
    let count = Int(slots[idx].childCount)
    for offset in 0..<count {
      let raw = childArena[start + offset]
      if liveSlotIndex(LayoutNodeID(rawValue: raw)) != nil {
        body(LayoutNodeID(rawValue: raw))
      }
    }
  }

  /// Returns the computed rect of `id` relative to its parent's border box.
  package func layout(of id: LayoutNodeID) -> LayoutRect {
    guard let idx = liveSlotIndex(id) else {
      return .zero
    }
    return slots[idx].layout
  }

  /// Returns the computed rect of `id` with its origin accumulated from the tree root.
  package func absoluteLayout(of id: LayoutNodeID) -> LayoutRect {
    guard let idx = liveSlotIndex(id) else {
      return .zero
    }
    let rect = slots[idx].layout
    var absX = rect.x
    var absY = rect.y
    var current = slots[idx].parent
    var steps = 0
    let maxSteps = slots.count
    while current != Self.noIndex && steps < maxSteps {
      let pIdx = Int(current)
      guard pIdx < slots.count && slots[pIdx].alive else {
        break
      }
      absX += slots[pIdx].layout.x
      absY += slots[pIdx].layout.y
      current = slots[pIdx].parent
      steps += 1
    }
    return LayoutRect(x: absX, y: absY, width: rect.width, height: rect.height)
  }

  /// Returns the computed first text baseline of `id` relative to its border-box top, if any.
  package func firstBaseline(of id: LayoutNodeID) -> Float? {
    guard let idx = liveSlotIndex(id) else {
      return nil
    }
    let value = slots[idx].rawFirstBaseline
    return value.isFinite ? value : nil
  }

  /// Returns the computed last text baseline of `id` relative to its border-box top, if any.
  package func lastBaseline(of id: LayoutNodeID) -> Float? {
    guard let idx = liveSlotIndex(id) else {
      return nil
    }
    let value = slots[idx].rawLastBaseline
    return value.isFinite ? value : nil
  }
}
