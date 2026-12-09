import SerenaLayout
import Testing

@Suite("Phase 31: Baselines, Flexbox & AspectRatio")
struct Phase31FlexAndBaselineTests {
  @Test("Row Flex .firstBaseline aligns mixed 11pt/14pt/24pt text + icon and expands line cross")
  func rowFlexFirstBaselineAlignment() {
    var store = LayoutStore()
    let row = store.addNode(
      style: CompactStyle(
        direction: .row,
        alignItems: .firstBaseline,
        columnGap: 8,
        width: .points(300)
      )
    )
    let t11 = store.addNode(style: CompactStyle())
    let t14 = store.addNode(style: CompactStyle())
    let t24 = store.addNode(style: CompactStyle())
    let deepDesc = store.addNode(style: CompactStyle())
    let icon = store.addNode(style: CompactStyle(width: .points(16), height: .points(16)))
    store.setChildren([t11, t14, t24, deepDesc, icon], for: row)

    let measure: LeafMeasure = { id, _, _ in
      switch id {
      case t11: return LeafMeasurement(size: SIMD2(40, 14), firstBaseline: 11)
      case t14: return LeafMeasurement(size: SIMD2(50, 18), firstBaseline: 14)
      case t24: return LeafMeasurement(size: SIMD2(60, 30), firstBaseline: 24)
      case deepDesc: return LeafMeasurement(size: SIMD2(40, 32), firstBaseline: 18)
      default: return .zero
      }
    }
    store.computeLayout(root: row, availableWidth: 300, availableHeight: 200, measureLeaf: measure)

    // maxAscent = 24 (t24), maxDescent = max(3, 4, 6, 14, 0) = 14 (deepDesc) => row height = 38!
    expectRect(store.layout(of: row), x: 0, y: 0, w: 300, h: 38)
    expectApprox(store.layout(of: t11).y + 11, 24)
    expectApprox(store.layout(of: t14).y + 14, 24)
    expectApprox(store.layout(of: t24).y + 24, 24)
    expectApprox(store.layout(of: deepDesc).y + 18, 24)
    expectApprox(store.layout(of: icon).y + 16, 24)
    expectApprox(store.firstBaseline(of: row) ?? -1, 24)
    expectApprox(store.firstBaseline(of: t24) ?? -1, 24)
  }

  @Test("Row Flex .lastBaseline aligns multi-line text and nested VStack propagates baselines")
  func lastBaselineAndNestedContainerPropagation() {
    var store = LayoutStore()
    let row = store.addNode(
      style: CompactStyle(
        direction: .row,
        alignItems: .lastBaseline,
        columnGap: 10,
        width: .points(240)
      )
    )
    let single = store.addNode(style: CompactStyle())
    let nestedCol = store.addNode(
      style: CompactStyle(
        direction: .column,
        padding: EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0),
        rowGap: 6
      )
    )
    let line1 = store.addNode(style: CompactStyle())
    let line2 = store.addNode(style: CompactStyle())
    store.setChildren([line1, line2], for: nestedCol)
    store.setChildren([single, nestedCol], for: row)

    let measure: LeafMeasure = { id, _, _ in
      switch id {
      case single: return LeafMeasurement(size: SIMD2(60, 18), firstBaseline: 14, lastBaseline: 14)
      case line1: return LeafMeasurement(size: SIMD2(80, 20), firstBaseline: 16, lastBaseline: 16)
      case line2: return LeafMeasurement(size: SIMD2(80, 16), firstBaseline: 12, lastBaseline: 12)
      default: return .zero
      }
    }
    store.computeLayout(root: row, availableWidth: 240, availableHeight: 200, measureLeaf: measure)

    // nestedCol height = 4 + 20 + 6 + 16 + 4 = 50.
    // nestedCol firstBaseline = 4 + 16 = 20; lastBaseline = 4 + 20 + 6 + 12 = 42 (descent = 8).
    // single height = 18, lastBaseline = 14 (descent = 4).
    // Aligned lastBaseline = 42 => single.y = 42 - 14 = 28, nestedCol.y = 0, row height = 50.
    expectApprox(store.firstBaseline(of: nestedCol) ?? -1, 20)
    expectApprox(store.lastBaseline(of: nestedCol) ?? -1, 42)
    expectApprox(store.layout(of: single).y, 28)
    expectApprox(store.layout(of: nestedCol).y, 0)
    expectApprox(store.layout(of: row).height, 50)
    expectApprox(store.lastBaseline(of: row) ?? -1, 42)
  }

  @Test("FlexDirection .rowReverse/.columnReverse and FlexWrap .wrapReverse")
  func reverseDirectionsAndWrapReverse() {
    var store = LayoutStore()

    let rowRev = store.addNode(
      style: CompactStyle(
        direction: .rowReverse, columnGap: 10, width: .points(200), height: .points(40)
      )
    )
    let a = store.addNode(style: CompactStyle(width: .points(50), height: .points(20)))
    let b = store.addNode(style: CompactStyle(width: .points(60), height: .points(20)))
    store.setChildren([a, b], for: rowRev)
    store.computeLayout(root: rowRev, availableWidth: 200, availableHeight: 40)
    expectRect(store.layout(of: a), x: 150, y: 0, w: 50, h: 20)
    expectRect(store.layout(of: b), x: 80, y: 0, w: 60, h: 20)

    let colRev = store.addNode(
      style: CompactStyle(
        direction: .columnReverse, rowGap: 8, width: .points(100), height: .points(120)
      )
    )
    let c = store.addNode(style: CompactStyle(width: .points(40), height: .points(30)))
    let d = store.addNode(style: CompactStyle(width: .points(40), height: .points(20)))
    store.setChildren([c, d], for: colRev)
    store.computeLayout(root: colRev, availableWidth: 100, availableHeight: 120)
    expectRect(store.layout(of: c), x: 0, y: 90, w: 40, h: 30)
    expectRect(store.layout(of: d), x: 0, y: 62, w: 40, h: 20)

    let wrapRev = store.addNode(
      style: CompactStyle(
        direction: .row,
        wrap: .wrapReverse,
        alignItems: .start,
        rowGap: 10,
        width: .points(100),
        height: .points(100)
      )
    )
    let w0 = store.addNode(style: CompactStyle(width: .points(60), height: .points(30)))
    let w1 = store.addNode(style: CompactStyle(width: .points(60), height: .points(20)))
    store.setChildren([w0, w1], for: wrapRev)
    store.computeLayout(root: wrapRev, availableWidth: 100, availableHeight: 100)
    // Line 0 sits at bottom (y = 70), line 1 stacks above it (y = 70 - 10 - 20 = 40).
    expectRect(store.layout(of: w0), x: 0, y: 70, w: 60, h: 30)
    expectRect(store.layout(of: w1), x: 0, y: 40, w: 60, h: 20)
  }

  @Test("Multi-line AlignContent distributes and stretches wrapped flex lines across all 7 modes")
  func multiLineAlignContentAllModes() {
    var store = LayoutStore()
    // 2 wrapped lines of height 20 each inside height 100 => freeCross = 60.
    let cases: [(AlignContent, Float, Float, Float)] = [
      (.start, 0, 20, 20),
      (.center, 30, 50, 20),
      (.end, 60, 80, 20),
      (.stretch, 0, 50, 50),
      (.spaceBetween, 0, 80, 20),
      (.spaceAround, 15, 65, 20),
      (.spaceEvenly, 20, 60, 20),
    ]

    for (mode, y0, y1, expectedStretchedH) in cases {
      let wrap = store.addNode(
        style: CompactStyle(
          direction: .row,
          wrap: .wrap,
          alignItems: .stretch,
          alignContent: mode,
          width: .points(100),
          height: .points(100)
        )
      )
      let i0 = store.addNode(style: CompactStyle(width: .points(60), height: .points(20)))
      let i1 = store.addNode(style: CompactStyle(width: .points(30)))
      let i2 = store.addNode(style: CompactStyle(width: .points(60), height: .points(20)))
      store.setChildren([i0, i1, i2], for: wrap)
      store.computeLayout(root: wrap, availableWidth: 100, availableHeight: 100)

      expectApprox(store.layout(of: i0).y, y0)
      expectApprox(store.layout(of: i1).y, y0)
      expectApprox(store.layout(of: i1).height, expectedStretchedH)
      expectApprox(store.layout(of: i2).y, y1)
    }
  }

  @Test("flexBasis, autoMargins, and CSS automatic minimum size with OverflowMode")
  func flexBasisAutoMarginsAndAutoMinSize() {
    var store = LayoutStore()

    // flexBasis overrides width for flex distribution; autoMargins pushes B to trailing edge.
    let row = store.addNode(
      style: CompactStyle(direction: .row, width: .points(300), height: .points(60))
    )
    let a = store.addNode(
      style: CompactStyle(width: .points(20), height: .points(20), flexBasis: .points(80))
    )
    let b = store.addNode(
      style: CompactStyle(
        autoMargins: [.leading, .top, .bottom],
        width: .points(60),
        height: .points(20)
      )
    )
    store.setChildren([a, b], for: row)
    store.computeLayout(root: row, availableWidth: 300, availableHeight: 60)
    expectRect(store.layout(of: a), x: 0, y: 0, w: 80, h: 20)
    expectRect(store.layout(of: b), x: 240, y: 20, w: 60, h: 20)

    // CSS automatic min-size: visible text leaf refuses to shrink below minContent (60),
    // whereas overflowX: .clip shrinks freely down to remaining space (20).
    let narrow = store.addNode(
      style: CompactStyle(direction: .row, width: .points(100), height: .points(30))
    )
    let fixed = store.addNode(
      style: CompactStyle(width: .points(80), height: .points(20), flexShrink: 0)
    )
    let visText = store.addNode(style: CompactStyle(overflowX: .visible, flexShrink: 1))
    store.setChildren([fixed, visText], for: narrow)
    let textMeasure: LeafMeasure = { id, availW, _ in
      guard id == visText else { return .zero }
      return availW.isMinContent
        ? LeafMeasurement(size: SIMD2(60, 20))
        : LeafMeasurement(size: SIMD2(200, 20))
    }
    store.computeLayout(
      root: narrow, availableWidth: 100, availableHeight: 30, measureLeaf: textMeasure)
    expectApprox(store.layout(of: visText).width, 60)

    store.setStyle(CompactStyle(overflowX: .clip, flexShrink: 1), for: visText)
    store.computeLayout(
      root: narrow, availableWidth: 100, availableHeight: 30, measureLeaf: textMeasure)
    expectApprox(store.layout(of: visText).width, 20)
  }

  @Test("Two-way CSS Sizing 4 aspectRatio transfers min/max clamps across axes")
  func twoWayAspectRatioClampTransfer() {
    var store = LayoutStore()

    // width 200, maxHeight 50, ratio 2.0 => derived height 100 clamps to 50 => width becomes 100.
    let wClamped = store.addNode(
      style: CompactStyle(width: .points(200), maxHeight: .points(50), aspectRatio: 2.0)
    )
    store.computeLayout(root: wClamped, availableWidth: 400, availableHeight: 400)
    expectRect(store.layout(of: wClamped), x: 0, y: 0, w: 100, h: 50)

    // height 100, maxWidth 80, ratio 2.0 => derived width 200 clamps to 80 => height becomes 40.
    let hClamped = store.addNode(
      style: CompactStyle(height: .points(100), maxWidth: .points(80), aspectRatio: 2.0)
    )
    store.computeLayout(root: hClamped, availableWidth: 400, availableHeight: 400)
    expectRect(store.layout(of: hClamped), x: 0, y: 0, w: 80, h: 40)

    // Both axes .auto on measured leaf (100x100) with aspectRatio 2.0 + maxHeight 30 => 60x30.
    let autoLeaf = store.addNode(style: CompactStyle(maxHeight: .points(30), aspectRatio: 2.0))
    store.computeLayout(root: autoLeaf, availableWidth: 400, availableHeight: 400) { _, _, _ in
      LeafMeasurement(size: SIMD2(100, 100))
    }
    expectRect(store.layout(of: autoLeaf), x: 0, y: 0, w: 60, h: 30)
  }

  @Test("Two-pass SwiftUI layoutPriority claims ideal width without stretching like Spacer")
  func swiftUILayoutPriorityTwoPass() {
    var store = LayoutStore()
    let row = store.addNode(
      style: CompactStyle(direction: .row, columnGap: 8, width: .points(200), height: .points(30))
    )
    let subject = store.addNode(style: CompactStyle(layoutPriority: 0))
    let timestamp = store.addNode(style: CompactStyle(layoutPriority: 1))
    store.setChildren([subject, timestamp], for: row)

    var subjectIdeal: Float = 300
    let measure: LeafMeasure = { id, availW, _ in
      if id == timestamp {
        return LeafMeasurement(size: SIMD2(min(60, availW.definiteValue ?? 60), 16))
      }
      if id == subject {
        let w = availW.isMinContent ? 20 : min(subjectIdeal, availW.definiteValue ?? subjectIdeal)
        return LeafMeasurement(size: SIMD2(w, 16))
      }
      return .zero
    }

    // Tight 200pt row (gap 8 => 192pt inner): priority-1 gets full 60pt, subject gets 132pt.
    store.computeLayout(root: row, availableWidth: 200, availableHeight: 30, measureLeaf: measure)
    expectRect(store.layout(of: subject), x: 0, y: 0, w: 132, h: 30)
    expectRect(store.layout(of: timestamp), x: 140, y: 0, w: 60, h: 30)

    // Wide 400pt row with short 80pt subject: timestamp stays 60pt (does not stretch like Spacer).
    subjectIdeal = 80
    store.setStyle(
      CompactStyle(direction: .row, columnGap: 8, width: .points(400), height: .points(30)),
      for: row
    )
    store.markDirty(subject)
    store.computeLayout(root: row, availableWidth: 400, availableHeight: 30, measureLeaf: measure)
    expectRect(store.layout(of: subject), x: 0, y: 0, w: 80, h: 30)
    expectRect(store.layout(of: timestamp), x: 88, y: 0, w: 60, h: 30)

    // Explicit Spacer (flexGrow: 1) absorbs remaining free space while timestamp stays 60pt.
    let spacer = store.addNode(style: CompactStyle(flexGrow: 1, layoutPriority: 0))
    store.setChildren([subject, spacer, timestamp], for: row)
    store.computeLayout(root: row, availableWidth: 400, availableHeight: 30, measureLeaf: measure)
    expectRect(store.layout(of: subject), x: 0, y: 0, w: 80, h: 30)
    expectRect(store.layout(of: spacer), x: 88, y: 0, w: 244, h: 30)
    expectRect(store.layout(of: timestamp), x: 340, y: 0, w: 60, h: 30)
  }
}

@Suite("Phase 31: CSS Grid Completeness & RTL Mirroring")
struct Phase31GridAndRTLTests {
  @Test("Grid tracks minmax, percent, minContent, maxContent, fitContent, and autoFill/autoFit")
  func gridTrackFunctionsAndAutoRepeat() {
    var store = LayoutStore()

    // Mixed percent, fitContent, and minmax(points, fr) tracks inside 400pt width.
    let grid = store.addNode(style: CompactStyle(display: .grid, width: .points(400)))
    store.setGridTemplate(
      columns: [.percent(0.25), .fitContent(120), .minmax(min: .points(140), max: .fr(1)), .fr(1)],
      rows: [.points(30)],
      for: grid
    )
    let c0 = store.addNode(style: CompactStyle(height: .points(30)))
    let c1 = store.addNode(style: CompactStyle(height: .points(30)))
    let c2 = store.addNode(style: CompactStyle(height: .points(30)))
    let c3 = store.addNode(style: CompactStyle(height: .points(30)))
    store.setChildren([c0, c1, c2, c3], for: grid)

    let measure: LeafMeasure = { id, availW, _ in
      guard id == c1 else { return .zero }
      return availW.isMinContent
        ? LeafMeasurement(size: SIMD2(40, 30))
        : LeafMeasurement(size: SIMD2(200, 30))
    }
    store.computeLayout(root: grid, availableWidth: 400, availableHeight: 200, measureLeaf: measure)
    // col0 = 100 (25%), col1 = 120 (fitContent(120) clamps 200), remaining = 180 across
    // [minmax(140, 1fr), 1fr] => col2 locks at min 140, col3 gets remaining 40!
    expectRect(store.layout(of: c0), x: 0, y: 0, w: 100, h: 30)
    expectRect(store.layout(of: c1), x: 100, y: 0, w: 120, h: 30)
    expectRect(store.layout(of: c2), x: 220, y: 0, w: 140, h: 30)
    expectRect(store.layout(of: c3), x: 360, y: 0, w: 40, h: 30)

    // autoFill vs autoFit with 2 items in 500pt (colGap 10, minTrack 100 => 4 track slots).
    let fillGrid = store.addNode(
      style: CompactStyle(display: .grid, columnGap: 10, width: .points(500))
    )
    store.setGridColumnAutoRepeat(mode: .autoFill, minTrack: 100, maxTrack: .fr(1), for: fillGrid)
    let f0 = store.addNode(style: CompactStyle(height: .points(20)))
    let f1 = store.addNode(style: CompactStyle(height: .points(20)))
    store.setChildren([f0, f1], for: fillGrid)
    store.computeLayout(root: fillGrid, availableWidth: 500, availableHeight: 100)
    // autoFill keeps 4 columns: (500 - 30) / 4 = 117.5 each.
    expectApprox(store.layout(of: f0).width, 117.5)
    expectApprox(store.layout(of: f1).x, 127.5)

    // Switching to autoFit collapses the 2 empty columns => (500 - 10) / 2 = 245 each!
    store.setGridColumnAutoRepeat(mode: .autoFit, minTrack: 100, maxTrack: .fr(1), for: fillGrid)
    store.computeLayout(root: fillGrid, availableWidth: 500, availableHeight: 100)
    expectApprox(store.layout(of: f0).width, 245)
    expectApprox(store.layout(of: f1).x, 255)
    expectApprox(store.layout(of: f1).width, 245)
  }

  @Test("Grid explicit line placement, justifyItems vs alignItems, and per-row baselines")
  func gridExplicitLinesJustifyAndBaselines() {
    var store = LayoutStore()
    let grid = store.addNode(
      style: CompactStyle(
        display: .grid,
        alignItems: .firstBaseline,
        justifyItems: .end,
        width: .points(300)
      )
    )
    store.setGridTemplate(
      columns: [.points(100), .points(100), .points(100)],
      rows: [.auto, .points(60)],
      for: grid
    )
    // Explicitly place item at col 3, row 1; auto item lands in col 1, row 1.
    let explicit = store.addNode(
      style: CompactStyle(justifySelf: .center, gridColumnStart: 3, gridRowStart: 1)
    )
    let autoItem = store.addNode(style: CompactStyle())
    let row2Item = store.addNode(
      style: CompactStyle(
        alignSelf: .center,
        justifySelf: .start,
        width: .points(40),
        height: .points(20),
        gridColumnStart: 2,
        gridRowStart: 2
      )
    )
    store.setChildren([explicit, autoItem, row2Item], for: grid)

    let measure: LeafMeasure = { id, _, _ in
      switch id {
      case explicit: return LeafMeasurement(size: SIMD2(40, 30), firstBaseline: 24)
      case autoItem: return LeafMeasurement(size: SIMD2(50, 16), firstBaseline: 12)
      default: return .zero
      }
    }
    store.computeLayout(root: grid, availableWidth: 300, availableHeight: 200, measureLeaf: measure)

    // Row 0 baseline = 24 => explicit at y=0, centered in col 2 (x = 200 + 30 = 230).
    // autoItem in col 0 with justifyItems .end (x = 100 - 50 = 50), y = 24 - 12 = 12.
    expectRect(store.layout(of: explicit), x: 230, y: 0, w: 40, h: 30)
    expectRect(store.layout(of: autoItem), x: 50, y: 12, w: 50, h: 16)
    // Row 1 starts at y=30, height=60 => centered vertically y = 30 + 20 = 50, col 1 start x = 100.
    expectRect(store.layout(of: row2Item), x: 100, y: 50, w: 40, h: 20)
  }

  @Test("Grid bug fixes: spanning pure fr tracks, auto-width grid in Flex column, and .auto width")
  func gridTrackSizingBugFixes() {
    var store = LayoutStore()

    // Bug 1: 2-col spanner (width 300) over pure [.fr(1), .fr(1)] in 200pt grid => [150, 150].
    let spanGrid = store.addNode(style: CompactStyle(display: .grid, width: .points(200)))
    store.setGridTemplate(columns: [.fr(1), .fr(1)], rows: [.points(30)], for: spanGrid)
    let spanner = store.addNode(
      style: CompactStyle(width: .points(300), height: .points(30), gridColumnSpan: 2)
    )
    store.setChildren([spanner], for: spanGrid)
    store.computeLayout(root: spanGrid, availableWidth: 200, availableHeight: 100)
    expectRect(store.layout(of: spanner), x: 0, y: 0, w: 300, h: 30)

    // Bug 2: Auto-width Grid inside a 400pt Flex column (alignItems: .start) fills 400pt cleanly.
    let col = store.addNode(
      style: CompactStyle(direction: .column, alignItems: .start, width: .points(400))
    )
    let autoGrid = store.addNode(style: CompactStyle(display: .grid))
    store.setGridTemplate(columns: [.fr(1), .fr(1)], rows: [.points(24)], for: autoGrid)
    let g0 = store.addNode(style: CompactStyle(height: .points(24)))
    let g1 = store.addNode(style: CompactStyle(height: .points(24)))
    store.setChildren([g0, g1], for: autoGrid)
    store.setChildren([autoGrid], for: col)
    store.computeLayout(root: col, availableWidth: 400, availableHeight: 200)
    expectRect(store.layout(of: autoGrid), x: 0, y: 0, w: 400, h: 24)
    expectRect(store.layout(of: g0), x: 0, y: 0, w: 200, h: 24)
    expectRect(store.layout(of: g1), x: 200, y: 0, w: 200, h: 24)

    // Bug 3: .auto column containing a Block wrapper sizes to intrinsic 80pt, not full 400pt.
    let autoColGrid = store.addNode(style: CompactStyle(display: .grid, width: .points(400)))
    store.setGridTemplate(columns: [.auto, .fr(1)], rows: [.points(30)], for: autoColGrid)
    let blockCell = store.addNode(style: CompactStyle(display: .block))
    let inner = store.addNode(style: CompactStyle(width: .points(80), height: .points(30)))
    let rest = store.addNode(style: CompactStyle(height: .points(30)))
    store.setChildren([inner], for: blockCell)
    store.setChildren([blockCell, rest], for: autoColGrid)
    store.computeLayout(root: autoColGrid, availableWidth: 400, availableHeight: 100)
    expectRect(store.layout(of: blockCell), x: 0, y: 0, w: 80, h: 30)
    expectRect(store.layout(of: rest), x: 80, y: 0, w: 320, h: 30)
  }

  @Test("RTL LayoutDirection mirrors Block and Flex row/column coordinates")
  func rtlMirroringBlockAndFlex() {
    var store = LayoutStore()

    let block = store.addNode(
      style: CompactStyle(
        display: .block,
        padding: EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 30),
        layoutDirection: .rightToLeft,
        width: .points(200)
      )
    )
    let blockChild = store.addNode(
      style: CompactStyle(
        margin: EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 4),
        width: .points(50),
        height: .points(20)
      )
    )
    store.setChildren([blockChild], for: block)
    store.computeLayout(root: block, availableWidth: 200, availableHeight: 100)
    // Right edge = 200 - 10 (pad.leading) - 8 (margin.leading) = 182 => x = 132.
    expectRect(store.layout(of: blockChild), x: 132, y: 0, w: 50, h: 20)

    let flexRow = store.addNode(
      style: CompactStyle(
        direction: .row,
        padding: EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 20),
        layoutDirection: .rightToLeft,
        columnGap: 6,
        width: .points(200),
        height: .points(40)
      )
    )
    let r0 = store.addNode(style: CompactStyle(width: .points(40), height: .points(20)))
    let r1 = store.addNode(style: CompactStyle(width: .points(30), height: .points(20)))
    store.setChildren([r0, r1], for: flexRow)
    store.computeLayout(root: flexRow, availableWidth: 200, availableHeight: 40)
    expectRect(store.layout(of: r0), x: 150, y: 0, w: 40, h: 20)
    expectRect(store.layout(of: r1), x: 114, y: 0, w: 30, h: 20)

    let flexCol = store.addNode(
      style: CompactStyle(
        direction: .column,
        alignItems: .start,
        layoutDirection: .rightToLeft,
        width: .points(200),
        height: .points(60)
      )
    )
    let colChild = store.addNode(style: CompactStyle(width: .points(50), height: .points(20)))
    store.setChildren([colChild], for: flexCol)
    store.computeLayout(root: flexCol, availableWidth: 200, availableHeight: 60)
    expectRect(store.layout(of: colChild), x: 150, y: 0, w: 50, h: 20)
  }

  @Test("RTL LayoutDirection mirrors Grid columns and Absolute leading/trailing insets")
  func rtlMirroringGridAndAbsolute() {
    var store = LayoutStore()
    let grid = store.addNode(
      style: CompactStyle(
        display: .grid,
        justifyItems: .start,
        layoutDirection: .rightToLeft,
        columnGap: 10,
        width: .points(210),
        height: .points(80)
      )
    )
    store.setGridTemplate(columns: [.points(100), .points(100)], rows: [.points(40)], for: grid)
    let g0 = store.addNode(style: CompactStyle(width: .points(40), height: .points(20)))
    let g1 = store.addNode(style: CompactStyle(width: .points(30), height: .points(20)))
    let absLead = store.addNode(
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: 5, leading: 12),
        width: .points(20),
        height: .points(10)
      )
    )
    store.setChildren([g0, g1, absLead], for: grid)
    store.computeLayout(root: grid, availableWidth: 210, availableHeight: 80)
    // Col 0 is [110, 210] with start = right => g0 at x = 210 - 40 = 170.
    // Col 1 is [0, 100] with start = right => g1 at x = 100 - 30 = 70.
    // absLead leading=12 in RTL pins 12pt from right edge => x = 210 - 12 - 20 = 178.
    expectRect(store.layout(of: g0), x: 170, y: 0, w: 40, h: 20)
    expectRect(store.layout(of: g1), x: 70, y: 0, w: 30, h: 20)
    expectRect(store.layout(of: absLead), x: 178, y: 5, w: 20, h: 10)
  }
}
