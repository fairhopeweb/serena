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

/// Owns node lifetimes, topology mutation, dirty propagation, and the retained layout baseline.
/// The solver receives only the arena, never the free lists for nodes or grid templates.
package struct LayoutStore: ~Copyable, Sendable {
  internal static let noIndex: UInt32 = .max

  internal var arena: LayoutArena
  internal var solver = LayoutSolver()
  private var pending: LayoutInvalidation = .root
  internal var freeSlots = UniqueArray<UInt32>(capacity: 8)
  internal var freeGridTemplates = UniqueArray<UInt32>(capacity: 4)
  internal var liveChildLinks = 0
  internal var liveGridTracks = 0
  package private(set) var liveNodeCount = 0

  package var lastLayoutStats: LayoutPassStats { solver.stats }
  package var lastCacheHitCount: Int { solver.stats.cacheHits }
  package var lastComputedNodeCount: Int { solver.stats.computedNodes }

  /// Enables diagnostic records lazily. Normal solves do not allocate explanation storage.
  package var recordExplanations: Bool {
    get { arena.recordExplanations }
    set {
      arena.recordExplanations = newValue
      if newValue { arena.ensureExplanationsAllocated() }
    }
  }

  /// Number of allocated `ExplanationRecord` entries currently stored (`0` while lazy).
  package var explanationCount: Int {
    arena.explanations.count
  }

  /// Capacity of the backing `explanations` buffer (`0` until explanations are requested).
  package var explanationCapacity: Int {
    arena.explanations.capacity
  }

  /// Estimated total retained heap bytes across `LayoutStore` arena buffers.
  package var estimatedArenaBytes: UInt64 {
    let slotBytes = UInt64(arena.slots.capacity) &* UInt64(MemoryLayout<RetainedSlot>.stride)
    let cacheBytes =
      UInt64(arena.measureCaches.capacity) &* UInt64(MemoryLayout<MeasureCache>.stride)
      &+ UInt64(arena.measureCacheOverflows.capacity)
      &* UInt64(MemoryLayout<MeasureCacheOverflow>.stride)
    let childBytes = UInt64(arena.childArena.capacity) &* UInt64(MemoryLayout<UInt32>.stride)
    let expBytes =
      UInt64(arena.explanations.capacity) &* UInt64(MemoryLayout<ExplanationRecord>.stride)
    let gridBytes =
      UInt64(arena.gridTemplates.capacity) &* UInt64(MemoryLayout<GridTemplateEntry>.stride)
      &+ UInt64(arena.gridTrackArena.capacity) &* UInt64(MemoryLayout<GridTrack>.stride)
    return slotBytes &+ cacheBytes &+ childBytes &+ expBytes &+ gridBytes
  }

  package init(capacity: Int = 32, recordExplanations: Bool = false) {
    arena = LayoutArena(capacity: max(4, capacity), recordExplanations: recordExplanations)
  }

  /// Adds a new layout node with the given style and returns its dense `LayoutNodeID`.
  package mutating func addNode(style: CompactStyle = CompactStyle()) -> LayoutNodeID {
    pending = .root
    liveNodeCount += 1
    if let reused = freeSlots.popLast() {
      let idx = Int(reused)
      arena.slots[idx] = RetainedSlot.make(style: style)
      if arena.recordExplanations {
        arena.ensureExplanationsAllocated()
        arena.explanations[idx] = .empty
      }
      return LayoutNodeID(rawValue: reused)
    }
    let raw = UInt32(arena.slots.count)
    arena.slots.append(RetainedSlot.make(style: style))
    if arena.recordExplanations {
      arena.ensureExplanationsAllocated()
    }
    return LayoutNodeID(rawValue: raw)
  }

  /// Updates the style of `id`. Skips dirtying if the new style equals the stored style.
  package mutating func setStyle(_ style: CompactStyle, for id: LayoutNodeID) {
    guard let idx = arena.liveSlotIndex(id) else {
      return
    }
    if arena.slots[idx].style == style {
      return
    }
    arena.slots[idx].style = style
    arena.slots[idx].styleFlags = StyleCacheFlags.compute(for: style)
    markDirty(id)
  }

  /// Returns the current style of `id`, or `nil` if the node does not exist.
  package func style(of id: LayoutNodeID) -> CompactStyle? {
    guard let idx = arena.liveSlotIndex(id) else {
      return nil
    }
    return arena.slots[idx].style
  }
}

extension LayoutStore {
  /// Replaces the ordered child list of `parent`, propagating dirty state only on changes.
  ///
  /// Invalid/dead node IDs, duplicates, self-parenting, and ancestor cycles are filtered out.
  /// Reparenting a child detaches it from its previous live parent and marks that parent dirty.
  package mutating func setChildren(_ children: [LayoutNodeID], for parent: LayoutNodeID) {
    guard let pIdx = arena.liveSlotIndex(parent) else {
      return
    }
    let filtered = filterValidChildren(children, for: parent)
    if filtered.count != children.count { pending = .root }
    let oldStart = Int(arena.slots[pIdx].childStart)
    let oldCount = Int(arena.slots[pIdx].childCount)
    if oldCount == filtered.count && childrenMatchSlice(filtered, start: oldStart) {
      return
    }

    pending = .root
    for offset in 0..<oldCount {
      let oldChildRaw = arena.childArena[oldStart + offset]
      if let oldChildIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: oldChildRaw)),
        arena.slots[oldChildIdx].parent == parent.rawValue
      {
        arena.slots[oldChildIdx].parent = Self.noIndex
      }
    }
    liveChildLinks -= oldCount

    for child in filtered {
      detachFromOtherParent(childRaw: child.rawValue, newParentRaw: parent.rawValue)
    }

    let newCount = filtered.count
    if newCount == 0 {
      arena.slots[pIdx].childCount = 0
    } else if newCount <= oldCount {
      for i in 0..<newCount {
        let childRaw = filtered[i].rawValue
        arena.childArena[oldStart + i] = childRaw
        attachParent(parent.rawValue, toChildRaw: childRaw)
      }
      arena.slots[pIdx].childCount = UInt32(newCount)
    } else {
      let newStart = UInt32(arena.childArena.count)
      for i in 0..<newCount {
        let childRaw = filtered[i].rawValue
        arena.childArena.append(childRaw)
        attachParent(parent.rawValue, toChildRaw: childRaw)
      }
      arena.slots[pIdx].childStart = newStart
      arena.slots[pIdx].childCount = UInt32(newCount)
    }
    liveChildLinks += newCount

    if arena.childArena.count > max(256, liveChildLinks * 4) {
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
    guard let idx = arena.liveSlotIndex(id) else {
      return
    }
    let existingIdx = arena.slots[idx].gridTemplateIndex
    if existingIdx != Self.noIndex
      && gridTemplateMatches(Int(existingIdx), columns: columns, rows: rows)
    {
      return
    }

    let newTrackTotal = columns.count + rows.count
    let entry: GridTemplateEntry
    if existingIdx != Self.noIndex {
      let prev = arena.gridTemplates[Int(existingIdx)]
      let prevTotal = Int(prev.colCount) + Int(prev.rowCount)
      liveGridTracks -= prevTotal
      if newTrackTotal <= prevTotal {
        let base = Int(prev.colStart)
        for i in 0..<columns.count {
          arena.gridTrackArena[base + i] = columns[i]
        }
        for i in 0..<rows.count {
          arena.gridTrackArena[base + columns.count + i] = rows[i]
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
      arena.gridTemplates[Int(existingIdx)] = entry
    } else {
      entry = appendGridTracks(columns: columns, rows: rows)
      if let reused = freeGridTemplates.popLast() {
        arena.gridTemplates[Int(reused)] = entry
        arena.slots[idx].gridTemplateIndex = reused
      } else {
        let newIndex = UInt32(arena.gridTemplates.count)
        arena.gridTemplates.append(entry)
        arena.slots[idx].gridTemplateIndex = newIndex
      }
    }

    liveGridTracks += newTrackTotal
    if arena.gridTrackArena.count > max(256, liveGridTracks * 4) {
      compactGridTrackArena()
    }
    markDirty(id)
  }

  /// Removes `id` from its parent, detaches its children, and recycles its slot.
  package mutating func removeNode(_ id: LayoutNodeID) {
    guard let idx = arena.liveSlotIndex(id) else {
      return
    }
    pending = .root
    detachNodeFromParentAndChildren(id, idx: idx)
    recycleNodeResources(idx)

    arena.slots[idx].alive = false
    arena.slots[idx].dirty = true
    arena.slots[idx].hasLaidOut = false
    arena.slots[idx].parent = Self.noIndex
    arena.slots[idx].childCount = 0
    arena.slots[idx].gridTemplateIndex = Self.noIndex
    arena.slots[idx].layout = .zero
    arena.slots[idx].rawFirstBaseline = .nan
    arena.slots[idx].rawLastBaseline = .nan
    arena.slots[idx].finalCache.valid = false
    if idx < arena.explanations.count {
      arena.explanations[idx] = .empty
    }
    freeSlots.append(id.rawValue)
    liveNodeCount -= 1
  }

  private mutating func detachNodeFromParentAndChildren(_ id: LayoutNodeID, idx: Int) {
    let parentRaw = arena.slots[idx].parent
    if parentRaw != Self.noIndex, let pIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: parentRaw))
    {
      removeChildRaw(id.rawValue, fromParentIndex: pIdx)
      markDirty(LayoutNodeID(rawValue: parentRaw))
    }
    let cStart = Int(arena.slots[idx].childStart)
    let cCount = Int(arena.slots[idx].childCount)
    for offset in 0..<cCount {
      let cRaw = arena.childArena[cStart + offset]
      if let cIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: cRaw)),
        arena.slots[cIdx].parent == id.rawValue
      {
        arena.slots[cIdx].parent = Self.noIndex
      }
    }
    liveChildLinks -= cCount
  }

  private mutating func recycleNodeResources(_ idx: Int) {
    let tmplIdx = arena.slots[idx].gridTemplateIndex
    if tmplIdx != Self.noIndex {
      let prev = arena.gridTemplates[Int(tmplIdx)]
      liveGridTracks -= Int(prev.colCount) + Int(prev.rowCount)
      arena.gridTemplates[Int(tmplIdx)].alive = false
      freeGridTemplates.append(tmplIdx)
    }
    let mcIdx = arena.slots[idx].measureCacheIndex
    if mcIdx != Self.noIndex {
      let ovIdx = arena.measureCaches[Int(mcIdx)].overflowIndex
      if ovIdx != Self.noIndex {
        arena.freeMeasureCacheOverflows.append(ovIdx)
        arena.measureCaches[Int(mcIdx)].overflowIndex = Self.noIndex
      }
      arena.measureCaches[Int(mcIdx)].invalidate()
      arena.freeMeasureCaches.append(mcIdx)
      arena.slots[idx].measureCacheIndex = Self.noIndex
    }
  }

  /// Discards every retained proposal and size probe when identity is uncertain.
  package mutating func invalidateAll() {
    pending = .root
    for idx in 0..<arena.slots.count where arena.slots[idx].alive {
      arena.slots[idx].dirty = true
      arena.slots[idx].finalCache.valid = false
      arena.invalidateMeasureCache(for: idx)
    }
  }

  /// Dirty slots cannot hit their final cache, but retain the parent's last proposal for replay.
  /// Size probes must be invalidated eagerly: they can also be populated within a dirty pass.
  package mutating func markDirty(_ id: LayoutNodeID) {
    guard arena.liveSlotIndex(id) != nil else { return }
    let firstEdit = pending == .clean
    pending.record(id)
    var current = id.rawValue
    var steps = 0
    let maxSteps = arena.slots.count
    while current != Self.noIndex && steps < maxSteps {
      let idx = Int(current)
      guard idx < arena.slots.count && arena.slots[idx].alive else {
        break
      }
      let parent = arena.slots[idx].parent
      if firstEdit && arena.slots[idx].dirty { pending = .root }
      if steps > 0
        && arena.slots[idx].dirty
        && !arena.hasMeasureCacheEntries(for: idx)
        && (parent == Self.noIndex
          || (Int(parent) < arena.slots.count && arena.slots[Int(parent)].alive
            && arena.slots[Int(parent)].dirty))
      {
        break
      }
      arena.slots[idx].dirty = true
      arena.invalidateMeasureCache(for: idx)
      current = parent
      steps += 1
    }
  }

  /// Returns whether `id` currently requires re-layout.
  package func isDirty(_ id: LayoutNodeID) -> Bool {
    guard let idx = arena.liveSlotIndex(id) else {
      return false
    }
    return arena.slots[idx].dirty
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
    solver.computeLayout(
      in: &arena, root: root, pending: pending,
      availableWidth: availableWidth, availableHeight: availableHeight,
      measureLeaf: measureLeaf, customContainer: customContainer
    )
    pending = .clean
  }

  /// Visits each live direct child of `id` in order with zero heap allocation.
  package func forEachChild(of id: LayoutNodeID, _ body: (LayoutNodeID) -> Void) {
    guard let idx = arena.liveSlotIndex(id) else { return }
    let start = Int(arena.slots[idx].childStart)
    let count = Int(arena.slots[idx].childCount)
    for offset in 0..<count {
      let raw = arena.childArena[start + offset]
      if arena.liveSlotIndex(LayoutNodeID(rawValue: raw)) != nil {
        body(LayoutNodeID(rawValue: raw))
      }
    }
  }

  /// Returns the computed rect of `id` relative to its parent's border box.
  package func layout(of id: LayoutNodeID) -> LayoutRect {
    guard let idx = arena.liveSlotIndex(id) else {
      return .zero
    }
    return arena.slots[idx].layout
  }

  /// Returns the computed rect of `id` with its origin accumulated from the tree root.
  package func absoluteLayout(of id: LayoutNodeID) -> LayoutRect {
    guard let idx = arena.liveSlotIndex(id) else {
      return .zero
    }
    let rect = arena.slots[idx].layout
    var absX = rect.x
    var absY = rect.y
    var current = arena.slots[idx].parent
    var steps = 0
    let maxSteps = arena.slots.count
    while current != Self.noIndex && steps < maxSteps {
      let pIdx = Int(current)
      guard pIdx < arena.slots.count && arena.slots[pIdx].alive else {
        break
      }
      absX += arena.slots[pIdx].layout.x
      absY += arena.slots[pIdx].layout.y
      current = arena.slots[pIdx].parent
      steps += 1
    }
    return LayoutRect(x: absX, y: absY, width: rect.width, height: rect.height)
  }

  /// Returns the computed first text baseline of `id` relative to its border-box top, if any.
  package func firstBaseline(of id: LayoutNodeID) -> Float? {
    guard let idx = arena.liveSlotIndex(id) else {
      return nil
    }
    let value = arena.slots[idx].rawFirstBaseline
    return value.isFinite ? value : nil
  }

  /// Returns the computed last text baseline of `id` relative to its border-box top, if any.
  package func lastBaseline(of id: LayoutNodeID) -> Float? {
    guard let idx = arena.liveSlotIndex(id) else {
      return nil
    }
    let value = arena.slots[idx].rawLastBaseline
    return value.isFinite ? value : nil
  }
}
