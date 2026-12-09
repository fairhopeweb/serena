import SerenaLayout
import Testing

@Suite("SerenaLayout Edge Cases")
struct SerenaLayoutEdgeCaseTests {
  @Test("Percentage dimensions resolve against parent inner box and auto root fills availableWidth")
  func percentageDimensionsAndAutoRoot() {
    var store = LayoutStore()
    let root = store.addNode(
      style: CompactStyle(
        direction: .row,
        padding: EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20),
        height: .points(220)
      )
    )
    // Root width is `.auto` => fills availableWidth (440), inner width = 400, inner height = 200.
    let half = store.addNode(
      style: CompactStyle(width: .percent(0.5), height: .percent(0.25))
    )
    let quarter = store.addNode(
      style: CompactStyle(width: .percent(0.25), height: .percent(0.5))
    )
    store.setChildren([half, quarter], for: root)
    store.computeLayout(root: root, availableWidth: 440, availableHeight: 600)

    expectRect(store.layout(of: root), x: 0, y: 0, w: 440, h: 220)
    expectRect(store.layout(of: half), x: 20, y: 10, w: 200, h: 50)
    expectRect(store.layout(of: quarter), x: 220, y: 10, w: 100, h: 100)
  }

  @Test("CSS Flexbox §9.7 scaled flexShrink distributes overflow proportionally to basis * shrink")
  func scaledFlexShrinkProportionality() {
    var store = LayoutStore()
    let row = store.addNode(
      style: CompactStyle(direction: .row, width: .points(200), height: .points(50))
    )
    // Overflow = -100. Scaled shrink weights: A = 200 * 1 = 200, B = 100 * 2 = 200 => each shrinks by 50.
    let a = store.addNode(
      style: CompactStyle(width: .points(200), height: .points(50), flexShrink: 1)
    )
    let b = store.addNode(
      style: CompactStyle(width: .points(100), height: .points(50), flexShrink: 2)
    )
    store.setChildren([a, b], for: row)
    store.computeLayout(root: row, availableWidth: 200, availableHeight: 50)

    expectRect(store.layout(of: a), x: 0, y: 0, w: 150, h: 50)
    expectRect(store.layout(of: b), x: 150, y: 0, w: 50, h: 50)
    expectApprox(store.explain(node: a)?.flexDelta ?? 0, -50)
    expectApprox(store.explain(node: b)?.flexDelta ?? 0, -50)
  }

  @Test("CSS Grid wraps measured leaf text inside fr columns to drive auto row height")
  func gridWrappedTextAutoRowHeight() {
    var store = LayoutStore()
    let grid = store.addNode(
      style: CompactStyle(display: .grid, columnGap: 10, width: .points(310))
    )
    store.setGridTemplate(columns: [.points(100), .fr(1)], rows: [.auto], for: grid)

    let label = store.addNode(style: CompactStyle(height: .points(24)))
    let paragraph = store.addNode(style: CompactStyle())
    store.setChildren([label, paragraph], for: grid)

    // Column 1 (`fr(1)`) gets 200pt width. 500pt text wraps to 3 lines * 20pt = 60pt tall!
    let measure: LeafMeasure = { id, availW, _ in
      guard id == paragraph else {
        return .zero
      }
      let unwrapped: Float = 500
      let width: Float =
        switch availW {
        case .definite(let w): max(1, w)
        case .minContent: 20
        case .maxContent: unwrapped
        }
      let lines = (unwrapped / width).rounded(.up)
      return LeafMeasurement(size: SIMD2(min(unwrapped, width), max(1, lines) * 20))
    }
    store.computeLayout(root: grid, availableWidth: 310, availableHeight: 400, measureLeaf: measure)

    expectRect(store.layout(of: label), x: 0, y: 0, w: 100, h: 24)
    expectRect(store.layout(of: paragraph), x: 110, y: 0, w: 200, h: 60)
    expectRect(store.layout(of: grid), x: 0, y: 0, w: 310, h: 60)

    let exp = store.explain(node: paragraph)
    #expect(exp?.reason.contains("grid item") == true)
    #expect(exp?.reason.contains("measured leaf") == true)
  }

  @Test("Viewport resize and explicit markDirty invalidate cached subtrees accurately")
  func viewportResizeAndManualMarkDirty() {
    var store = LayoutStore()
    let root = store.addNode(style: CompactStyle(direction: .column))
    let dynamicText = store.addNode(style: CompactStyle())
    store.setChildren([dynamicText], for: root)

    var textLength: Float = 200
    let measure: LeafMeasure = { id, availW, _ in
      guard id == dynamicText else {
        return .zero
      }
      let width = max(1, availW.definiteValue ?? textLength)
      let lines = (textLength / width).rounded(.up)
      return LeafMeasurement(size: SIMD2(min(textLength, width), max(1, lines) * 20))
    }

    // At 200pt wide, 200pt text is 1 line (20pt).
    store.computeLayout(root: root, availableWidth: 200, availableHeight: 400, measureLeaf: measure)
    expectRect(store.layout(of: dynamicText), x: 0, y: 0, w: 200, h: 20)

    // Viewport shrinks to 100pt wide without style mutation => cache miss => 2 lines (40pt).
    store.computeLayout(root: root, availableWidth: 100, availableHeight: 400, measureLeaf: measure)
    expectRect(store.layout(of: dynamicText), x: 0, y: 0, w: 100, h: 40)

    // External text content grows to 400pt => `markDirty` invalidates leaf + root => 4 lines (80pt).
    textLength = 400
    store.markDirty(dynamicText)
    store.computeLayout(root: root, availableWidth: 100, availableHeight: 400, measureLeaf: measure)
    expectRect(store.layout(of: dynamicText), x: 0, y: 0, w: 100, h: 80)
    expectRect(store.layout(of: root), x: 0, y: 0, w: 100, h: 80)
  }

  @Test("EdgeInsets top/leading/bottom/trailing math across Flex and Block solvers")
  func edgeInsetsLeadingTrailingFlexAndBlock() {
    #expect(MemoryLayout<EdgeInsets>.size == 16)
    let asymmetric = EdgeInsets(top: 4, leading: 10, bottom: 8, trailing: 18)
    #expect(asymmetric.horizontal == 28)
    #expect(asymmetric.vertical == 12)

    var store = LayoutStore()

    // Flex row: padding(top: 6, leading: 12, bottom: 10, trailing: 20),
    // border(top: 1, leading: 2, bottom: 3, trailing: 4).
    // Total width 200 => inner width = 200 - (12 + 2 + 20 + 4) = 162.
    // Child A: width 50, margin(leading: 8, trailing: 14) => x = 14 + 8 = 22, next at 86.
    // Child B: flexGrow 1 => gets 162 - (8 + 50 + 14) = 90 at x = 86.
    let flexRow = store.addNode(
      style: CompactStyle(
        direction: .row,
        padding: EdgeInsets(top: 6, leading: 12, bottom: 10, trailing: 20),
        margin: EdgeInsets(top: 3, leading: 5, bottom: 0, trailing: 0),
        border: EdgeInsets(top: 1, leading: 2, bottom: 3, trailing: 4),
        width: .points(200),
        height: .points(80)
      )
    )
    let flexA = store.addNode(
      style: CompactStyle(
        margin: EdgeInsets(top: 4, leading: 8, bottom: 6, trailing: 14),
        width: .points(50),
        height: .points(20),
        flexShrink: 0
      )
    )
    let flexB = store.addNode(style: CompactStyle(height: .points(20), flexGrow: 1))
    store.setChildren([flexA, flexB], for: flexRow)
    store.computeLayout(root: flexRow, availableWidth: 300, availableHeight: 200)

    expectRect(store.layout(of: flexRow), x: 5, y: 3, w: 200, h: 80)
    expectRect(store.layout(of: flexA), x: 22, y: 11, w: 50, h: 20)
    expectRect(store.layout(of: flexB), x: 86, y: 7, w: 90, h: 20)

    // Block container with asymmetric padding + child margin:
    // Width 200, padding(top: 5, leading: 10, bottom: 7, trailing: 30) => innerW = 160.
    // Child margin(top: 4, leading: 12, bottom: 6, trailing: 18) => stretched width = 130, x = 22.
    let block = store.addNode(
      style: CompactStyle(
        display: .block,
        padding: EdgeInsets(top: 5, leading: 10, bottom: 7, trailing: 30),
        width: .points(200)
      )
    )
    let blockItem = store.addNode(
      style: CompactStyle(
        margin: EdgeInsets(top: 4, leading: 12, bottom: 6, trailing: 18),
        height: .points(30)
      )
    )
    store.setChildren([blockItem], for: block)
    store.computeLayout(root: block, availableWidth: 300, availableHeight: 200)

    expectRect(store.layout(of: block), x: 0, y: 0, w: 200, h: 52)
    expectRect(store.layout(of: blockItem), x: 22, y: 9, w: 130, h: 30)
  }

  @Test("EdgeInsets top/leading/bottom/trailing math in Grid solver")
  func edgeInsetsLeadingTrailingGrid() {
    var store = LayoutStore()

    // Width 240, padding(top: 8, leading: 16, bottom: 12, trailing: 24) => innerW = 200.
    // 2 columns [.fr(1), .fr(1)] => 100pt each (x = 16 and x = 116).
    // Cell 0 margin(leading: 6, trailing: 14) => stretched width = 80 at x = 22.
    // Cell 1 alignSelf .end, width 40, margin(trailing: 10) => x = 116 + 100 - 40 - 10 = 166.
    let grid = store.addNode(
      style: CompactStyle(
        display: .grid,
        padding: EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 24),
        width: .points(240)
      )
    )
    store.setGridTemplate(columns: [.fr(1), .fr(1)], rows: [.points(50)], for: grid)
    let cell0 = store.addNode(
      style: CompactStyle(
        margin: EdgeInsets(top: 5, leading: 6, bottom: 5, trailing: 14)
      )
    )
    let cell1 = store.addNode(
      style: CompactStyle(
        alignSelf: .end,
        justifySelf: .end,
        margin: EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 10),
        width: .points(40),
        height: .points(20)
      )
    )
    store.setChildren([cell0, cell1], for: grid)
    store.computeLayout(root: grid, availableWidth: 300, availableHeight: 200)

    expectRect(store.layout(of: grid), x: 0, y: 0, w: 240, h: 70)
    expectRect(store.layout(of: cell0), x: 22, y: 13, w: 80, h: 40)
    expectRect(store.layout(of: cell1), x: 166, y: 34, w: 40, h: 20)
  }
}
