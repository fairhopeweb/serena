import SerenaLayout
import Testing

@Suite("Flex and grid sizing constraints")
struct FlexAndGridRegressionTests {
  @Test("Blocker 1a: Priority overflow preserves descending priority order and explicit minWidth")
  func priorityOverflowOrderAndMinWidth() {
    var store = LayoutStore()
    let row = store.addNode(
      style: CompactStyle(direction: .row, width: .points(100), height: .points(30))
    )
    let p2 = store.addNode(
      style: CompactStyle(
        width: .points(120), height: .points(20), minWidth: .points(80), layoutPriority: 2
      )
    )
    let p1 = store.addNode(
      style: CompactStyle(
        width: .points(120), height: .points(20), minWidth: .points(80), layoutPriority: 1
      )
    )
    let p0 = store.addNode(
      style: CompactStyle(
        width: .points(120), height: .points(20), minWidth: .points(80), layoutPriority: 0
      )
    )
    store.setChildren([p2, p1, p0], for: row)
    store.computeLayout(root: row, availableWidth: 100, availableHeight: 30)

    let w2 = store.layout(of: p2).width
    let w1 = store.layout(of: p1).width
    let w0 = store.layout(of: p0).width
    #expect(w2 >= 80 && w1 >= 80 && w0 >= 80)
    #expect(w2 >= w1 && w1 >= w0)
    expectApprox(w2, 100)
    expectApprox(w1, 80)
    expectApprox(w0, 80)
  }

  @Test("Blocker 1b & Sugg 3: Equal-priority intra-group minWidth protection and flexBasis ideal")
  func equalPriorityMinWidthProtectionAndFlexBasis() {
    var store = LayoutStore()
    // 100pt row: high-priority item takes 20pt, leaving 80pt for equal-priority [item1, item2].
    let row = store.addNode(
      style: CompactStyle(direction: .row, width: .points(100), height: .points(30))
    )
    let hi = store.addNode(
      style: CompactStyle(
        width: .points(80), height: .points(20), flexBasis: .points(20), layoutPriority: 1
      )
    )
    let item1 = store.addNode(style: CompactStyle(height: .points(20), layoutPriority: 0))
    let item2 = store.addNode(
      style: CompactStyle(height: .points(20), minWidth: .points(70), layoutPriority: 0)
    )
    store.setChildren([hi, item1, item2], for: row)

    let measure: LeafMeasure = { id, _, _ in
      if id == item1 { return LeafMeasurement(size: SIMD2(20, 20)) }
      if id == item2 { return LeafMeasurement(size: SIMD2(200, 20)) }
      return .zero
    }
    store.computeLayout(root: row, availableWidth: 100, availableHeight: 30, measureLeaf: measure)

    // Suggestion #3: hi uses explicit flexBasis (20) rather than width (80).
    expectApprox(store.layout(of: hi).width, 20)
    // Blocker 1b: item2 keeps >= 70pt minWidth; item1 gets <= 10pt (5pt share of 10pt surplus).
    #expect(store.layout(of: item2).width >= 70)
    #expect(store.layout(of: item1).width <= 10)
    expectApprox(store.layout(of: item1).width + store.layout(of: item2).width, 80)
  }

  @Test("Blocker 2: Grid .fitContent(cap), multi-row minmax(_, .fitContent), and row minmax")
  func gridFitContentAndMinMaxRegressions() {
    var store = LayoutStore()

    // 2a. .fitContent(200) col/row with 50x30 item => 50x30; empty .fitContent(200) col => 0.
    let gFit = store.addNode(
      style: CompactStyle(display: .grid, width: .points(400), height: .points(200))
    )
    store.setGridTemplate(
      columns: [.fitContent(200), .fitContent(200)],
      rows: [.fitContent(200), .fitContent(200)],
      for: gFit
    )
    let small = store.addNode(style: CompactStyle(width: .points(50), height: .points(30)))
    store.setChildren([small], for: gFit)
    store.computeLayout(root: gFit, availableWidth: 400, availableHeight: 200)
    expectRect(store.layout(of: small), x: 0, y: 0, w: 50, h: 30)

    // Verify empty second .fitContent(200) col has width 0 by placing an item in col 3.
    let probeCol3 = store.addNode(
      style: CompactStyle(
        width: .points(20), height: .points(20), gridColumnStart: 3, gridRowStart: 1)
    )
    store.setChildren([small, probeCol3], for: gFit)
    store.computeLayout(root: gFit, availableWidth: 400, availableHeight: 200)
    expectApprox(store.layout(of: probeCol3).x, 50)

    // 2b. Multi-row .minmax(min: .points(20), max: .fitContent(150)) with rows 120 and 30 => 120.
    let gMulti = store.addNode(style: CompactStyle(display: .grid, width: .points(300)))
    store.setGridTemplate(
      columns: [.minmax(min: .points(20), max: .fitContent(150))],
      rows: [.points(20), .points(20)],
      for: gMulti
    )
    let r0 = store.addNode(style: CompactStyle(width: .points(120), height: .points(20)))
    let r1 = store.addNode(style: CompactStyle(width: .points(30), height: .points(20)))
    store.setChildren([r0, r1], for: gMulti)
    store.computeLayout(root: gMulti, availableWidth: 300, availableHeight: 200)
    expectApprox(store.layout(of: r0).width, 120)
    expectApprox(store.layout(of: r1).width, 30)

    // Check column resolved to 120 by adding a stretched item in row 3.
    let r2 = store.addNode(style: CompactStyle(height: .points(20)))
    store.setChildren([r0, r1, r2], for: gMulti)
    store.computeLayout(root: gMulti, availableWidth: 300, availableHeight: 200)
    expectApprox(store.layout(of: r2).width, 120)

    // 2c. Row .minmax(min: .points(20), max: .maxContent) with 60pt item => 60pt row height.
    let gRow = store.addNode(style: CompactStyle(display: .grid, width: .points(200)))
    store.setGridTemplate(
      columns: [.points(200)],
      rows: [.minmax(min: .points(20), max: .maxContent)],
      for: gRow
    )
    let tall = store.addNode(style: CompactStyle(height: .points(60)))
    store.setChildren([tall], for: gRow)
    store.computeLayout(root: gRow, availableWidth: 200, availableHeight: 200)
    expectApprox(store.layout(of: gRow).height, 60)
    expectApprox(store.layout(of: tall).height, 60)
  }

  @Test("Blocker 3: Pathological Grid Int16.max/UInt16.max coordinates stay bounded and finite")
  func pathologicalGridSpansStayBounded() {
    var store = LayoutStore()
    let grid = store.addNode(style: CompactStyle(display: .grid, width: .points(200)))
    let extreme = store.addNode(
      style: CompactStyle(
        width: .points(40),
        height: .points(20),
        gridColumnSpan: .max,
        gridRowSpan: .max,
        gridColumnStart: .max,
        gridRowStart: .max
      )
    )
    store.setChildren([extreme], for: grid)
    store.computeLayout(root: grid, availableWidth: 200, availableHeight: 200)

    let rect = store.layout(of: extreme)
    #expect(rect.x.isFinite && rect.y.isFinite && rect.width == 40 && rect.height == 20)
  }

  @Test("Blocker 4: Flex wrapReverse row baselines use physical top and bottom margins")
  func flexWrapReverseBaselinePhysicalMargins() {
    var store = LayoutStore()
    let row = store.addNode(
      style: CompactStyle(
        direction: .row,
        wrap: .wrapReverse,
        alignItems: .firstBaseline,
        width: .points(200)
      )
    )
    // Item A: top margin 12, bottom margin 2, height 20, firstBaseline 15 => ascent=27, descent=7.
    // Item B: top margin 2, bottom margin 14, height 20, firstBaseline 10 => ascent=12, descent=24.
    // Line cross = maxAscent(27) + maxDescent(24) = 51.
    // Aligned baseline at y = 27 => A.y = 12 (respects top 12), B.y = 17 (bottom=37, +14 = 51).
    let a = store.addNode(
      style: CompactStyle(margin: EdgeInsets(top: 12, leading: 0, bottom: 2, trailing: 0))
    )
    let b = store.addNode(
      style: CompactStyle(margin: EdgeInsets(top: 2, leading: 0, bottom: 14, trailing: 0))
    )
    store.setChildren([a, b], for: row)

    let measure: LeafMeasure = { id, _, _ in
      if id == a {
        return LeafMeasurement(size: SIMD2(40, 20), firstBaseline: 15, lastBaseline: 15)
      }
      if id == b {
        return LeafMeasurement(size: SIMD2(40, 20), firstBaseline: 10, lastBaseline: 10)
      }
      return .zero
    }
    store.computeLayout(root: row, availableWidth: 200, availableHeight: 200, measureLeaf: measure)

    expectApprox(store.layout(of: row).height, 51)
    expectApprox(store.layout(of: a).y, 12)
    expectApprox(store.layout(of: b).y, 17)
    expectApprox(store.layout(of: a).y + 15, store.layout(of: b).y + 10)

    // Verify .lastBaseline under wrapReverse also respects physical top/bottom margins.
    store.setStyle(
      CompactStyle(
        direction: .row, wrap: .wrapReverse, alignItems: .lastBaseline, width: .points(200)
      ),
      for: row
    )
    store.computeLayout(root: row, availableWidth: 200, availableHeight: 200, measureLeaf: measure)
    expectApprox(store.layout(of: row).height, 51)
    expectApprox(store.layout(of: a).y + 15, store.layout(of: b).y + 10)
  }

  @Test("Blocker 5: Grid explicit-height leaves preserve baselines under default stretch justify")
  func gridExplicitHeightLeafBaselines() {
    var store = LayoutStore()
    let grid = store.addNode(
      style: CompactStyle(
        display: .grid,
        alignItems: .firstBaseline,
        width: .points(200)
      )
    )
    store.setGridTemplate(columns: [.points(100), .points(100)], rows: [.auto], for: grid)
    let a = store.addNode(style: CompactStyle(height: .points(30)))
    let b = store.addNode(style: CompactStyle(height: .points(18)))
    store.setChildren([a, b], for: grid)

    let measure: LeafMeasure = { id, _, _ in
      if id == a {
        return LeafMeasurement(size: SIMD2(80, 30), firstBaseline: 22, lastBaseline: 26)
      }
      if id == b {
        return LeafMeasurement(size: SIMD2(80, 18), firstBaseline: 12, lastBaseline: 14)
      }
      return .zero
    }
    store.computeLayout(root: grid, availableWidth: 200, availableHeight: 100, measureLeaf: measure)

    // Both leaves have explicit height + stretched knownW => baselines must align strictly at y=22.
    expectApprox(store.layout(of: a).y, 0)
    expectApprox(store.layout(of: b).y, 10)
    expectApprox(store.layout(of: a).y + 22, 22)
    expectApprox(store.layout(of: b).y + 12, 22)
    expectApprox(store.firstBaseline(of: grid) ?? -1, 22)

    // Verify .lastBaseline aligns explicitly-sized leaves at y = 26.
    store.setStyle(
      CompactStyle(display: .grid, alignItems: .lastBaseline, width: .points(200)),
      for: grid
    )
    store.computeLayout(root: grid, availableWidth: 200, availableHeight: 100, measureLeaf: measure)
    expectApprox(store.layout(of: a).y + 26, 26)
    expectApprox(store.layout(of: b).y + 14, 26)
    expectApprox(store.lastBaseline(of: grid) ?? -1, 26)
  }

  @Test("Blocker 6: CustomContainer resets unplaced children, collapses .none, and preserves % ref")
  func customContainerUnplacedResetNoneAndPercentRef() {
    var store = LayoutStore()
    let custom = store.addNode(style: CompactStyle(display: .custom, width: .points(400)))
    let childA = store.addNode(
      style: CompactStyle(height: .points(30), maxWidth: .percent(0.5))
    )
    let childB = store.addNode(style: CompactStyle(width: .points(90), height: .points(24)))
    let hidden = store.addNode(
      style: CompactStyle(display: .none, width: .points(50), height: .points(50))
    )
    store.setChildren([childA, childB, hidden], for: custom)

    var pickIndex = 0
    let solver: CustomContainerSolver = { _, availW, availH, driver in
      guard let picked = driver.childID(at: pickIndex) else { return .zero }
      let m = driver.measureChild(picked, availableWidth: availW, availableHeight: availH)
      driver.placeChild(picked, x: 0, y: 0, width: m.size.x, height: m.size.y)
      if let hiddenID = driver.childID(at: 2) {
        driver.placeChild(hiddenID, x: 10, y: 10, width: 50, height: 50)
      }
      return m
    }
    let measureLeaf: LeafMeasure = { id, availW, _ in
      if id == childA {
        return LeafMeasurement(size: SIMD2(availW.definiteValue ?? 400, 30))
      }
      return .zero
    }

    // Frame 1: Pick childA (maxWidth: 50% of 400 => 200). Must stay 200, NOT double-scale to 100!
    store.computeLayout(
      root: custom, availableWidth: 400, availableHeight: 100,
      measureLeaf: measureLeaf, customContainer: solver
    )
    expectRect(store.layout(of: childA), x: 0, y: 0, w: 200, h: 30)
    expectRect(store.layout(of: childB), x: 0, y: 0, w: 0, h: 0)
    expectRect(store.layout(of: hidden), x: 0, y: 0, w: 0, h: 0)
    #expect(store.explain(node: hidden)?.display == DisplayMode.none)
    #expect(store.explain(node: hidden)?.reason.contains("collapsed to zero") == true)

    // Frame 2: Switch to childB -> unplaced childA resets cleanly to .zero!
    pickIndex = 1
    store.markDirty(custom)
    store.computeLayout(
      root: custom, availableWidth: 400, availableHeight: 100,
      measureLeaf: measureLeaf, customContainer: solver
    )
    expectRect(store.layout(of: childA), x: 0, y: 0, w: 0, h: 0)
    expectRect(store.layout(of: childB), x: 0, y: 0, w: 90, h: 24)
    expectRect(store.layout(of: hidden), x: 0, y: 0, w: 0, h: 0)
  }

  @Test("Blocker 7 & Suggs 5-6: CSS auto-min preserves aspectRatio minMain; Block overflow clamps")
  func autoMinPreservesAspectRatioAndBlockOverflowClamps() {
    var store = LayoutStore()

    // Blocker 7: width .auto, minHeight 50, aspectRatio 2.0 => transferred minWidth = 100.
    // Must stay 100x50 inside 100pt row even when leaf minContent is 20 and sibling competes!
    let row = store.addNode(
      style: CompactStyle(direction: .row, width: .points(100), height: .points(80))
    )
    let aspectItem = store.addNode(
      style: CompactStyle(minHeight: .points(50), flexShrink: 1, aspectRatio: 2.0)
    )
    let competitor = store.addNode(
      style: CompactStyle(width: .points(60), height: .points(40), flexShrink: 0)
    )
    store.setChildren([aspectItem, competitor], for: row)
    let measure: LeafMeasure = { id, availW, _ in
      guard id == aspectItem else { return .zero }
      return availW.isMinContent
        ? LeafMeasurement(size: SIMD2(20, 10))
        : LeafMeasurement(size: SIMD2(160, 80))
    }
    store.computeLayout(root: row, availableWidth: 100, availableHeight: 80, measureLeaf: measure)
    expectRect(store.layout(of: aspectItem), x: 0, y: 0, w: 100, h: 50)

    // Suggestion #5: Overflowing block child with autoMargins: [.leading] clamps at insetLeft.
    let block = store.addNode(
      style: CompactStyle(display: .block, padding: .all(10), width: .points(100))
    )
    let wideChild = store.addNode(
      style: CompactStyle(autoMargins: [.leading], width: .points(150), height: .points(20))
    )
    store.setChildren([wideChild], for: block)
    store.computeLayout(root: block, availableWidth: 100, availableHeight: 100)
    expectApprox(store.layout(of: wideChild).x, 10)

    // Suggestion #6: Extreme aspectRatio never yields non-finite coordinates.
    let extremeRatio = store.addNode(
      style: CompactStyle(width: .points(100), aspectRatio: Float.leastNonzeroMagnitude)
    )
    store.computeLayout(root: extremeRatio, availableWidth: 200, availableHeight: 200)
    let er = store.layout(of: extremeRatio)
    #expect(er.width.isFinite && er.height.isFinite)
  }
}
