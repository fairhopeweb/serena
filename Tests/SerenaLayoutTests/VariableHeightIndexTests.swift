import SerenaLayout
import Testing

private func expectClose(
  _ actual: Double,
  _ expected: Double,
  tolerance: Double = 1e-6,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  #expect(
    actual.isFinite && abs(actual - expected) <= tolerance,
    "Expected \(expected) +/- \(tolerance), got \(actual)",
    sourceLocation: sourceLocation
  )
}

private func checkSnap(
  _ projected: Double,
  _ current: Double,
  _ velocity: Double,
  _ maxOffset: Double,
  _ behavior: ScrollSnapBehavior,
  equals expected: Double,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  let actual = ScrollSnapPlanner.snapTarget(
    projectedOffset: projected,
    currentOffset: current,
    velocity: velocity,
    maxOffset: maxOffset,
    behavior: behavior
  )
  expectClose(actual, expected, sourceLocation: sourceLocation)
}

/// Deterministic splitmix64 PRNG so oracle tests are 100% reproducible across platforms.
private struct SplitMix64 {
  private var state: UInt64

  init(seed: UInt64) {
    self.state = seed
  }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
    let unit = Double(next() >> 11) * (1.0 / Double(UInt64(1) << 53))
    return range.lowerBound + unit * (range.upperBound - range.lowerBound)
  }
}

private struct OracleFixture {
  let index: VariableHeightIndex
  let heights: [Double]
  let offsets: [Double]
  let totalExtent: Double
  let spacing: Double
}

private func makeOracleFixture(rowCount: Int, seed: UInt64) -> OracleFixture {
  let estimated = 44.0
  let spacing = 6.5
  let index = VariableHeightIndex(
    count: rowCount,
    estimatedRowHeight: estimated,
    spacing: spacing
  )
  var rng = SplitMix64(seed: seed)
  var heights = Array(repeating: estimated, count: rowCount)

  // Mix rows shorter and taller than `estimated`, plus untouched estimated rows.
  for i in 0..<rowCount where i % 5 != 0 {
    let measured = rng.nextDouble(in: 12.0...240.0)
    let delta = index.updateMeasuredHeight(at: i, height: measured)
    expectClose(delta, measured - heights[i])
    heights[i] = measured
  }
  // Re-measure existing rows (grow, shrink, and zero-height rows).
  for i in stride(from: 0, to: rowCount, by: 17) {
    let measured = i % 34 == 0 ? 0.0 : rng.nextDouble(in: 12.0...240.0)
    let delta = index.updateMeasuredHeight(at: i, height: measured)
    expectClose(delta, measured - heights[i])
    heights[i] = measured
  }

  var offsets: [Double] = []
  offsets.reserveCapacity(rowCount + 1)
  var cursor = 0.0
  for i in 0..<rowCount {
    offsets.append(cursor)
    cursor += heights[i]
    if i + 1 < rowCount {
      cursor += spacing
    }
  }
  offsets.append(cursor)
  return OracleFixture(
    index: index,
    heights: heights,
    offsets: offsets,
    totalExtent: cursor,
    spacing: spacing
  )
}

private func oracleRowIndex(at y: Double, fixture: OracleFixture) -> Int {
  let count = fixture.heights.count
  guard count > 1 && y.isFinite && y > 0.0 else {
    return 0
  }
  if y >= fixture.totalExtent {
    return count - 1
  }
  var result = 0
  for i in 0..<count {
    if fixture.offsets[i] <= y {
      result = i
    } else {
      break
    }
  }
  return result
}

@Suite("VariableHeightIndex")
struct VariableHeightIndexTests {
  @Test("Brute-force oracle equivalence across 500 variable rows with spacing")
  func bruteForceOracleOffsetsAndRowIndex() {
    let rowCount = 500
    let fixture = makeOracleFixture(rowCount: rowCount, seed: 0x5EED_1101)
    let index = fixture.index

    expectClose(index.totalContentExtent, fixture.totalExtent)
    expectClose(index.offset(of: -5), 0.0)
    expectClose(index.offset(of: rowCount), fixture.totalExtent)
    expectClose(index.offset(of: rowCount + 10), fixture.totalExtent)

    for i in 0..<rowCount {
      expectClose(index.height(at: i), fixture.heights[i])
      expectClose(index.offset(of: i), fixture.offsets[i])
    }

    #expect(index.rowIndex(atOffset: -100.0) == 0)
    #expect(index.rowIndex(atOffset: 0.0) == 0)
    #expect(index.rowIndex(atOffset: .nan) == 0)
    #expect(index.rowIndex(atOffset: .infinity) == 0)
    #expect(index.rowIndex(atOffset: -.infinity) == 0)
    #expect(index.rowIndex(atOffset: fixture.totalExtent) == rowCount - 1)
    #expect(index.rowIndex(atOffset: fixture.totalExtent + 500.0) == rowCount - 1)

    for i in 0..<rowCount {
      let start = index.offset(of: i)
      #expect(index.rowIndex(atOffset: start) == i)
      let midRow = start + fixture.heights[i] * 0.5
      if midRow < fixture.totalExtent {
        #expect(index.rowIndex(atOffset: midRow) == i)
      }
      if i + 1 < rowCount {
        let midGap = start + fixture.heights[i] + fixture.spacing * 0.5
        #expect(index.rowIndex(atOffset: midGap) == i)
        #expect(index.rowIndex(atOffset: index.offset(of: i + 1) - 1e-4) == i)
      }
    }
  }

  @Test("Brute-force oracle equivalence for visibleRange across viewports and overscans")
  func bruteForceOracleVisibleRange() {
    let rowCount = 500
    let fixture = makeOracleFixture(rowCount: rowCount, seed: 0x5EED_2202)
    let total = fixture.totalExtent
    let probes = [-40.0, 0.0, 123.4, total * 0.35, total * 0.75, total - 50.0]

    for viewportOffset in probes {
      for overscan in [0, 4] {
        let extent = 420.0
        let actual = fixture.index.visibleRange(
          viewportOffset: viewportOffset,
          viewportExtent: extent,
          overscan: overscan
        )
        let first = oracleRowIndex(at: viewportOffset, fixture: fixture)
        let last = max(
          first,
          oracleRowIndex(at: (viewportOffset + extent).nextDown, fixture: fixture)
        )
        let expected = max(0, first - overscan)..<min(rowCount, last + 1 + overscan)
        #expect(actual == expected)
      }
    }
  }

  @Test("1,000,000-row lazy init, Double precision past 46M pt, and O(log N) seeks")
  func oneMillionRowStressAndPrecision() {
    let rowCount = 1_000_000
    let estimated = 44.0
    let spacing = 2.0
    let index = VariableHeightIndex(
      count: rowCount,
      estimatedRowHeight: estimated,
      spacing: spacing
    )

    // O(1) lazy unspecialized fast path checks.
    #expect(index.count == rowCount)
    #expect(index.measuredCount == 0)
    let initialTotal = Double(rowCount) * estimated + Double(rowCount - 1) * spacing
    expectClose(index.totalContentExtent, initialTotal)
    expectClose(index.offset(of: 999_999), 999_999.0 * (estimated + spacing))
    #expect(index.rowIndex(atOffset: 45_999_954.0) == 999_999)
    #expect(index.updateMeasuredHeight(at: 0, height: estimated) == 0.0)
    #expect(index.isRowMeasured(at: 0))
    #expect(index.measuredCount == 1)
    index.invalidateMeasurements()

    // Apply 1,000 scattered variable measurements across [0, 999_999], pushing past 46,000,000 pt.
    var rng = SplitMix64(seed: 0x1000_0001)
    var cumulativeDelta = 0.0
    for step in 0..<999 {
      let row = step * 1_000 + Int(rng.next() % 997)
      let measured =
        step % 3 == 0 ? rng.nextDouble(in: 16.0...40.0) : rng.nextDouble(in: 50.0...160.0)
      cumulativeDelta += index.updateMeasuredHeight(at: row, height: measured)
    }
    cumulativeDelta += index.updateMeasuredHeight(at: 999_998, height: 120.125)

    #expect(index.measuredCount == 1_000)
    let expectedTotal = initialTotal + cumulativeDelta
    #expect(expectedTotal > 46_000_000.0)
    expectClose(index.totalContentExtent, expectedTotal, tolerance: 1e-5)

    let tailLast = index.offset(of: 999_999)
    expectClose(tailLast - index.offset(of: 999_998), 120.125 + spacing, tolerance: 1e-6)
    expectClose(tailLast + index.height(at: 999_999), index.totalContentExtent, tolerance: 1e-5)

    let visible = index.visibleRange(
      viewportOffset: index.offset(of: 750_000),
      viewportExtent: 600.0,
      overscan: 4
    )
    #expect(visible.count <= 30)
    #expect(visible.contains(750_000))

    let elapsed = ContinuousClock().measure {
      for s in 0..<1_000 {
        let probe = expectedTotal * (Double(s) / 1_000.0)
        let resolved = index.rowIndex(atOffset: probe)
        #expect(index.offset(of: resolved) <= probe + 1e-9)
        if resolved + 1 < rowCount {
          #expect(probe < index.offset(of: resolved + 1) + 1e-9)
        }
      }
    }
    #expect(elapsed < .seconds(2))

    index.reset(count: 10)
    #expect(index.count == 10)
    #expect(index.measuredCount == 0)
    expectClose(index.totalContentExtent, 10.0 * estimated + 9.0 * spacing)
  }

  @Test("Anchored height updates keep anchor row pixel-locked with zero scroll jump")
  func zeroScrollJumpAnchoring() {
    let index = VariableHeightIndex(count: 200, estimatedRowHeight: 44.0, spacing: 4.0)
    let anchorIndex = 100
    let desiredScreenY = 24.0
    var scrollOffset = index.offset(of: anchorIndex) - desiredScreenY

    let updates: [(Int, Double)] = [
      (0, 120.0),
      (12, 16.0),
      (45, 220.5),
      (78, 0.0),
      (99, 88.25),
      (45, 32.0),
    ]
    for (row, height) in updates {
      index.updateMeasuredHeightAnchored(
        at: row,
        height: height,
        scrollOffset: &scrollOffset,
        anchorIndex: anchorIndex
      )
      expectClose(index.offset(of: anchorIndex) - scrollOffset, desiredScreenY)
    }

    let scrollBeforeBelow = scrollOffset
    index.updateMeasuredHeightAnchored(
      at: anchorIndex,
      height: 150.0,
      scrollOffset: &scrollOffset,
      anchorIndex: anchorIndex
    )
    index.updateMeasuredHeightAnchored(
      at: 140,
      height: 200.0,
      scrollOffset: &scrollOffset,
      anchorIndex: anchorIndex
    )
    expectClose(scrollOffset, scrollBeforeBelow)
    expectClose(index.offset(of: anchorIndex) - scrollOffset, desiredScreenY)
  }

  @Test("Sanitization and empty/edge-case handling")
  func sanitizationAndEdgeCases() {
    let sanitized = VariableHeightIndex(count: -5, estimatedRowHeight: .nan, spacing: -10.0)
    #expect(sanitized.count == 0)
    expectClose(sanitized.estimatedRowHeight, 44.0)
    expectClose(sanitized.spacing, 0.0)
    expectClose(sanitized.totalContentExtent, 0.0)
    expectClose(sanitized.height(at: 0), 0.0)
    expectClose(sanitized.offset(of: 0), 0.0)
    #expect(sanitized.rowIndex(atOffset: 10.0) == 0)
    #expect(sanitized.visibleRange(viewportOffset: 0.0, viewportExtent: 500.0).isEmpty)

    let small = VariableHeightIndex(count: 3, estimatedRowHeight: 50.0, spacing: 5.0)
    #expect(small.updateMeasuredHeight(at: -1, height: 80.0) == 0.0)
    #expect(small.updateMeasuredHeight(at: 3, height: 80.0) == 0.0)
    #expect(small.updateMeasuredHeight(at: 1, height: .nan) == 0.0)
    #expect(small.updateMeasuredHeight(at: 1, height: .infinity) == 0.0)
    #expect(small.updateMeasuredHeight(at: 1, height: 50.0 + 1e-7) == 0.0)
    #expect(small.measuredCount == 1)
    #expect(small.isRowMeasured(at: 1))

    expectClose(small.updateMeasuredHeight(at: 1, height: -20.0), -50.0)
    expectClose(small.height(at: 1), 0.0)

    #expect(small.visibleRange(viewportOffset: 0.0, viewportExtent: 0.0).isEmpty)
    #expect(small.visibleRange(viewportOffset: 0.0, viewportExtent: -10.0).isEmpty)
    #expect(small.visibleRange(viewportOffset: .nan, viewportExtent: 100.0).isEmpty)
    #expect(small.visibleRange(viewportOffset: 0.0, viewportExtent: 100.0, overscan: .max) == 0..<3)
  }
}

@Suite("StickySectionMath & ScrollSnapPlanner")
struct StickyAndSnapTests {
  @Test("StickySectionMath resolves before, pinned, push-out, past, and non-finite states")
  func stickySectionLifecycle() {
    let span = StickySectionSpan(
      sectionIndex: 2,
      headerHeight: 40.0,
      sectionStart: 100.0,
      sectionEnd: 500.0
    )

    let before = StickySectionMath.resolvePinnedOffset(span: span, scrollOffset: 40.0)
    #expect(before.sectionIndex == 2 && !before.isPinned)
    expectClose(before.pinnedOffset, 100.0)
    expectClose(before.pushProgress, 0.0)

    let mid = StickySectionMath.resolvePinnedOffset(span: span, scrollOffset: 200.0, pinInset: 48.0)
    #expect(mid.isPinned)
    expectClose(mid.pinnedOffset, 248.0)
    expectClose(mid.pushProgress, 0.0)

    let quarterPush = StickySectionMath.resolvePinnedOffset(span: span, scrollOffset: 470.0)
    #expect(quarterPush.isPinned)
    expectClose(quarterPush.pinnedOffset, 460.0)
    expectClose(quarterPush.pushProgress, 0.25)

    let halfPush = StickySectionMath.resolvePinnedOffset(span: span, scrollOffset: 480.0)
    #expect(halfPush.isPinned)
    expectClose(halfPush.pinnedOffset, 460.0)
    expectClose(halfPush.pushProgress, 0.5)

    let past = StickySectionMath.resolvePinnedOffset(span: span, scrollOffset: 540.0)
    #expect(!past.isPinned)
    expectClose(past.pinnedOffset, 460.0)
    expectClose(past.pushProgress, 1.0)

    let shortSpan = StickySectionSpan(
      sectionIndex: 3,
      headerHeight: 60.0,
      sectionStart: 200.0,
      sectionEnd: 220.0
    )
    let shortMid = StickySectionMath.resolvePinnedOffset(span: shortSpan, scrollOffset: 210.0)
    #expect(shortMid.isPinned)
    expectClose(shortMid.pinnedOffset, 200.0)
    expectClose(shortMid.pushProgress, 0.5)

    let badSpan = StickySectionSpan(
      sectionIndex: 9,
      headerHeight: .nan,
      sectionStart: .infinity,
      sectionEnd: -.infinity
    )
    let bad = StickySectionMath.resolvePinnedOffset(
      span: badSpan,
      scrollOffset: .nan,
      pinInset: .infinity
    )
    #expect(bad.pinnedOffset.isFinite && bad.pushProgress.isFinite && !bad.isPinned)
  }

  @Test("StickySectionMath.activePinnedHeader binary search across 100 sections")
  func activePinnedHeaderBinarySearch() {
    var spans: [StickySectionSpan] = []
    spans.reserveCapacity(100)
    var cursor = 100.0
    for i in 0..<100 {
      let length = 300.0 + Double((i % 7) * 50)
      spans.append(
        StickySectionSpan(
          sectionIndex: i,
          headerHeight: 36.0,
          sectionStart: cursor,
          sectionEnd: cursor + length
        )
      )
      cursor += length + (i % 10 == 9 ? 20.0 : 0.0)
    }

    #expect(StickySectionMath.activePinnedHeader(in: [], scrollOffset: 200.0) == nil)
    #expect(StickySectionMath.activePinnedHeader(in: spans, scrollOffset: 50.0) == nil)
    #expect(StickySectionMath.activePinnedHeader(in: spans, scrollOffset: .nan) == nil)
    #expect(StickySectionMath.activePinnedHeader(in: spans, scrollOffset: .infinity) == nil)
    #expect(
      StickySectionMath.activePinnedHeader(in: spans, scrollOffset: 200.0, pinInset: .nan) == nil
    )

    for span in spans {
      let atStart = StickySectionMath.activePinnedHeader(in: spans, scrollOffset: span.sectionStart)
      #expect(atStart?.sectionIndex == span.sectionIndex && atStart?.isPinned == true)
      expectClose(atStart?.pinnedOffset ?? -1.0, span.sectionStart)
      expectClose(atStart?.pushProgress ?? -1.0, 0.0)

      let midScroll = span.sectionStart + 100.0
      let atMid = StickySectionMath.activePinnedHeader(
        in: spans,
        scrollOffset: midScroll - 20.0,
        pinInset: 20.0
      )
      #expect(atMid?.sectionIndex == span.sectionIndex)
      expectClose(atMid?.pinnedOffset ?? -1.0, midScroll)

      let atPush = StickySectionMath.activePinnedHeader(
        in: spans,
        scrollOffset: span.sectionEnd - 18.0
      )
      #expect(atPush?.sectionIndex == span.sectionIndex)
      expectClose(atPush?.pinnedOffset ?? -1.0, span.sectionEnd - span.headerHeight)
      expectClose(atPush?.pushProgress ?? -1.0, 0.5)
    }

    #expect(
      StickySectionMath.activePinnedHeader(in: spans, scrollOffset: spans[9].sectionEnd + 10.0)
        == nil
    )
    #expect(
      StickySectionMath.activePinnedHeader(in: spans, scrollOffset: spans[99].sectionEnd + 1.0)
        == nil
    )
  }

  @Test("ScrollSnapPlanner paging, uniformStride, and directional flick/tie bias")
  func scrollSnapPagingAndUniformStride() {
    let paging = ScrollSnapBehavior.paging(pageExtent: 400.0)
    let stride = ScrollSnapBehavior.uniformStride(stride: 100.0)
    checkSnap(1_500, 200, 0, 1_200, .none, equals: 1_200)
    checkSnap(520, 400, 0, 1_600, paging, equals: 400)
    checkSnap(600, 400, 20, 1_600, paging, equals: 800)
    checkSnap(600, 800, -20, 1_600, paging, equals: 400)
    checkSnap(460, 400, 450, 1_600, paging, equals: 800)
    checkSnap(740, 800, -450, 1_600, paging, equals: 400)
    checkSnap(260, 200, 0, 250, stride, equals: 250)
    checkSnap(-80, 100, -300, 250, stride, equals: 0)
  }

  @Test("ScrollSnapPlanner viewAligned, unsorted offsets, and non-finite safety")
  func scrollSnapViewAlignedAndSafety() {
    let aligned = ScrollSnapBehavior.viewAligned(
      itemOffsets: [550.0, .nan, 0.0, 300.0, 120.0, .infinity, 900.0]
    )
    let paging = ScrollSnapBehavior.paging(pageExtent: 400.0)
    checkSnap(210, 120, 10, 900, aligned, equals: 300)
    checkSnap(210, 300, -10, 900, aligned, equals: 120)
    checkSnap(140, 120, 500, 900, aligned, equals: 300)
    checkSnap(280, 300, -500, 900, aligned, equals: 120)
    checkSnap(.nan, 420, .infinity, 1_000, paging, equals: 400)
    checkSnap(.infinity, .nan, -.infinity, .nan, aligned, equals: 0)
    checkSnap(100, 50, 0, -10, .uniformStride(stride: -5), equals: 0)
  }
}
