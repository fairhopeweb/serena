import Testing

@testable import SerenaLayout

@Suite("Phase 38A: Lazy Layout Explanations & CompactStyle Packing")
struct Phase38LazyExplanationTests {
  private static func populateSampleTree(
    in store: inout LayoutStore
  ) -> (root: LayoutNodeID, grew: LayoutNodeID, absBadge: LayoutNodeID, hidden: LayoutNodeID) {
    let root = store.addNode(
      style: CompactStyle(
        direction: .row, wrap: .wrap, rowGap: 8, columnGap: 10,
        width: .points(200), height: .points(120)
      )
    )
    let grew = store.addNode(
      style: CompactStyle(
        width: .points(40), height: .points(30), maxWidth: .points(120), flexGrow: 1
      )
    )
    let fixed = store.addNode(
      style: CompactStyle(width: .points(60), height: .points(30), flexShrink: 0)
    )
    let absBadge = store.addNode(
      style: CompactStyle(
        position: .absolute, insets: PositionInsets(top: 4, right: 6),
        width: .points(16), height: .points(16)
      )
    )
    let hidden = store.addNode(
      style: CompactStyle(display: .none, width: .points(20), height: .points(20))
    )
    store.setChildren([grew, fixed, absBadge, hidden], for: root)
    store.computeLayout(root: root, availableWidth: 200, availableHeight: 120)
    return (root, grew, absBadge, hidden)
  }

  @Test("LayoutStore keeps explanations empty by default and populates accurately on demand")
  func lazyExplanationsAllocateZeroUntilRequested() {
    var lazyStore = LayoutStore(capacity: 32)
    #expect(lazyStore.recordExplanations == false)
    #expect(lazyStore.explanationCount == 0)
    #expect(lazyStore.explanationCapacity == 0)

    let unattached = lazyStore.addNode(style: CompactStyle(width: .points(10), height: .points(10)))
    let ids = Self.populateSampleTree(in: &lazyStore)

    // Zero explanation storage allocated during normal layout!
    #expect(lazyStore.recordExplanations == false)
    #expect(lazyStore.explanationCount == 0)
    #expect(lazyStore.explanationCapacity == 0)

    // Querying an uncomputed node returns nil without allocating explanations.
    #expect(lazyStore.explain(node: unattached) == nil)
    #expect(lazyStore.explanationCount == 0)
    #expect(lazyStore.explanationCapacity == 0)

    // Compare on-demand explanations against an eager store built identically.
    var eagerStore = LayoutStore(capacity: 32, recordExplanations: true)
    let eIDs = Self.populateSampleTree(in: &eagerStore)

    let hitsBefore = lazyStore.lastCacheHitCount
    let computedBefore = lazyStore.lastComputedNodeCount
    let rectBefore = lazyStore.layout(of: ids.grew)

    let lazyGrew = lazyStore.explain(node: ids.grew)
    let eagerGrew = eagerStore.explain(node: eIDs.grew)
    #expect(lazyStore.recordExplanations == true)
    #expect(lazyStore.explanationCount > 0)
    #expect(lazyStore.lastCacheHitCount == hitsBefore)
    #expect(lazyStore.lastComputedNodeCount == computedBefore)
    #expect(lazyStore.layout(of: ids.grew) == rectBefore)

    #expect(lazyGrew?.reason == eagerGrew?.reason)
    #expect(lazyGrew?.flexDelta == eagerGrew?.flexDelta)
    #expect(lazyGrew?.clampedByMinMax == eagerGrew?.clampedByMinMax)
    #expect(lazyGrew?.finalRect == eagerGrew?.finalRect)
    #expect(
      lazyStore.explain(node: ids.absBadge)?.reason
        == eagerStore.explain(node: eIDs.absBadge)?.reason
    )
    #expect(
      lazyStore.explain(node: ids.hidden)?.reason == eagerStore.explain(node: eIDs.hidden)?.reason
    )
    #expect(
      lazyStore.explain(node: ids.root)?.reason == eagerStore.explain(node: eIDs.root)?.reason
    )
  }

  @Test("CompactStyle stays compact (<= 140 B) and round-trips every packed field accurately")
  func compactStylePackingAndRoundTrip() {
    #expect(MemoryLayout<CompactStyle>.size <= 140)

    var style = CompactStyle(
      display: .grid,
      direction: .rowReverse,
      wrap: .wrapReverse,
      alignItems: .firstBaseline,
      alignSelf: .end,
      alignContent: .spaceEvenly,
      justifyContent: .spaceAround,
      justifyItems: .center,
      justifySelf: .lastBaseline,
      position: .absolute,
      padding: EdgeInsets(top: 1, leading: 2, bottom: 3, trailing: 4),
      margin: EdgeInsets(top: 5, leading: 6, bottom: 7, trailing: 8),
      autoMargins: [.top, .trailing],
      border: .all(1.5),
      insets: PositionInsets(top: 10, right: 20, bottom: 30, left: 40),
      overflowX: .clip,
      overflowY: .scroll,
      layoutDirection: .rightToLeft,
      rowGap: 12,
      columnGap: 14,
      width: .points(320),
      height: .percent(0.5),
      minWidth: .points(100),
      minHeight: .percent(0.25),
      maxWidth: .points(640),
      maxHeight: .auto,
      flexBasis: .points(88),
      flexGrow: 2,
      flexShrink: 0.5,
      layoutPriority: 3,
      aspectRatio: 16.0 / 9.0,
      gridColumnSpan: 3,
      gridRowSpan: 2,
      gridColumnStart: 1,
      gridRowStart: 2
    )

    #expect(style.display == .grid)
    #expect(style.direction == .rowReverse)
    #expect(style.wrap == .wrapReverse)
    #expect(style.alignItems == .firstBaseline)
    #expect(style.alignSelf == .end)
    #expect(style.alignContent == .spaceEvenly)
    #expect(style.justifyContent == .spaceAround)
    #expect(style.justifyItems == .center)
    #expect(style.justifySelf == .lastBaseline)
    #expect(style.position == .absolute)
    #expect(style.autoMargins == [.top, .trailing])
    #expect(style.overflowX == .clip)
    #expect(style.overflowY == .scroll)
    #expect(style.layoutDirection == .rightToLeft)
    #expect(style.width == .points(320))
    #expect(style.height == .percent(0.5))
    #expect(style.minWidth == .points(100))
    #expect(style.minHeight == .percent(0.25))
    #expect(style.maxWidth == .points(640))
    #expect(style.maxHeight == .auto)
    #expect(style.flexBasis == .points(88))
    #expect(style.aspectRatio == Float(16.0 / 9.0))

    style.alignSelf = nil
    style.justifySelf = nil
    style.aspectRatio = nil
    style.width = .auto
    #expect(style.alignSelf == nil)
    #expect(style.justifySelf == nil)
    #expect(style.aspectRatio == nil)
    #expect(style.width == .auto)
  }

  @Test(
    "Lazy explain(node:) replay never mutates grandchild layouts, MeasureCaches, or dirty slots")
  func lazyExplainReplayPreservesGrandchildrenAndCaches() {
    var store = LayoutStore(capacity: 32)
    let root = store.addNode(
      style: CompactStyle(direction: .row, width: .points(300), height: .points(120))
    )
    let nestedFlex = store.addNode(
      style: CompactStyle(direction: .column, padding: .all(6), flexGrow: 1)
    )
    let measuredLeaf = store.addNode(style: CompactStyle())
    let customSibling = store.addNode(
      style: CompactStyle(display: .custom, width: .points(90), height: .points(80))
    )
    let customChild = store.addNode(style: CompactStyle(width: .points(30), height: .points(20)))
    store.setChildren([measuredLeaf], for: nestedFlex)
    store.setChildren([customChild], for: customSibling)
    store.setChildren([nestedFlex, customSibling], for: root)

    let measureLeaf: LeafMeasure = { id, availW, _ in
      guard id == measuredLeaf else { return .zero }
      let w = min(availW.definiteValue ?? 120, 120)
      return LeafMeasurement(size: SIMD2(w, 28), firstBaseline: 20, lastBaseline: 20)
    }
    let customSolver: CustomContainerSolver = { id, availW, availH, driver in
      guard id == customSibling else { return .zero }
      _ = driver.measureChild(customChild, availableWidth: availW, availableHeight: availH)
      driver.placeChild(customChild, x: 12, y: 14, width: 30, height: 20)
      return LeafMeasurement(size: SIMD2(90, 80))
    }

    // Exercise > 9 distinct measure probes on `nestedFlex` to populate MeasureCache overflow.
    for probe in 0..<12 {
      let width = Float(140 + probe * 15)
      store.computeLayout(
        root: root, availableWidth: width, availableHeight: 120,
        measureLeaf: measureLeaf, customContainer: customSolver
      )
    }
    store.computeLayout(
      root: root, availableWidth: 300, availableHeight: 120,
      measureLeaf: measureLeaf, customContainer: customSolver
    )

    let nestedRectBefore = store.layout(of: nestedFlex)
    let leafRectBefore = store.layout(of: measuredLeaf)
    let customRectBefore = store.layout(of: customSibling)
    let customChildRectBefore = store.layout(of: customChild)
    let leafSlotIdx = Int(measuredLeaf.rawValue)
    let leafMcIdx = Int(store.arena.slots[leafSlotIdx].measureCacheIndex)
    let leafCacheBefore =
      leafMcIdx < store.arena.measureCaches.count ? store.arena.measureCaches[leafMcIdx] : nil
    let overflowCountBefore = store.arena.measureCacheOverflows.count

    let expNested = store.explain(node: nestedFlex)
    let expCustom = store.explain(node: customSibling)
    #expect(expNested?.finalRect == nestedRectBefore)
    #expect(expCustom?.finalRect == customRectBefore)
    #expect(store.layout(of: measuredLeaf) == leafRectBefore)
    #expect(store.layout(of: customChild) == customChildRectBefore)
    #expect(store.arena.measureCacheOverflows.count == overflowCountBefore)
    if let before = leafCacheBefore {
      let after = store.arena.measureCaches[leafMcIdx]
      #expect(after.validMask == before.validMask)
      #expect(after.referencedMask == before.referencedMask)
      #expect(after.clockHand == before.clockHand)
      #expect(after.overflowIndex == before.overflowIndex)
    }

    // Subsequent computeLayout hits retained caches identically with zero drift.
    store.computeLayout(
      root: root, availableWidth: 300, availableHeight: 120,
      measureLeaf: measureLeaf, customContainer: customSolver
    )
    #expect(store.lastCacheHitCount > 0)
    #expect(store.layout(of: measuredLeaf) == leafRectBefore)
    #expect(store.layout(of: customChild) == customChildRectBefore)
  }

  @Test("Lazy explain(node:) on dirty node without finalCache never caches invalid .nan record")
  func lazyExplainDoesNotCacheDirtyIncompleteRecord() {
    var dirtyStore = LayoutStore(capacity: 8)
    let dRoot = dirtyStore.addNode(style: CompactStyle(width: .points(100), height: .points(40)))
    dirtyStore.computeLayout(root: dRoot, availableWidth: 100, availableHeight: 40)
    dirtyStore.markDirty(dRoot)
    let dirtyExp = dirtyStore.explain(node: dRoot)
    #expect(dirtyExp != nil)
    #expect(dirtyStore.arena.explanations[Int(dRoot.rawValue)].valid == false)
    dirtyStore.computeLayout(root: dRoot, availableWidth: 100, availableHeight: 40)
    let cleanExp = dirtyStore.explain(node: dRoot)
    #expect(dirtyStore.arena.explanations[Int(dRoot.rawValue)].valid == true)
    #expect(cleanExp?.availableWidth == 100)
  }

  private static func makeMeasureProbe(width: Float, height: Float) -> SolveInput {
    SolveInput(
      knownWidth: nil, knownHeight: nil,
      availableWidth: .definite(width), availableHeight: .definite(height),
      parentInnerWidth: width, parentInnerHeight: height,
      runMode: .computeSize, isRoot: false
    )
  }

  @Test("MeasureCache overflow allocates, evicts via clock, invalidates, and recycles on remove")
  func measureCacheOverflowEvictionAndRecycling() {
    var store = LayoutStore(capacity: 16)
    let root = store.addNode(style: CompactStyle(direction: .row))
    let leaf = store.addNode(style: CompactStyle())
    store.setChildren([leaf], for: root)

    let leafIdx = Int(leaf.rawValue)
    let flags = store.arena.slots[leafIdx].styleFlags
    let mcIdx = store.arena.ensureMeasureCache(for: leafIdx)

    // Fill all 9 slots (2 inline + 7 overflow) and push 3 more probes to trigger clock eviction.
    for i in 0..<12 {
      let w = Float(50 + i * 10)
      let res = SolveResult(
        size: SIMD2(w, 20), intrinsicSize: SIMD2(w, 20),
        clampedByMinMax: false, aspectRatioApplied: false, leafMeasured: true
      )
      store.arena.measureCaches[mcIdx].store(
        input: Self.makeMeasureProbe(width: w, height: 100), styleFlags: flags, result: res,
        overflows: &store.arena.measureCacheOverflows,
        freeOverflows: &store.arena.freeMeasureCacheOverflows
      )
    }
    #expect(store.arena.measureCaches[mcIdx].overflowIndex != LayoutStore.noIndex)
    #expect(store.arena.measureCacheOverflows.count == 1)

    let newest = Self.makeMeasureProbe(width: 160, height: 100)
    #expect(
      store.arena.measureCaches[mcIdx].peek(
        newest, styleFlags: flags, overflows: store.arena.measureCacheOverflows
      )?.size == SIMD2(160, 20)
    )

    store.arena.invalidateMeasureCache(for: leafIdx)
    let hasEntriesAfterInvalidate = store.arena.hasMeasureCacheEntries(for: leafIdx)
    #expect(!hasEntriesAfterInvalidate)

    store.removeNode(leaf)
    #expect(store.arena.freeMeasureCaches.count == 1)
    #expect(store.arena.freeMeasureCacheOverflows.count == 1)

    for _ in 0..<5 {
      let temp = store.addNode(style: CompactStyle())
      let tIdx = Int(temp.rawValue)
      let tMc = store.arena.ensureMeasureCache(for: tIdx)
      for j in 0..<4 {
        store.arena.measureCaches[tMc].store(
          input: Self.makeMeasureProbe(width: Float(30 + j * 10), height: 40),
          styleFlags: store.arena.slots[tIdx].styleFlags, result: .zero,
          overflows: &store.arena.measureCacheOverflows,
          freeOverflows: &store.arena.freeMeasureCacheOverflows
        )
      }
      store.removeNode(temp)
    }
    #expect(store.arena.measureCaches.count == 1)
    #expect(store.arena.measureCacheOverflows.count == 1)
    #expect(store.arena.freeMeasureCaches.count == 1)
    #expect(store.arena.freeMeasureCacheOverflows.count == 1)
  }
}
