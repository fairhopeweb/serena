import SerenaLayout
import Testing

@Suite("Phase 31: 9-Slot Clock Cache, Sibling Preservation, & DisplayMode.custom")
struct Phase31CacheAndCustomTests {
  @Test("Mutating 1 leaf height in 100-sibling container preserves clean siblings O(dirty)")
  func siblingCachePreservationIsODirty() {
    var store = LayoutStore(capacity: 512)
    // Auto-height Flex column whose finalInnerH shifts by +50pt when row 0 grows.
    let root = store.addNode(
      style: CompactStyle(direction: .column, rowGap: 4, width: .points(400))
    )

    var rows: [LayoutNodeID] = []
    var row0Leaf: LayoutNodeID = LayoutNodeID(rawValue: 0)
    for idx in 0..<100 {
      let row = store.addNode(
        style: CompactStyle(direction: .row, padding: .all(5), columnGap: 8)
      )
      let icon = store.addNode(
        style: CompactStyle(width: .points(20), height: .points(20), flexShrink: 0)
      )
      let title = store.addNode(style: CompactStyle(flexGrow: 1))
      let badge = store.addNode(
        style: CompactStyle(width: .points(30), height: .points(16), flexShrink: 0)
      )
      if idx == 0 { row0Leaf = title }
      store.setChildren([icon, title, badge], for: row)
      rows.append(row)
    }
    store.setChildren(rows, for: root)

    var row0Height: Float = 20
    let measure: LeafMeasure = { id, _, _ in
      if id == row0Leaf {
        return LeafMeasurement(size: SIMD2(120, row0Height))
      }
      return LeafMeasurement(size: SIMD2(120, 20))
    }

    // Pass 1: Cold solve computes all 401 nodes.
    store.computeLayout(
      root: root, availableWidth: 400, availableHeight: 5_000, measureLeaf: measure)
    #expect(store.liveNodeCount == 401)
    #expect(store.lastComputedNodeCount == 401)
    let row50Before = store.layout(of: rows[50])

    // Mutate ONLY row 0's leaf height by +50pt -> root height grows by +50pt!
    row0Height = 70
    store.markDirty(row0Leaf)
    store.computeLayout(
      root: root, availableWidth: 400, availableHeight: 5_000, measureLeaf: measure)

    // Only root (1) + row 0 subtree (4) = 5 nodes recompute; all 99 clean siblings hit cache!
    #expect(store.lastComputedNodeCount <= 10)
    #expect(store.lastCacheHitCount >= 99)
    expectApprox(store.layout(of: rows[0]).height, 80)
    expectApprox(store.layout(of: rows[50]).y, row50Before.y + 50)
    expectApprox(store.layout(of: rows[50]).height, row50Before.height)
  }

  @Test("Percentage sibling invalidates on parentInnerHeight shift while fixed hits cache")
  func percentageSiblingInvalidatesWhileFixedHits() {
    var store = LayoutStore()
    let root = store.addNode(
      style: CompactStyle(direction: .column, width: .points(200), height: .points(200))
    )
    let pctChild = store.addNode(style: CompactStyle(width: .points(100), height: .percent(0.5)))
    let fixedChild = store.addNode(style: CompactStyle(width: .points(100), height: .points(40)))
    store.setChildren([pctChild, fixedChild], for: root)

    store.computeLayout(root: root, availableWidth: 200, availableHeight: 400)
    expectApprox(store.layout(of: pctChild).height, 100)
    expectApprox(store.layout(of: fixedChild).height, 40)

    // Resize root height 200 -> 300: pctChild recomputes to 150, fixedChild hits finalCache!
    store.setStyle(
      CompactStyle(direction: .column, width: .points(200), height: .points(300)),
      for: root
    )
    store.computeLayout(root: root, availableWidth: 200, availableHeight: 400)
    expectApprox(store.layout(of: pctChild).height, 150)
    expectApprox(store.layout(of: fixedChild).height, 40)
    #expect(store.lastCacheHitCount >= 1)
    #expect(store.lastComputedNodeCount == 2)
  }

  @Test("9-slot Second-Chance Clock Cache preserves hot entries over cold probes")
  func nineSlotSecondChanceClockCachePreservesHotEntry() {
    var store = LayoutStore()
    let root = store.addNode(style: CompactStyle(display: .custom, width: .points(400)))
    let probedLeaf = store.addNode(style: CompactStyle())
    store.setChildren([probedLeaf], for: root)

    var leafCalls: [Int: Int] = [:]
    let leafMeasure: LeafMeasure = { id, availW, _ in
      guard id == probedLeaf else { return .zero }
      let key = Int(availW.definiteValue ?? 0)
      leafCalls[key, default: 0] += 1
      return LeafMeasurement(size: SIMD2(Float(key), 20))
    }

    // Probe 9 widths (100..900), re-reference hot width 100 (sets Clock reference bit!),
    // insert cold width 1000 (evicts unreferenced 200 instead of hot 100!), then re-probe 100.
    let custom: CustomContainerSolver = { _, _, _, driver in
      guard let child = driver.childID(at: 0) else { return .zero }
      for slot in 1...9 {
        _ = driver.measureChild(
          child, availableWidth: .definite(Float(slot * 100)), availableHeight: .maxContent
        )
      }
      // Second lookup marks slot 0 (width 100) as referenced!
      _ = driver.measureChild(child, availableWidth: .definite(100), availableHeight: .maxContent)
      // 10th distinct width triggers Clock eviction -> skips referenced 100 and evicts 200!
      _ = driver.measureChild(child, availableWidth: .definite(1_000), availableHeight: .maxContent)
      // Re-probing 100 MUST still hit cache (only 1 leaf call for width 100)!
      let finalSize = driver.measureChild(
        child, availableWidth: .definite(100), availableHeight: .maxContent
      )
      driver.placeChild(child, x: 0, y: 0, width: finalSize.size.x, height: finalSize.size.y)
      return finalSize
    }

    store.computeLayout(
      root: root, availableWidth: 400, availableHeight: 200,
      measureLeaf: leafMeasure, customContainer: custom
    )
    #expect(leafCalls[100] == 1)
    #expect(leafCalls[1_000] == 1)
    #expect(store.lastCacheHitCount >= 2)
  }

  @Test("DisplayMode.custom performs Frame-0 nested measurement + placement with cache reuse")
  func displayModeCustomZeroRetryNestedAndCached() {
    var store = LayoutStore()
    let root = store.addNode(
      style: CompactStyle(direction: .column, padding: .all(8), rowGap: 10, width: .points(316))
    )
    let outerFlow = store.addNode(
      style: CompactStyle(display: .custom, padding: .all(10))
    )
    let innerCustom = store.addNode(style: CompactStyle(display: .custom))
    let innerLeaf = store.addNode(style: CompactStyle())
    let chipA = store.addNode(style: CompactStyle(width: .points(120), height: .points(28)))
    let chipB = store.addNode(style: CompactStyle(width: .points(120), height: .points(28)))
    let cleanSibling = store.addNode(style: CompactStyle(height: .points(24)))

    store.setChildren([innerLeaf], for: innerCustom)
    store.setChildren([innerCustom, chipA, chipB], for: outerFlow)
    store.setChildren([outerFlow, cleanSibling], for: root)

    var leafProbes = 0
    let measureLeaf: LeafMeasure = { id, _, _ in
      if id == innerLeaf {
        leafProbes += 1
        return LeafMeasurement(size: SIMD2(100, 28), firstBaseline: 20)
      }
      return .zero
    }

    let customSolver = Self.makeNestedFlowSolver(innerCustom: innerCustom)

    // Frame 0: Single pass lays out outerFlow, nested innerCustom, innerLeaf, and chips accurately!
    store.computeLayout(
      root: root, availableWidth: 316, availableHeight: 400,
      measureLeaf: measureLeaf, customContainer: customSolver
    )
    // outerFlow inner width = 300 - 20 = 280.
    // Row 0: innerCustom (112) + gap (10) + chipA (120) = 242 <= 280.
    // Row 1: chipB (120) wraps to y = 28 + 10 = 38 (+ 10 padding = 48)!
    expectRect(store.layout(of: outerFlow), x: 8, y: 8, w: 300, h: 86)
    expectRect(store.layout(of: innerCustom), x: 10, y: 10, w: 112, h: 28)
    expectRect(store.layout(of: innerLeaf), x: 6, y: 0, w: 100, h: 28)
    expectRect(store.layout(of: chipA), x: 132, y: 10, w: 120, h: 28)
    expectRect(store.layout(of: chipB), x: 10, y: 48, w: 120, h: 28)
    expectRect(store.layout(of: cleanSibling), x: 8, y: 104, w: 300, h: 24)
    expectApprox(store.firstBaseline(of: innerCustom) ?? -1, 20)
    #expect(store.explain(node: outerFlow)?.display == .custom)
    #expect(store.explain(node: innerCustom)?.reason.contains("custom container") == true)

    // Incremental update: mutate ONLY chipB -> innerCustom & cleanSibling hit cache!
    let probesAfterFrame0 = leafProbes
    store.setStyle(CompactStyle(width: .points(140), height: .points(28)), for: chipB)
    store.computeLayout(
      root: root, availableWidth: 316, availableHeight: 400,
      measureLeaf: measureLeaf, customContainer: customSolver
    )
    #expect(leafProbes == probesAfterFrame0)
    #expect(store.lastCacheHitCount >= 2)
    expectRect(store.layout(of: chipB), x: 10, y: 48, w: 140, h: 28)
  }

  private static func makeNestedFlowSolver(innerCustom: LayoutNodeID) -> CustomContainerSolver {
    { id, availW, availH, driver in
      if id == innerCustom {
        guard let child = driver.childID(at: 0) else { return .zero }
        let m = driver.measureChild(child, availableWidth: availW, availableHeight: availH)
        driver.placeChild(child, x: 6, y: 0, width: m.size.x, height: m.size.y)
        return LeafMeasurement(
          size: SIMD2(m.size.x + 12, m.size.y),
          firstBaseline: m.firstBaseline,
          lastBaseline: m.lastBaseline
        )
      }
      let limit = availW.definiteValue ?? 1_000
      let gap: Float = 10
      var curX: Float = 0
      var curY: Float = 0
      var lineH: Float = 0
      var maxW: Float = 0
      for i in 0..<driver.childCount {
        guard let child = driver.childID(at: i) else { continue }
        let m = driver.measureChild(child, availableWidth: .maxContent, availableHeight: availH)
        if curX > 0 && curX + gap + m.size.x > limit {
          curX = 0
          curY += lineH + gap
          lineH = 0
        }
        let placeX = curX > 0 ? (curX + gap) : 0
        driver.placeChild(child, x: placeX, y: curY, width: m.size.x, height: m.size.y)
        curX = placeX + m.size.x
        lineH = max(lineH, m.size.y)
        maxW = max(maxW, curX)
      }
      return LeafMeasurement(size: SIMD2(maxW, curY + lineH))
    }
  }

  @Test("CompactStyle and all Phase 31 primitives remain compact and BitwiseCopyable")
  func compactStyleMemoryLayoutInvariants() {
    func assertBitwiseCopyable<T: BitwiseCopyable>(_: T.Type) {}
    assertBitwiseCopyable(AvailableSpace.self)
    assertBitwiseCopyable(LeafMeasurement.self)
    assertBitwiseCopyable(AutoMarginEdges.self)
    assertBitwiseCopyable(AlignContent.self)
    assertBitwiseCopyable(OverflowMode.self)
    assertBitwiseCopyable(LayoutDirection.self)
    assertBitwiseCopyable(GridTrackMin.self)
    assertBitwiseCopyable(GridTrackMax.self)
    assertBitwiseCopyable(GridTrack.self)
    assertBitwiseCopyable(GridAutoRepeatMode.self)
    assertBitwiseCopyable(CompactStyle.self)

    // Verify CompactStyle stays compact (well under 256 bytes).
    #expect(MemoryLayout<CompactStyle>.size <= 200)
  }
}
