import SerenaLayout
import Testing

private struct RegressionRNG {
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

private func expectNear(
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

@Suite("Variable-height index regressions")
struct VariableHeightIndexRegressionTests {
  @Test("Blocker 1: Zero-height rows with spacing == 0 across 250 random trials")
  func zeroHeightRowsZeroSpacing250Trials() {
    var rng = RegressionRNG(seed: 0xB10C_0001)
    for trial in 0..<250 {
      let count = 8 + Int(rng.next() % 40)
      let estimated = trial % 2 == 0 ? 44.3 : 37.1
      let index = VariableHeightIndex(count: count, estimatedRowHeight: estimated, spacing: 0.0)
      var heights = Array(repeating: estimated, count: count)

      for i in 0..<count {
        let pick = rng.next() % 3
        let nextHeight = pick == 0 ? 0.0 : (pick == 1 ? estimated : rng.nextDouble(in: 0.1...180.0))
        index.updateMeasuredHeight(at: i, height: nextHeight)
        heights[i] = abs(nextHeight - estimated) < 1e-6 ? estimated : nextHeight
      }

      // Verify prefix monotonicity and exact agreement with brute-force prefix sums.
      var running = 0.0
      for i in 0..<count {
        let actualOffset = index.offset(of: i)
        expectNear(actualOffset, running, tolerance: 1e-9)
        if i + 1 < count {
          #expect(actualOffset <= index.offset(of: i + 1) + 1e-12)
        }
        running += heights[i]
      }
      expectNear(index.totalContentExtent, running, tolerance: 1e-9)

      // Probe boundaries and non-zero row interiors; every lookup must satisfy bracket invariant.
      for i in 0..<count where heights[i] > 1e-6 {
        let rowStart = index.offset(of: i)
        let mid = rowStart + heights[i] * 0.5
        #expect(index.rowIndex(atOffset: rowStart) == (rowStart > 0.0 ? i : 0))
        #expect(index.rowIndex(atOffset: mid) == i)
      }
    }
  }

  @Test("Blocker 2: Tail monotonicity bit-for-bit with non-dyadic spacing 0.1")
  func tailMonotonicityNonDyadicSpacing() {
    for count in [1, 2, 17, 100, 256] {
      let index = VariableHeightIndex(count: count, estimatedRowHeight: 44.0, spacing: 0.1)
      #expect(index.offset(of: count - 1) <= index.offset(of: count))
      #expect(index.offset(of: count) == index.totalContentExtent)

      // Shrink final row to 0.0 so offset(of: count - 1) == totalContentExtent bit-for-bit.
      index.updateMeasuredHeight(at: count - 1, height: 0.0)
      #expect(index.offset(of: count - 1) == index.totalContentExtent)
      #expect(index.offset(of: count - 1) <= index.offset(of: count))

      // Also verify after non-dyadic interior mutations.
      if count > 2 {
        index.updateMeasuredHeight(at: count / 2, height: 13.3)
        #expect(index.offset(of: count - 1) == index.totalContentExtent)
        #expect(index.offset(of: count) == index.totalContentExtent)
      }
    }
  }

  @Test("Blocker 3: Reverting overrides restores O(1) path and 10,000 updates have zero drift")
  func overrideRevertAndRepeatedMutationDrift() {
    let index = VariableHeightIndex(count: 100, estimatedRowHeight: 44.0, spacing: 2.0)
    let baselineTotal = index.totalContentExtent

    expectNear(index.updateMeasuredHeight(at: 10, height: 120.0), 76.0)
    #expect(index.measuredCount == 1)
    expectNear(index.totalContentExtent, baselineTotal + 76.0)

    // Reverting the sole override back to estimatedRowHeight clears measuredOverrides & BIT.
    expectNear(index.updateMeasuredHeight(at: 10, height: 44.0), -76.0)
    #expect(index.measuredCount == 0)
    #expect(index.totalContentExtent == baselineTotal)

    // Multi-override partial revert keeps remaining override intact.
    index.updateMeasuredHeight(at: 10, height: 120.0)
    index.updateMeasuredHeight(at: 20, height: 80.0)
    expectNear(index.updateMeasuredHeight(at: 10, height: 44.0), -76.0)
    #expect(index.measuredCount == 1)
    expectNear(index.height(at: 10), 44.0)
    expectNear(index.height(at: 20), 80.0)
    expectNear(index.totalContentExtent, baselineTotal + 36.0)

    // 10,000 repeated fractional updates trigger periodic O(N) rebuilds with zero drift.
    let driftIndex = VariableHeightIndex(count: 64, estimatedRowHeight: 44.3, spacing: 0.1)
    var expectedHeights = Array(repeating: 44.3, count: 64)
    var rng = RegressionRNG(seed: 0xB10C_0003)
    for step in 0..<10_000 {
      let row = step % 64
      let next = step % 13 == 0 ? 0.0 : rng.nextDouble(in: 5.1...250.7)
      driftIndex.updateMeasuredHeight(at: row, height: next)
      expectedHeights[row] = abs(next - 44.3) < 1e-6 ? 44.3 : next
    }
    var oracleOffset = 0.0
    for i in 0..<64 {
      expectNear(driftIndex.offset(of: i), oracleOffset, tolerance: 1e-9)
      oracleOffset += expectedHeights[i] + (i + 1 < 64 ? 0.1 : 0.0)
    }
    expectNear(driftIndex.totalContentExtent, oracleOffset, tolerance: 1e-9)
  }

  @Test("Blockers 4 & 5: Disjoint/overflow visibleRange, Int.max count, and anchored overflow")
  func disjointVisibleRangeAndOverflowSafety() {
    let index = VariableHeightIndex(count: 10, estimatedRowHeight: 50.0, spacing: 0.0)
    let total = index.totalContentExtent

    // Disjoint above and below content return empty ranges.
    #expect(index.visibleRange(viewportOffset: -1_000.0, viewportExtent: 600.0).isEmpty)
    #expect(index.visibleRange(viewportOffset: -600.0, viewportExtent: 600.0).isEmpty)
    #expect(index.visibleRange(viewportOffset: total, viewportExtent: 600.0).isEmpty)
    #expect(index.visibleRange(viewportOffset: total + 50.0, viewportExtent: 600.0).isEmpty)
    // Overlapping top overscroll still returns top rows.
    #expect(index.visibleRange(viewportOffset: -50.0, viewportExtent: 100.0, overscan: 0) == 0..<1)

    // All-zero-height content: offset 0 is visible; offset > 0 is disjoint.
    let zeroIndex = VariableHeightIndex(count: 4, estimatedRowHeight: 44.0, spacing: 0.0)
    for i in 0..<4 {
      zeroIndex.updateMeasuredHeight(at: i, height: 0.0)
    }
    #expect(zeroIndex.totalContentExtent == 0.0)
    #expect(
      zeroIndex.visibleRange(viewportOffset: 0.0, viewportExtent: 100.0, overscan: 0) == 0..<4)
    #expect(zeroIndex.visibleRange(viewportOffset: 1.0, viewportExtent: 100.0).isEmpty)

    // Int.max count clamps safely to Int.max - 1 without trapping; overflow viewportEnd clamps.
    let huge = VariableHeightIndex(count: Int.max, estimatedRowHeight: 1e300, spacing: 0.0)
    #expect(huge.count == Int.max - 1)
    let hugeVisible = huge.visibleRange(
      viewportOffset: 1e308,
      viewportExtent: 1e308,
      overscan: 2
    )
    #expect(hugeVisible.upperBound == huge.count)
    huge.reset(count: Int.max)
    #expect(huge.count == Int.max - 1)

    // Anchored update guards non-finite overflow on scrollOffset + delta.
    let anchorIndex = VariableHeightIndex(count: 5, estimatedRowHeight: 44.0, spacing: 0.0)
    var scrollOffset = Double.greatestFiniteMagnitude
    anchorIndex.updateMeasuredHeightAnchored(
      at: 0,
      height: 1e308,
      scrollOffset: &scrollOffset,
      anchorIndex: 2
    )
    #expect(scrollOffset.isFinite && scrollOffset >= 0.0)
  }

  @Test("Blocker 6: StickySectionMath degenerate headerHeight, non-finite spans, and Span API")
  func stickySectionDegenerateAndSpanOverload() {
    for invalidHeader in [0.0, -12.0] {
      let span = StickySectionSpan(
        sectionIndex: 4,
        headerHeight: invalidHeader,
        sectionStart: 100.0,
        sectionEnd: 500.0
      )
      let mid = StickySectionMath.resolvePinnedOffset(span: span, scrollOffset: 250.0)
      #expect(!mid.isPinned)
      expectNear(mid.pinnedOffset, 100.0)
      expectNear(mid.pushProgress, 0.0)

      let past = StickySectionMath.resolvePinnedOffset(span: span, scrollOffset: 500.0)
      #expect(!past.isPinned)
      expectNear(past.pinnedOffset, 100.0)
      expectNear(past.pushProgress, 1.0)
    }

    // Non-finite spans embedded inside sorted spans must never hide valid neighbors.
    let mixedSpans = [
      StickySectionSpan(
        sectionIndex: 0, headerHeight: 40.0, sectionStart: 100.0, sectionEnd: 300.0),
      StickySectionSpan(sectionIndex: 1, headerHeight: 40.0, sectionStart: .nan, sectionEnd: 400.0),
      StickySectionSpan(
        sectionIndex: 2, headerHeight: 40.0, sectionStart: 500.0, sectionEnd: 800.0),
      StickySectionSpan(
        sectionIndex: 3,
        headerHeight: 40.0,
        sectionStart: .infinity,
        sectionEnd: 900.0
      ),
    ]
    #expect(
      StickySectionMath.activePinnedHeader(in: mixedSpans, scrollOffset: 200.0)?.sectionIndex == 0)
    #expect(
      StickySectionMath.activePinnedHeader(in: mixedSpans, scrollOffset: 600.0)?.sectionIndex == 2)
    #expect(StickySectionMath.activePinnedHeader(in: mixedSpans, scrollOffset: 400.0) == nil)
    #expect(StickySectionMath.activePinnedHeader(in: mixedSpans, scrollOffset: 50.0) == nil)

    // Verify zero-allocation Span<StickySectionSpan> overload via UniqueArray.span.
    var uniqueSpans = UniqueArray<StickySectionSpan>(capacity: 2)
    uniqueSpans.append(
      StickySectionSpan(sectionIndex: 10, headerHeight: 32.0, sectionStart: 0.0, sectionEnd: 200.0)
    )
    uniqueSpans.append(
      StickySectionSpan(
        sectionIndex: 11, headerHeight: 32.0, sectionStart: 200.0, sectionEnd: 400.0)
    )
    let resolved = StickySectionMath.activePinnedHeader(in: uniqueSpans.span, scrollOffset: 250.0)
    #expect(resolved?.sectionIndex == 11 && resolved?.isPinned == true)
    expectNear(resolved?.pinnedOffset ?? -1.0, 250.0)
  }

  @Test("Blockers 7 & 8: ScrollSnapPlanner overflow guards and clamped viewAligned brackets")
  func scrollSnapOverflowAndClampedBrackets() {
    // Blocker 7: upperBound = 1e308 + 1e308 overflows to .infinity; projected 10 must snap to 0.
    let hugeStep = ScrollSnapPlanner.snapTarget(
      projectedOffset: 10.0,
      currentOffset: 0.0,
      velocity: 0.0,
      maxOffset: 1e308,
      behavior: .uniformStride(stride: 1e308)
    )
    expectNear(hugeStep, 0.0)

    // Blocker 7: tiny step causes projected / step overflow -> finite clamped fallback.
    let tinyStep = ScrollSnapPlanner.snapTarget(
      projectedOffset: 1e10,
      currentOffset: 0.0,
      velocity: 0.0,
      maxOffset: 1e308,
      behavior: .uniformStride(stride: 1e-308)
    )
    #expect(tinyStep.isFinite)
    expectNear(tinyStep, 1e10)

    // Blocker 8: [0, 300, 600, 850] clamped to maxOffset 700 lets 660 rest at bottom 700.
    let bottomSnap = ScrollSnapPlanner.snapTarget(
      projectedOffset: 660.0,
      currentOffset: 600.0,
      velocity: 0.0,
      maxOffset: 700.0,
      behavior: .viewAligned(itemOffsets: [0.0, 300.0, 600.0, 850.0])
    )
    expectNear(bottomSnap, 700.0)

    // Blocker 8: negative item offset clamps to 0.0 before bracketing so 40 snaps to 0.0, not 100.
    let negativeSnap = ScrollSnapPlanner.snapTarget(
      projectedOffset: 40.0,
      currentOffset: 0.0,
      velocity: 0.0,
      maxOffset: 300.0,
      behavior: .viewAligned(itemOffsets: [-50.0, 100.0, 200.0])
    )
    expectNear(negativeSnap, 0.0)

    // Blocker 8: extreme span in chooseNearest must not overflow tolerance to .infinity.
    let wideSnap = ScrollSnapPlanner.snapTarget(
      projectedOffset: 0.2e308,
      currentOffset: 0.0,
      velocity: 0.0,
      maxOffset: 1e308,
      behavior: .viewAligned(itemOffsets: [0.0, 1e308])
    )
    expectNear(wideSnap, 0.0)
  }

  @Test("Blocker 9: 1M-row ULP-scaled eps prevents flick stalls at 44,300,000+ pt")
  func scrollSnapHighPrecisionFlicks() {
    let stride = 44.3
    let base = 1_000_000.0 * stride
    let forwardStride = ScrollSnapPlanner.snapTarget(
      projectedOffset: base,
      currentOffset: base,
      velocity: 450.0,
      maxOffset: 46_000_000.0,
      behavior: .uniformStride(stride: stride)
    )
    expectNear(forwardStride, 1_000_001.0 * stride, tolerance: 1e-4)

    let backwardStride = ScrollSnapPlanner.snapTarget(
      projectedOffset: base,
      currentOffset: base,
      velocity: -450.0,
      maxOffset: 46_000_000.0,
      behavior: .uniformStride(stride: stride)
    )
    expectNear(backwardStride, 999_999.0 * stride, tolerance: 1e-4)

    let alignedHigh = ScrollSnapBehavior.viewAligned(
      itemOffsets: [base - stride, base, base + stride]
    )
    let forwardAligned = ScrollSnapPlanner.snapTarget(
      projectedOffset: base.nextUp,
      currentOffset: base,
      velocity: 450.0,
      maxOffset: 46_000_000.0,
      behavior: alignedHigh
    )
    expectNear(forwardAligned, base + stride, tolerance: 1e-4)
  }
}
