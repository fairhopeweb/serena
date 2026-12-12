import Testing

@testable import SerenaLayout

@Suite("Retained layout boundaries and dirty-region solving")
struct IncrementalLayoutTests {
  @Test("A local edit replays the parent's proposal and preserves sibling placement")
  func fixedContainer() {
    var store = LayoutStore(recordExplanations: true)
    let root = store.addNode(style: CompactStyle(alignItems: .center, gap: 4))
    let header = store.addNode(style: CompactStyle(width: .points(100), height: .points(30)))
    let card = store.addNode(
      style: CompactStyle(
        display: .block, padding: .all(4), width: .points(180), height: .points(64)
      )
    )
    let text = store.addNode()
    let rule = store.addNode(style: CompactStyle(height: .points(1)))
    store.setChildren([text, rule], for: card)
    store.setChildren([header, card], for: root)
    var height: Float = 12
    var calls = 0
    let measure: LeafMeasure = { id, width, _ in
      #expect(id == text)
      #expect(width == .definite(172))
      calls += 1
      return LeafMeasurement(size: SIMD2(172, height))
    }
    store.computeLayout(root: root, availableWidth: 300, availableHeight: 200, measureLeaf: measure)
    #expect(store.lastLayoutStats.rootSolves == 1)
    let cardBefore = store.explain(node: card)
    #expect(cardBefore?.finalRect == LayoutRect(x: 60, y: 34, width: 180, height: 64))
    #expect(store.absoluteLayout(of: rule).y == 50)
    height = 24
    calls = 0
    store.markDirty(text)
    store.markDirty(text)
    #expect(store.isDirty(root) == true)
    store.computeLayout(root: root, availableWidth: 300, availableHeight: 200, measureLeaf: measure)
    let stats = store.lastLayoutStats
    #expect(stats.rootSolves == 0)
    #expect(stats.subtreeSolves == 1)
    #expect(stats.measuredNodes == 2)
    #expect(stats.leafMeasurements == calls && calls == 1)
    #expect(store.isDirty(root) == false)
    #expect(store.absoluteLayout(of: rule).y == 62)
    let cardAfter = store.explain(node: card)
    #expect(cardAfter?.reason == cardBefore?.reason)
    #expect(cardAfter?.finalRect == cardBefore?.finalRect)
    #expect(cardAfter?.intrinsicSize.y == 33)
    store.invalidateAll()
    store.computeLayout(root: root, availableWidth: 300, availableHeight: 200, measureLeaf: measure)
    #expect(store.lastLayoutStats.measuredNodes > stats.measuredNodes)
    #expect(store.explain(node: card) == cardAfter)
    #expect(store.absoluteLayout(of: rule).y == 62)
  }

  @Test("A changed propagated text baseline requires a root solve even for a fixed box")
  func baselinePropagation() {
    var store = LayoutStore()
    let root = store.addNode(style: CompactStyle(display: .block))
    let row = store.addNode(
      style: CompactStyle(display: .block, width: .points(120), height: .points(24))
    )
    let text = store.addNode()
    store.setChildren([text], for: row)
    store.setChildren([row], for: root)
    var baseline: Float = 10
    let measure: LeafMeasure = { _, _, _ in
      LeafMeasurement(size: SIMD2(40, 18), firstBaseline: baseline)
    }
    store.computeLayout(root: root, availableWidth: 200, availableHeight: 80, measureLeaf: measure)
    #expect(store.firstBaseline(of: root) == 10)
    baseline = 15
    store.markDirty(text)
    store.computeLayout(root: root, availableWidth: 200, availableHeight: 80, measureLeaf: measure)
    #expect(store.lastLayoutStats.subtreeSolves == 1)
    #expect(store.lastLayoutStats.rootSolves == 1)
    #expect(store.firstBaseline(of: root) == 15)
    #expect(store.lastBaseline(of: root) == 15)
  }

  @Test("Order, viewport, duplicate paths and recycled identities cannot use stale proposals")
  func structuralChanges() {
    var store = LayoutStore()
    let root = store.addNode(style: CompactStyle(width: .points(200), height: .points(160)))
    let group = store.addNode(style: CompactStyle(width: .points(150), height: .points(60)))
    let a = store.addNode(style: CompactStyle(height: .points(10)))
    let b = store.addNode(style: CompactStyle(height: .points(12)))
    store.setChildren([a, b], for: group)
    store.setChildren([group], for: root)
    store.computeLayout(root: root, availableWidth: 200, availableHeight: 160)
    store.markDirty(a)
    store.computeLayout(root: root, availableWidth: 220, availableHeight: 160)
    expectRootTraversal(store)
    store.setChildren([b, a], for: group)
    store.computeLayout(root: root, availableWidth: 220, availableHeight: 160)
    expectRootTraversal(store)
    #expect(store.layout(of: a).y == 12)
    store.markDirty(a)
    store.markDirty(b)
    store.computeLayout(root: root, availableWidth: 220, availableHeight: 160)
    expectRootTraversal(store)
    store.markDirty(b)
    store.removeNode(b)
    let c = store.addNode(style: CompactStyle(height: .points(19)))
    #expect(c == b)
    store.setChildren([c, a], for: group)
    store.computeLayout(root: root, availableWidth: 220, availableHeight: 160)
    expectRootTraversal(store)
    #expect(store.layout(of: a).y == 19)
    store.setStyle(CompactStyle(width: .points(175), height: .points(60)), for: group)
    store.markDirty(a)
    store.computeLayout(root: root, availableWidth: 220, availableHeight: 160)
    expectRootTraversal(store)
    #expect(store.layout(of: a).width == 175)
  }

  @Test("Warmed passes reuse arena and scratch buffers and explanation replay preserves stats")
  func warmReuse() {
    var store = LayoutStore()
    let root = store.addNode()
    let region = store.addNode(style: CompactStyle(width: .points(80), height: .points(50)))
    let leaf = store.addNode(style: CompactStyle(width: .points(60), height: .points(12)))
    store.setChildren([leaf], for: region)
    store.setChildren([region], for: root)
    store.computeLayout(root: root, availableWidth: 80, availableHeight: 120)
    let bytes = store.estimatedArenaBytes
    let capacity = store.solver.flexItemsScratch.capacity
    for frame in 0..<128 {
      let edited = frame.isMultiple(of: 4)
      if edited { store.markDirty(leaf) }
      store.computeLayout(root: root, availableWidth: 80, availableHeight: 120)
      #expect(store.lastLayoutStats.rootSolves == 0)
      #expect(store.lastLayoutStats.subtreeSolves == (edited ? 1 : 0))
      #expect(store.lastLayoutStats.measuredNodes == (edited ? 2 : 0))
    }
    #expect(store.estimatedArenaBytes == bytes)
    #expect(store.solver.flexItemsScratch.count == 0)
    #expect(store.solver.flexItemsScratch.capacity == capacity)
    #expect(store.explanationCapacity == 0)
    let stats = store.lastLayoutStats
    let explanation = store.explain(node: region)
    #expect(explanation?.reason.contains("flex column item") == true)
    #expect(store.lastLayoutStats == stats)
  }

  enum ParentCase: CaseIterable, Sendable {
    case baseline, grid, percent, custom, nested
  }

  @Test("Parent dependencies match forced-full layout", arguments: ParentCase.allCases)
  func parentDependencies(_ scenario: ParentCase) {
    var store = LayoutStore()
    var parent = CompactStyle(direction: .row, alignItems: .start)
    var box = CompactStyle(display: .block, width: .points(100), height: .points(48))
    var custom: CustomContainerSolver?
    switch scenario {
    case .baseline: parent.alignItems = .firstBaseline
    case .grid: parent.display = .grid
    case .percent: box.minWidth = .percent(0.75)
    case .custom:
      parent.display = .custom
      custom = { _, _, _, driver in
        if let child = driver.childID(at: 0) {
          driver.placeChild(child, x: 8, y: 3, width: 100, height: 48)
        }
        return LeafMeasurement(size: SIMD2(120, 64))
      }
    case .nested: break
    }
    let root = store.addNode(style: parent)
    let container = store.addNode(style: box)
    let text = store.addNode()
    let rule = store.addNode(style: CompactStyle(height: .points(1)))
    store.setChildren([text, rule], for: container)
    if scenario == .nested {
      let outer = store.addNode(
        style: CompactStyle(padding: .all(4), width: .points(120), height: .points(64))
      )
      store.setChildren([container], for: outer)
      store.setChildren([outer], for: root)
    } else {
      store.setChildren([container], for: root)
    }
    var height: Float = 12
    let measure: LeafMeasure = { _, _, _ in
      LeafMeasurement(size: SIMD2(70, height), firstBaseline: 10, lastBaseline: 10)
    }
    for step in 0..<3 {
      if step == 1 {
        height = 20
        store.markDirty(text)
      } else if step == 2 {
        store.invalidateAll()
      }
      let ruleBefore = store.absoluteLayout(of: rule)
      let previousBaseline = store.firstBaseline(of: root)
      store.computeLayout(
        root: root, availableWidth: 200, availableHeight: 120,
        measureLeaf: measure, customContainer: custom
      )
      if step == 1 {
        if scenario == .nested {
          #expect(store.lastLayoutStats.rootSolves == 0)
          #expect(store.lastLayoutStats.subtreeSolves == 1)
          #expect(store.lastLayoutStats.computedNodes == 2)
        } else {
          expectRootTraversal(store)
        }
        #expect(store.absoluteLayout(of: rule).y == ruleBefore.y + 8)
      } else if step == 2 {
        #expect(store.absoluteLayout(of: rule) == ruleBefore)
        #expect(store.firstBaseline(of: root) == previousBaseline)
      }
    }
  }

  private func expectRootTraversal(_ store: borrowing LayoutStore) {
    #expect(store.lastLayoutStats.rootSolves == 1)
    #expect(store.lastLayoutStats.subtreeSolves == 0)
  }
}
