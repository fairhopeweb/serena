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
        padding: EdgeInsets(top: 10, right: 20, bottom: 10, left: 20),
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
      let width = max(1, availW ?? unwrapped)
      let lines = (unwrapped / width).rounded(.up)
      return SIMD2(min(unwrapped, width), max(1, lines) * 20)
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
      let width = max(1, availW ?? textLength)
      let lines = (textLength / width).rounded(.up)
      return SIMD2(min(textLength, width), max(1, lines) * 20)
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
}
