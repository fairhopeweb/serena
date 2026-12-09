import SerenaLayout
import Testing

internal func expectApprox(
  _ actual: Float,
  _ expected: Float,
  tolerance: Float = 1e-3,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  #expect(
    abs(actual - expected) <= tolerance,
    "Expected \(expected) +/- \(tolerance), got \(actual)",
    sourceLocation: sourceLocation
  )
}

internal func expectRect(
  _ actual: LayoutRect,
  x: Float,
  y: Float,
  w: Float,
  h: Float,
  tolerance: Float = 1e-3,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  expectApprox(actual.x, x, tolerance: tolerance, sourceLocation: sourceLocation)
  expectApprox(actual.y, y, tolerance: tolerance, sourceLocation: sourceLocation)
  expectApprox(actual.width, w, tolerance: tolerance, sourceLocation: sourceLocation)
  expectApprox(actual.height, h, tolerance: tolerance, sourceLocation: sourceLocation)
}

@Suite("SerenaLayout")
struct SerenaLayoutTests {
  @Test("Phase 0 backwards-compatible primitives and CompactStyle defaults")
  func phase0BackwardsCompatibility() {
    let id = LayoutNodeID(rawValue: 7)
    #expect(id.rawValue == 7)

    let rect = LayoutRect(x: 1, y: 2, width: 30, height: 40)
    #expect(rect.simd == SIMD4<Float>(1, 2, 30, 40))
    #expect(LayoutRect.zero == LayoutRect(x: 0, y: 0, width: 0, height: 0))

    let insets = EdgeInsets.all(6)
    #expect(insets == EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))
    #expect(EdgeInsets.zero == EdgeInsets())

    let rowStyle = CompactStyle(direction: .row, gap: 12)
    #expect(rowStyle.direction == .row)
    #expect(rowStyle.gap == 12)
    #expect(rowStyle.width == .auto)

    let sized = CompactStyle(
      direction: .column,
      padding: .all(8),
      gap: 4,
      width: 120,
      height: 60,
      flexGrow: 1,
      flexShrink: 0
    )
    #expect(sized.width == .points(120))
    #expect(sized.height == .points(60))
    #expect(sized.padding == .all(8))
    #expect(sized.gap == 4)
    #expect(sized.flexGrow == 1)
    #expect(sized.flexShrink == 0)
  }

  @Test("Flex row and column distribute flexGrow, flexShrink, gaps, padding, margins, and min/max")
  func flexRowColumnGrowShrinkAndClamps() {
    var store = LayoutStore()

    // Row with padding(10), gap(10), total width 340 => inner 320, minus 20 gaps = 300.
    // Child A: fixed 60. Child B: flexGrow 1, maxWidth 80 (clamps!). Child C: flexGrow 1 (gets rest = 160).
    let root = store.addNode(
      style: CompactStyle(
        direction: .row,
        padding: .all(10),
        gap: 10,
        width: .points(340),
        height: .points(80)
      )
    )
    let a = store.addNode(
      style: CompactStyle(
        margin: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0),
        width: .points(60),
        height: .points(40),
        flexShrink: 0
      )
    )
    let b = store.addNode(
      style: CompactStyle(
        height: .points(40),
        maxWidth: .points(80),
        flexGrow: 1
      )
    )
    let c = store.addNode(
      style: CompactStyle(
        height: .points(40),
        flexGrow: 1
      )
    )
    store.setChildren([a, b, c], for: root)
    store.computeLayout(root: root, availableWidth: 500, availableHeight: 500)

    expectRect(store.layout(of: a), x: 10, y: 10, w: 60, h: 40)
    expectRect(store.layout(of: b), x: 80, y: 10, w: 80, h: 40)
    expectRect(store.layout(of: c), x: 170, y: 10, w: 160, h: 40)

    // Column shrink test with margins & minHeight clamp:
    // Container inner height 200; S1 base 200 shrink 1 minHeight 140 (clamps at 140);
    // S2 base 100 shrink 1 margin(top: 10, bottom: 10) => remaining 200 - 140 - 20 = 40.
    let col = store.addNode(
      style: CompactStyle(direction: .column, width: .points(100), height: .points(200))
    )
    let s1 = store.addNode(
      style: CompactStyle(height: .points(200), minHeight: .points(140), flexShrink: 1)
    )
    let s2 = store.addNode(
      style: CompactStyle(
        margin: EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0),
        height: .points(100),
        flexShrink: 1
      )
    )
    store.setChildren([s1, s2], for: col)
    store.computeLayout(root: col, availableWidth: 100, availableHeight: 200)

    expectRect(store.layout(of: s1), x: 0, y: 0, w: 100, h: 140)
    expectRect(store.layout(of: s2), x: 0, y: 150, w: 100, h: 40)

    let expB = store.explain(node: b)
    #expect(expB?.clampedByMinMax == true)
    expectApprox(expB?.flexDelta ?? 0, 80)

    let expS1 = store.explain(node: s1)
    #expect(expS1?.clampedByMinMax == true)
    expectApprox(expS1?.flexDelta ?? 0, -60)
  }

  @Test("Flex wrap breaks items cleanly across multiple lines with rowGap and columnGap")
  func flexWrapMultipleLines() {
    var store = LayoutStore()
    let root = store.addNode(
      style: CompactStyle(
        direction: .row,
        wrap: .wrap,
        rowGap: 8,
        columnGap: 10,
        width: .points(200)
      )
    )

    var boxes: [LayoutNodeID] = []
    for _ in 0..<5 {
      boxes.append(
        store.addNode(style: CompactStyle(width: .points(60), height: .points(30), flexShrink: 0))
      )
    }
    store.setChildren(boxes, for: root)
    store.computeLayout(root: root, availableWidth: 400, availableHeight: 400)

    // Line 0: 3 boxes (60 + 10 + 60 + 10 + 60 = 200). Line 1: 2 boxes at y = 38.
    expectRect(store.layout(of: root), x: 0, y: 0, w: 200, h: 68)
    expectRect(store.layout(of: boxes[0]), x: 0, y: 0, w: 60, h: 30)
    expectRect(store.layout(of: boxes[1]), x: 70, y: 0, w: 60, h: 30)
    expectRect(store.layout(of: boxes[2]), x: 140, y: 0, w: 60, h: 30)
    expectRect(store.layout(of: boxes[3]), x: 0, y: 38, w: 60, h: 30)
    expectRect(store.layout(of: boxes[4]), x: 70, y: 38, w: 60, h: 30)

    let line1Exp = store.explain(node: boxes[3])
    #expect(line1Exp?.reason.contains("wrapped line 1") == true)
  }

  @Test("JustifyContent modes and alignItems/alignSelf positioning")
  func justifyContentAndCrossAlignment() {
    var store = LayoutStore()
    let modes: [(JustifyContent, [Float])] = [
      (.start, [0, 40, 80]),
      (.center, [90, 130, 170]),
      (.end, [180, 220, 260]),
      (.spaceBetween, [0, 130, 260]),
      (.spaceAround, [30, 130, 230]),
      (.spaceEvenly, [45, 130, 215]),
    ]

    for (mode, expectedX) in modes {
      let row = store.addNode(
        style: CompactStyle(
          direction: .row,
          alignItems: .center,
          justifyContent: mode,
          width: .points(300),
          height: .points(100)
        )
      )
      let c0 = store.addNode(style: CompactStyle(width: .points(40), height: .points(20)))
      let c1 = store.addNode(
        style: CompactStyle(alignSelf: .end, width: .points(40), height: .points(20))
      )
      let c2 = store.addNode(
        style: CompactStyle(alignSelf: .stretch, width: .points(40))
      )
      store.setChildren([c0, c1, c2], for: row)
      store.computeLayout(root: row, availableWidth: 300, availableHeight: 100)

      expectRect(store.layout(of: c0), x: expectedX[0], y: 40, w: 40, h: 20)
      expectRect(store.layout(of: c1), x: expectedX[1], y: 80, w: 40, h: 20)
      expectRect(store.layout(of: c2), x: expectedX[2], y: 0, w: 40, h: 100)
    }
  }

  @Test("CSS Grid solves mixed points, fr, and auto tracks with column and row spans")
  func cssGridMixedTracksAndSpans() {
    var store = LayoutStore()
    // Width = 420, columnGap = 10 (2 gaps = 20), padding = 0.
    // Cols: [.points(100), .auto (child width 60), .fr(1), .fr(2)]? Let's test 3 cols + spans:
    // Cols: [.points(100), .auto (80), .fr(1)] with width 400 and colGap 10 (20 total) => fr(1) = 200.
    // Wait: test [.points(80), .auto, .fr(1), .fr(2)] in 430 with colGap 10 (30 gaps):
    // non-fr = 80 + 50 (auto) = 130 => free = 430 - 30 - 130 = 270 => fr(1)=90, fr(2)=180!
    let grid = store.addNode(
      style: CompactStyle(
        display: .grid,
        rowGap: 10,
        columnGap: 10,
        width: .points(430)
      )
    )
    store.setGridTemplate(
      columns: [.points(80), .auto, .fr(1), .fr(2)],
      rows: [.points(40), .auto],
      for: grid
    )

    // Row 0:
    // A: col 0..2 (span 2 => 80 + 10 + 50 = 140), row 0 (height 40)
    // B: col 2 (90), row 0..2 (span 2 => 40 + 10 + 60 = 110)
    // C: col 3 (180), row 0 (height 40)
    // Row 1:
    // D: col 0 (80), row 1 (height 60 -> sets auto row 1 height to 60)
    // E: col 1 (auto col width = 50!), row 1 (height 30 -> stretches to 60)
    // F: skips occupied col 2 (held by B!), lands at col 3 (180), row 1!
    let a = store.addNode(style: CompactStyle(gridColumnSpan: 2, gridRowSpan: 1))
    let b = store.addNode(style: CompactStyle(gridColumnSpan: 1, gridRowSpan: 2))
    let c = store.addNode(style: CompactStyle())
    let d = store.addNode(style: CompactStyle(height: .points(60)))
    let e = store.addNode(style: CompactStyle(width: .points(50), height: .points(30)))
    let f = store.addNode(style: CompactStyle())
    store.setChildren([a, b, c, d, e, f], for: grid)

    store.computeLayout(root: grid, availableWidth: 430, availableHeight: 400)

    expectRect(store.layout(of: grid), x: 0, y: 0, w: 430, h: 110)
    expectRect(store.layout(of: a), x: 0, y: 0, w: 140, h: 40)
    expectRect(store.layout(of: b), x: 150, y: 0, w: 90, h: 110)
    expectRect(store.layout(of: c), x: 250, y: 0, w: 180, h: 40)
    expectRect(store.layout(of: d), x: 0, y: 50, w: 80, h: 60)
    expectRect(store.layout(of: e), x: 90, y: 50, w: 50, h: 30)
    expectRect(store.layout(of: f), x: 250, y: 50, w: 180, h: 60)

    let expA = store.explain(node: a)
    #expect(expA?.reason.contains("col 0..<2, row 0..<1") == true)
    let expF = store.explain(node: f)
    #expect(expF?.reason.contains("col 3..<4, row 1..<2") == true)
  }

  @Test("Absolute positioning handles top/left, right/bottom, stretch insets, and absoluteLayout")
  func absolutePositioningAndNestedOriginAccumulation() {
    var store = LayoutStore()
    let root = store.addNode(
      style: CompactStyle(
        direction: .column,
        padding: .all(20),
        width: .points(500),
        height: .points(400)
      )
    )
    let panel = store.addNode(
      style: CompactStyle(
        border: .all(4),
        width: .points(400),
        height: .points(300)
      )
    )
    // Padding box of `panel` is x: 4, y: 4, w: 392, h: 292.
    let topLeft = store.addNode(
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: 10, left: 15),
        width: .points(80),
        height: .points(40)
      )
    )
    let bottomRight = store.addNode(
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(right: 12, bottom: 8),
        width: .points(60),
        height: .points(30)
      )
    )
    let stretched = store.addNode(
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: 10, right: 20, bottom: 30, left: 40)
      )
    )
    let hidden = store.addNode(
      style: CompactStyle(display: .none, width: .points(100), height: .points(100))
    )

    store.setChildren([topLeft, bottomRight, stretched, hidden], for: panel)
    store.setChildren([panel], for: root)
    store.computeLayout(root: root, availableWidth: 500, availableHeight: 400)

    // Relative to `panel`:
    expectRect(store.layout(of: topLeft), x: 19, y: 14, w: 80, h: 40)
    expectRect(store.layout(of: bottomRight), x: 324, y: 258, w: 60, h: 30)
    expectRect(store.layout(of: stretched), x: 44, y: 14, w: 332, h: 252)
    expectRect(store.layout(of: hidden), x: 0, y: 0, w: 0, h: 0)

    // Accumulated absolute coordinates from `root` (panel is at (20, 20)):
    expectRect(store.absoluteLayout(of: topLeft), x: 39, y: 34, w: 80, h: 40)
    expectRect(store.absoluteLayout(of: bottomRight), x: 344, y: 278, w: 60, h: 30)

    let expAbs = store.explain(node: bottomRight)
    #expect(expAbs?.reason.contains("absolute positioned via insets (right, bottom)") == true)
    let expHidden = store.explain(node: hidden)
    #expect(expHidden?.display == DisplayMode.none)
    #expect(expHidden?.reason.contains("collapsed to zero") == true)
  }

  @Test("Block layout and aspectRatio sizing")
  func blockLayoutAndAspectRatio() {
    var store = LayoutStore()
    let block = store.addNode(
      style: CompactStyle(
        display: .block,
        padding: EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12),
        width: .points(224)
      )
    )
    // Inner width = 200. Child 1 stretches width to 200, aspectRatio 2.0 => height 100.
    let video = store.addNode(style: CompactStyle(aspectRatio: 2.0))
    let caption = store.addNode(
      style: CompactStyle(
        margin: EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0),
        height: .points(24)
      )
    )
    store.setChildren([video, caption], for: block)
    store.computeLayout(root: block, availableWidth: 400, availableHeight: 400)

    expectRect(store.layout(of: video), x: 12, y: 10, w: 200, h: 100)
    expectRect(store.layout(of: caption), x: 12, y: 118, w: 200, h: 24)
    expectRect(store.layout(of: block), x: 0, y: 0, w: 224, h: 152)

    let videoExp = store.explain(node: video)
    #expect(videoExp?.reason.contains("aspectRatio applied") == true)
  }

  @Test("Leaf measurement callback wraps text height dynamically based on available width")
  func leafMeasurementTextWrapping() {
    var store = LayoutStore()
    let row = store.addNode(
      style: CompactStyle(direction: .row, gap: 10, width: .points(310))
    )
    let icon = store.addNode(
      style: CompactStyle(width: .points(100), height: .points(40), flexShrink: 0)
    )
    let text = store.addNode(
      style: CompactStyle(padding: .all(10), flexGrow: 1, flexShrink: 1)
    )
    store.setChildren([icon, text], for: row)

    // Simulated 540pt unwrapped text with 20pt line height:
    // Available content width inside `text` = 200 (flex slot) - 20 (padding) = 180pt => 3 lines = 60pt.
    // Total border-box height of `text` = 60 + 20 = 80pt!
    let measureText: LeafMeasure = { nodeID, availW, _ in
      guard nodeID == text else {
        return .zero
      }
      let unwrappedWidth: Float = 540
      let lineHeight: Float = 20
      switch availW {
      case .definite(let width) where width > 0:
        let lines = (unwrappedWidth / width).rounded(.up)
        return LeafMeasurement(size: SIMD2(min(unwrappedWidth, width), max(1, lines) * lineHeight))
      case .minContent:
        return LeafMeasurement(size: SIMD2(60, (unwrappedWidth / 60).rounded(.up) * lineHeight))
      default:
        return LeafMeasurement(size: SIMD2(unwrappedWidth, lineHeight))
      }
    }

    store.computeLayout(
      root: row,
      availableWidth: 310,
      availableHeight: 400,
      measureLeaf: measureText
    )

    expectRect(store.layout(of: icon), x: 0, y: 0, w: 100, h: 40)
    expectRect(store.layout(of: text), x: 110, y: 0, w: 200, h: 80)
    expectRect(store.layout(of: row), x: 0, y: 0, w: 310, h: 80)

    let textExp = store.explain(node: text)
    #expect(textExp?.reason.contains("measured leaf") == true)
    expectApprox(textExp?.intrinsicSize.y ?? 0, 80)
  }

  @Test("Incremental dirty cache skips clean subtrees and invalidates cleanly on mutation")
  func incrementalDirtyCacheAndNodeRemoval() {
    var store = LayoutStore()
    let root = store.addNode(
      style: CompactStyle(direction: .column, gap: 10, width: .points(300), height: .points(300))
    )
    let cleanBranch = store.addNode(style: CompactStyle(direction: .row, height: .points(80)))
    let cleanLeaf = store.addNode(style: CompactStyle(flexGrow: 1))
    let dirtyBranch = store.addNode(style: CompactStyle(direction: .row, height: .points(80)))
    let dirtyLeaf = store.addNode(style: CompactStyle(width: .points(100), height: .points(40)))
    let siblingLeaf = store.addNode(style: CompactStyle(height: .points(40), flexGrow: 1))

    store.setChildren([cleanLeaf], for: cleanBranch)
    store.setChildren([dirtyLeaf, siblingLeaf], for: dirtyBranch)
    store.setChildren([cleanBranch, dirtyBranch], for: root)

    var cleanLeafMeasures = 0
    let measure: LeafMeasure = { id, availW, _ in
      if id == cleanLeaf {
        cleanLeafMeasures += 1
        return LeafMeasurement(size: SIMD2(availW.definiteValue ?? 100, 30))
      }
      return .zero
    }

    // Pass 1: cold solve computes entire tree.
    store.computeLayout(root: root, availableWidth: 300, availableHeight: 300, measureLeaf: measure)
    #expect(store.lastComputedNodeCount == store.liveNodeCount)
    #expect(cleanLeafMeasures > 0)
    expectRect(store.layout(of: siblingLeaf), x: 100, y: 0, w: 200, h: 40)
    let measuresAfterPass1 = cleanLeafMeasures

    // Pass 2: unchanged tree + unchanged constraints => root hits cache immediately.
    store.computeLayout(root: root, availableWidth: 300, availableHeight: 300, measureLeaf: measure)
    #expect(store.lastCacheHitCount == 1)
    #expect(store.lastComputedNodeCount == 0)
    #expect(cleanLeafMeasures == measuresAfterPass1)

    // Pass 3: mutate ONLY `dirtyLeaf`; `cleanBranch` stays clean and hits cache!
    store.setStyle(CompactStyle(width: .points(140), height: .points(40)), for: dirtyLeaf)
    #expect(store.isDirty(dirtyLeaf) == true)
    #expect(store.isDirty(dirtyBranch) == true)
    #expect(store.isDirty(root) == true)
    #expect(store.isDirty(cleanBranch) == false)
    #expect(store.isDirty(cleanLeaf) == false)

    store.computeLayout(root: root, availableWidth: 300, availableHeight: 300, measureLeaf: measure)
    #expect(store.lastCacheHitCount >= 1)
    #expect(cleanLeafMeasures == measuresAfterPass1)
    expectRect(store.layout(of: dirtyLeaf), x: 0, y: 0, w: 140, h: 40)
    expectRect(store.layout(of: siblingLeaf), x: 140, y: 0, w: 160, h: 40)
    expectRect(store.absoluteLayout(of: cleanLeaf), x: 0, y: 0, w: 300, h: 80)

    // Verify `removeNode` detaches cleanly, clears explanation, and recycles slots.
    store.removeNode(dirtyLeaf)
    #expect(store.explain(node: dirtyLeaf) == nil)
    store.computeLayout(root: root, availableWidth: 300, availableHeight: 300, measureLeaf: measure)
    expectRect(store.layout(of: siblingLeaf), x: 0, y: 0, w: 300, h: 40)

    let reused = store.addNode(style: CompactStyle(width: .points(20), height: .points(20)))
    #expect(reused == dirtyLeaf)
  }
}
