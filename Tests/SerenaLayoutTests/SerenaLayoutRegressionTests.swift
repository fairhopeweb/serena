import SerenaLayout
import Testing

@Suite("SerenaLayout Regressions")
struct SerenaLayoutRegressionTests {
  @Test("Blocker 1: setChildren filters invalid IDs, duplicates, cycles, and detaches on reparent")
  func treeTopologySafetyAndReparenting() {
    var store = LayoutStore()
    let root = store.addNode(
      style: CompactStyle(direction: .row, width: .points(300), height: .points(100))
    )
    let oldParent = store.addNode(
      style: CompactStyle(direction: .row, width: .points(150), height: .points(100))
    )
    let newParent = store.addNode(
      style: CompactStyle(direction: .row, width: .points(150), height: .points(100))
    )
    let child = store.addNode(style: CompactStyle(width: .points(60), height: .points(40)))
    let dead = store.addNode(style: CompactStyle(width: .points(50), height: .points(50)))
    store.removeNode(dead)

    store.setChildren([oldParent, newParent], for: root)
    // Duplicates, dead IDs, self-parenting, and ancestor cycle (`root`) must all be filtered.
    store.setChildren(
      [child, child, dead, oldParent, root, LayoutNodeID(rawValue: 999)], for: oldParent)
    store.computeLayout(root: root, availableWidth: 300, availableHeight: 100)

    expectRect(store.layout(of: child), x: 0, y: 0, w: 60, h: 40)
    expectRect(store.absoluteLayout(of: child), x: 0, y: 0, w: 60, h: 40)

    // Reparent `child` into `newParent`: `oldParent` must detach `child` and become dirty.
    store.setChildren([child], for: newParent)
    #expect(store.isDirty(oldParent) == true)
    #expect(store.isDirty(newParent) == true)
    store.computeLayout(root: root, availableWidth: 300, availableHeight: 100)

    // `child` is now exclusively under `newParent` (at x = 150).
    expectRect(store.absoluteLayout(of: child), x: 150, y: 0, w: 60, h: 40)
    // Adding `root` as a child of `child` would create a cycle and must be rejected cleanly.
    store.setChildren([root], for: child)
    store.computeLayout(root: root, availableWidth: 300, availableHeight: 100)
    expectRect(store.absoluteLayout(of: child), x: 150, y: 0, w: 60, h: 40)
  }

  @Test("Blocker 2: LayoutExplanation clears stale parent flags across finalCache hits")
  func explanationClearsStaleParentFlagsAcrossCacheHits() {
    var store = LayoutStore()
    let flexParent = store.addNode(
      style: CompactStyle(direction: .row, width: .points(200), height: .points(60))
    )
    let item = store.addNode(
      style: CompactStyle(
        width: .points(50),
        height: .points(40),
        maxWidth: .points(80),
        flexGrow: 1
      )
    )
    store.setChildren([item], for: flexParent)
    store.computeLayout(root: flexParent, availableWidth: 200, availableHeight: 60)

    let firstExp = store.explain(node: item)
    #expect(firstExp?.clampedByMinMax == true)
    expectApprox(firstExp?.flexDelta ?? 0, 30)
    #expect(firstExp?.reason.contains("flex row item") == true)

    // Add a 120pt sibling so `item` grows to 80pt without hitting maxWidth clamping,
    // while `item` stays clean and receives identical SolveInput => genuine finalCache hit!
    let spacer = store.addNode(
      style: CompactStyle(width: .points(120), height: .points(40), flexShrink: 0)
    )
    store.setChildren([item, spacer], for: flexParent)
    #expect(store.isDirty(item) == false)
    store.computeLayout(root: flexParent, availableWidth: 200, availableHeight: 60)

    #expect(store.lastCacheHitCount >= 1)
    let cachedSameParentExp = store.explain(node: item)
    #expect(cachedSameParentExp?.clampedByMinMax == false)
    expectApprox(cachedSameParentExp?.flexDelta ?? 0, 30)

    // Move a clean full-box child from Flex (200x60) to Grid (200x60, 1x1 cell) with identical
    // SolveInput => genuine finalCache hit across container types; stale `.flexItem` must clear!
    let fullChild = store.addNode(
      style: CompactStyle(width: .points(200), height: .points(60))
    )
    store.setChildren([fullChild], for: flexParent)
    store.computeLayout(root: flexParent, availableWidth: 200, availableHeight: 60)
    #expect(store.explain(node: fullChild)?.reason.contains("flex row item") == true)

    let gridParent = store.addNode(
      style: CompactStyle(display: .grid, width: .points(200), height: .points(60))
    )
    store.setGridTemplate(columns: [.points(200)], rows: [.points(60)], for: gridParent)
    store.setChildren([fullChild], for: gridParent)
    #expect(store.isDirty(fullChild) == false)
    store.computeLayout(root: gridParent, availableWidth: 200, availableHeight: 60)

    #expect(store.lastCacheHitCount >= 1)
    let gridExp = store.explain(node: fullChild)
    #expect(gridExp?.reason.contains("grid item") == true)
    #expect(gridExp?.reason.contains("flex row item") == false)
  }

  @Test("Blocker 3: aspectRatio is preserved under stretch in Flex and Grid and uses clamped cross")
  func aspectRatioPreservedUnderStretchAndClampedCross() {
    var store = LayoutStore()

    // 3a. Flex row (`alignItems: .stretch`, height 120): child width 80 + aspectRatio 2.0 => height 40 (not 120!).
    let flexRow = store.addNode(
      style: CompactStyle(
        direction: .row,
        alignItems: .stretch,
        width: .points(300),
        height: .points(120)
      )
    )
    let flexAspect = store.addNode(
      style: CompactStyle(width: .points(80), aspectRatio: 2.0)
    )
    // 3b. Flex row child with height 100, maxHeight 50, aspectRatio 2.0 => clamped cross 50 => width 100!
    let clampedCrossAspect = store.addNode(
      style: CompactStyle(height: .points(100), maxHeight: .points(50), aspectRatio: 2.0)
    )
    store.setChildren([flexAspect, clampedCrossAspect], for: flexRow)
    store.computeLayout(root: flexRow, availableWidth: 300, availableHeight: 120)

    expectRect(store.layout(of: flexAspect), x: 0, y: 0, w: 80, h: 40)
    expectRect(store.layout(of: clampedCrossAspect), x: 80, y: 0, w: 100, h: 50)

    // 3c. Grid cell (`alignItems: .stretch`, 200x100): child height 40 + aspectRatio 2.0 => width 80 (not 200!).
    let grid = store.addNode(
      style: CompactStyle(
        display: .grid, alignItems: .stretch, width: .points(200), height: .points(100))
    )
    store.setGridTemplate(columns: [.points(200)], rows: [.points(100)], for: grid)
    let gridAspect = store.addNode(
      style: CompactStyle(height: .points(40), aspectRatio: 2.0)
    )
    store.setChildren([gridAspect], for: grid)
    store.computeLayout(root: grid, availableWidth: 200, availableHeight: 100)

    expectRect(store.layout(of: gridAspect), x: 0, y: 0, w: 80, h: 40)
  }

  @Test("Blocker 4: Flexbox §9.7 uses unclamped intrinsic size as flexBaseSize")
  func flexBaseSizeUsesUnclampedIntrinsicSize() {
    var store = LayoutStore()
    let row = store.addNode(
      style: CompactStyle(direction: .row, width: .points(160), height: .points(40))
    )
    // Leaf A has intrinsic width 300, maxWidth 180, flexShrink 1.
    // Leaf B has explicit width 100, flexShrink 1.
    // Unclamped flexBase: A=300 (hypo=180), B=100 (hypo=100). Sum hypo = 280 > 160 (shrinking).
    // Scaled shrink weights: A = 300, B = 100 (total 400); initial free space from bases = 160 - 400 = -240.
    // Raw targets: A = 300 - 240*(300/400) = 120, B = 100 - 240*(100/400) = 40!
    // (If flexBase had been pre-clamped to 180, A would get ~103 and B ~57 instead!)
    let a = store.addNode(
      style: CompactStyle(minWidth: .points(0), maxWidth: .points(180), flexShrink: 1)
    )
    let b = store.addNode(style: CompactStyle(width: .points(100), flexShrink: 1))
    store.setChildren([a, b], for: row)

    let measure: LeafMeasure = { id, _, _ in
      id == a ? LeafMeasurement(size: SIMD2(300, 20)) : .zero
    }
    store.computeLayout(root: row, availableWidth: 160, availableHeight: 40, measureLeaf: measure)

    expectRect(store.layout(of: a), x: 0, y: 0, w: 120, h: 40)
    expectRect(store.layout(of: b), x: 120, y: 0, w: 40, h: 40)
  }

  @Test("Blocker 5: Single-line noWrap clamps cross down to maxHeight; wrap stays continuous")
  func singleLineMaxCrossClampAndWrapContinuity() {
    var store = LayoutStore()

    // 5a. Single-line `noWrap` container with auto height + maxHeight 60 clamps stretched item down to 60.
    let noWrapRow = store.addNode(
      style: CompactStyle(
        direction: .row,
        wrap: .noWrap,
        alignItems: .stretch,
        width: .points(200),
        maxHeight: .points(60)
      )
    )
    let tall = store.addNode(style: CompactStyle(width: .points(80), height: .points(100)))
    let stretched = store.addNode(style: CompactStyle(width: .points(80)))
    store.setChildren([tall, stretched], for: noWrapRow)
    store.computeLayout(root: noWrapRow, availableWidth: 200, availableHeight: 200)

    expectRect(store.layout(of: noWrapRow), x: 0, y: 0, w: 200, h: 60)
    expectRect(store.layout(of: stretched), x: 80, y: 0, w: 80, h: 60)

    // 5b. `wrap: .wrap` container with definite height 200 and 1 line does NOT inflate line height to 200.
    let wrapRow = store.addNode(
      style: CompactStyle(
        direction: .row,
        wrap: .wrap,
        alignItems: .stretch,
        width: .points(200),
        height: .points(200)
      )
    )
    let item1 = store.addNode(style: CompactStyle(width: .points(80), height: .points(30)))
    let item2 = store.addNode(style: CompactStyle(width: .points(80)))
    store.setChildren([item1, item2], for: wrapRow)
    store.computeLayout(root: wrapRow, availableWidth: 200, availableHeight: 200)

    // Stretched item matches line height (30), NOT container height (200), avoiding jump upon wrap.
    expectRect(store.layout(of: item2), x: 80, y: 0, w: 80, h: 30)
  }

  @Test(
    "Blocker 6: Auto-height flex container does not activate percentage minHeight in positioning")
  func flexPositioningDoesNotActivateIndefinitePercentMinMax() {
    var store = LayoutStore()
    let row = store.addNode(
      style: CompactStyle(direction: .row, alignItems: .start, width: .points(200))
    )
    let tall = store.addNode(style: CompactStyle(width: .points(60), height: .points(100)))
    let pctMin = store.addNode(
      style: CompactStyle(width: .points(60), height: .points(20), minHeight: .percent(0.8))
    )
    store.setChildren([tall, pctMin], for: row)
    store.computeLayout(root: row, availableWidth: 200, availableHeight: 400)

    // Because `row` has `height: .auto` (indefinite), `minHeight: .percent(0.8)` stays inactive (height 20).
    expectRect(store.layout(of: pctMin), x: 60, y: 0, w: 60, h: 20)
  }

  @Test("Blocker 7: Grid unconstrained fr spans and non-stretch height measurement alignment")
  func gridUnconstrainedFrSpansAndNonStretchMeasureHeight() {
    var store = LayoutStore()

    // 7a. Unconstrained auto-width grid inside a flex row with a 2-column spanning item over [.fr(1), .fr(2)].
    // Span width = 160, colGap = 10 => frNeeded = 150, sumFr = 3 => frUnit = 50 => cols [50, 100], total = 160!
    let wrapper = store.addNode(
      style: CompactStyle(
        direction: .row, alignItems: .start, width: .points(400), height: .points(200))
    )
    let grid = store.addNode(style: CompactStyle(display: .grid, columnGap: 10))
    store.setGridTemplate(columns: [.fr(1), .fr(2)], rows: [.auto], for: grid)
    let spanner = store.addNode(
      style: CompactStyle(width: .points(160), height: .points(30), gridColumnSpan: 2)
    )
    store.setChildren([spanner], for: grid)
    store.setChildren([grid], for: wrapper)
    store.computeLayout(root: wrapper, availableWidth: 400, availableHeight: 200)

    expectRect(store.layout(of: grid), x: 0, y: 0, w: 160, h: 30)
    expectRect(store.layout(of: spanner), x: 0, y: 0, w: 160, h: 30)

    // 7b. Grid with `justifyItems: .start` must NOT force cellW as knownW when measuring height.
    let alignGrid = store.addNode(
      style: CompactStyle(
        display: .grid, alignItems: .start, justifyItems: .start, width: .points(300)
      )
    )
    store.setGridTemplate(columns: [.points(300)], rows: [.auto], for: alignGrid)
    let aspectLeaf = store.addNode(style: CompactStyle(height: .points(40), aspectRatio: 2.0))
    store.setChildren([aspectLeaf], for: alignGrid)
    store.computeLayout(root: alignGrid, availableWidth: 300, availableHeight: 300)

    expectRect(store.layout(of: aspectLeaf), x: 0, y: 0, w: 80, h: 40)
    expectRect(store.layout(of: alignGrid), x: 0, y: 0, w: 300, h: 40)
  }

  @Test("Blocker 8: Non-finite style/measure inputs and extreme flexDelta never NaN or trap")
  func nonFiniteSanitizationAndFormatTenthsSafety() {
    var store = LayoutStore()
    let root = store.addNode(
      style: CompactStyle(
        direction: .row,
        padding: EdgeInsets(top: .nan, leading: 10, bottom: -.infinity, trailing: .infinity),
        margin: EdgeInsets(top: .nan, leading: .infinity, bottom: 0, trailing: 0),
        border: EdgeInsets(top: .nan, leading: 0, bottom: 0, trailing: 0),
        rowGap: .nan,
        columnGap: .infinity,
        width: .points(200),
        height: .points(100)
      )
    )
    let leaf = store.addNode(
      style: CompactStyle(
        minWidth: .points(.infinity),
        maxWidth: .percent(.nan),
        flexGrow: .infinity,
        flexShrink: .nan
      )
    )
    let absNode = store.addNode(
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: .infinity, right: .nan, left: 12),
        width: .points(40),
        height: .points(20)
      )
    )
    store.setChildren([leaf, absNode], for: root)

    let badMeasure: LeafMeasure = { _, _, _ in
      LeafMeasurement(size: SIMD2(.nan, .infinity))
    }
    store.computeLayout(
      root: root, availableWidth: 200, availableHeight: 100, measureLeaf: badMeasure)

    let r = store.layout(of: leaf)
    #expect(r.x.isFinite && r.y.isFinite && r.width.isFinite && r.height.isFinite)
    let ar = store.layout(of: absNode)
    #expect(ar.x.isFinite && ar.y.isFinite && ar.width == 40 && ar.height == 20)

    // Huge flexDelta must not trap `formatTenths` during `explain(node:)`.
    let hugeRoot = store.addNode(
      style: CompactStyle(direction: .row, width: .points(1e30), height: .points(10))
    )
    let hugeItem = store.addNode(style: CompactStyle(flexGrow: 1))
    store.setChildren([hugeItem], for: hugeRoot)
    store.computeLayout(root: hugeRoot, availableWidth: 1e30, availableHeight: 10)
    let hugeExp = store.explain(node: hugeItem)
    #expect(hugeExp != nil)
    #expect(hugeExp?.reason.isEmpty == false)
  }

  @Test(
    "Suggestions 1 & 2: Intra-pass measureCache deduplicates probes and gridTrackArena compacts")
  func intraPassMeasureCacheAndGridArenaCompaction() {
    var store = LayoutStore()

    // Unconstrained grid at root (`availableWidth: .infinity`) with `[.auto, .fr(1)]` and a
    // 2-column spanning leaf: both auto-span sizing and unconstrained fr-span sizing call
    // `measureGridItemWidth` with identical `SolveInput` while `leaf` is still dirty;
    // intra-pass `measureCache` deduplicates the second probe (`probes == 1`).
    let spanGrid = store.addNode(
      style: CompactStyle(display: .grid, height: .points(30))
    )
    store.setGridTemplate(columns: [.auto, .fr(1)], rows: [.points(30)], for: spanGrid)
    let leaf = store.addNode(style: CompactStyle(height: .points(30), gridColumnSpan: 2))
    store.setChildren([leaf], for: spanGrid)

    var probes = 0
    let measure: LeafMeasure = { id, _, _ in
      if id == leaf {
        probes += 1
        return LeafMeasurement(size: SIMD2(120, 30))
      }
      return .zero
    }
    store.computeLayout(
      root: spanGrid, availableWidth: .infinity, availableHeight: 100, measureLeaf: measure)
    #expect(probes == 1)
    #expect(store.lastCacheHitCount == 1)
    expectRect(store.layout(of: leaf), x: 0, y: 0, w: 120, h: 30)

    // Churn `setGridTemplate` many times to exercise `compactGridTrackArena` without losing tracks.
    let grid = store.addNode(style: CompactStyle(display: .grid, width: .points(300)))
    let cell0 = store.addNode(style: CompactStyle(height: .points(20)))
    let cell1 = store.addNode(style: CompactStyle(height: .points(20)))
    store.setChildren([cell0, cell1], for: grid)

    for step in 0..<120 {
      let cols: [GridTrack] =
        step.isMultiple(of: 2)
        ? [.points(100), .fr(1), .points(50)]
        : [.points(100), .fr(1)]
      store.setGridTemplate(columns: cols, rows: [.auto], for: grid)
    }
    store.setGridTemplate(columns: [.points(100), .fr(1)], rows: [.auto], for: grid)
    store.computeLayout(root: grid, availableWidth: 300, availableHeight: 100)

    expectRect(store.layout(of: cell0), x: 0, y: 0, w: 100, h: 20)
    expectRect(store.layout(of: cell1), x: 100, y: 0, w: 200, h: 20)
  }
}
