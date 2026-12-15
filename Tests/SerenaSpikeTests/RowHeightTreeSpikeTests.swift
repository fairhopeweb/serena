import SerenaLayout
import Testing

/// A flat height oracle, deliberately independent of all tree aggregates.
private struct HeightOracle {
  private struct Row {
    var height: Double?
    var fresh: Bool
  }

  private var rows: [Row] = []
  private var carried = 44.0
  private var random: UInt64 = 0x203B_3292_1A41_AB17
  private let adaptive: Bool
  let index: VariableHeightIndex

  init(adaptive: Bool) {
    self.adaptive = adaptive
    let estimate: RowHeightEstimate = adaptive ? .runningMean(fallback: 44) : .fixed(44)
    index = VariableHeightIndex(count: 0, estimate: estimate, spacing: 0.25)
  }

  private mutating func roll(_ bound: Int) -> Int {
    random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int((random >> 16) % UInt64(max(1, bound)))
  }

  mutating func step() {
    let start = roll(rows.count + 1)
    let end = start + min(rows.count - start, roll(17))
    let action = rows.isEmpty ? 0 : (rows.count > 384 ? 1 : roll(6))
    switch action {
    case 0:
      let count = roll(16) + 1
      index.insert(count: count, at: start)
      rows.insert(
        contentsOf: repeatElement(Row(height: nil, fresh: false), count: count), at: start)
    case 1:
      index.remove(range: start..<end)
      rows.removeSubrange(start..<end)
    case 2:
      let count = roll(16)
      let heights: [Double?] = (0..<count).map { _ in
        roll(3) == 0 ? nil : Double(roll(1_600)) / 8
      }
      index.splice(removing: start..<end, inserting: count, measuredHeights: heights)
      rows.replaceSubrange(
        start..<end, with: heights.map { Row(height: $0, fresh: $0 != nil) })
    case 3, 4:
      let position = roll(rows.count)
      let height = Double(roll(1_600)) / 8
      index.updateMeasuredHeight(at: position, height: height)
      rows[position] = Row(height: height, fresh: true)
    default:
      carried = statistics().estimate
      index.invalidateMeasurements()
      for i in rows.indices { rows[i].fresh = false }
    }
  }

  private func statistics() -> (count: Int, estimate: Double) {
    var count = 0
    var sum = 0.0
    for row in rows where row.fresh {
      count += 1
      sum += row.height ?? 0
    }
    let mean = adaptive && count > 0 ? (sum * 64 / Double(count)).rounded() / 64 : carried
    return (count, mean > 0 ? mean : carried)
  }

  mutating func mismatch() -> String? {
    let (count, estimate) = statistics()
    guard index.count == rows.count, index.measuredCount == count,
      index.estimatedRowHeight == estimate
    else { return "count or estimate" }
    let probe = roll(rows.count + 1)
    let y = Double(roll(rows.count * 12_800)) / 64
    var cursor = 0.0
    var match = 0
    for i in rows.indices {
      let h = rows[i].height ?? estimate
      if i == probe {
        guard index.height(at: i) == h, index.isRowMeasured(at: i) == rows[i].fresh,
          index.offset(of: i) == cursor, index.rowIndex(atOffset: cursor) == i
        else { return "row \(i), expected \(h) at \(cursor)" }
      }
      if y >= cursor { match = i }
      cursor += h
      if i + 1 < rows.count { cursor += 0.25 }
    }
    guard index.totalContentExtent == cursor, index.offset(of: rows.count) == cursor,
      index.rowIndex(atOffset: y) == match
    else { return "extent \(cursor), expected row \(match) at \(y)" }
    return nil
  }
}

@Suite("Splicing row height tree")
struct RowHeightTreeSpikeTests {
  @Test("10,000 seeded mutations match exact dyadic prefixes", arguments: [false, true])
  func mixedSplices(adaptive: Bool) {
    var oracle = HeightOracle(adaptive: adaptive)
    for iteration in 0..<10_000 {
      oracle.step()
      if let error = oracle.mismatch() {
        Issue.record("Mutation \(iteration) failed at \(error)")
        return
      }
    }
  }

  @Test("Large subtrees detach, rebalance and accept measurements after repeated invalidation")
  func deepTree() {
    let index = VariableHeightIndex(count: 0, estimatedRowHeight: 44)
    let heights: [Double?] = (0..<20_000).map { Double($0 + 1) }
    index.splice(removing: 0..<0, inserting: heights.count, measuredHeights: heights)
    #expect(index.measuredCount == 20_000)
    #expect(index.offset(of: 10_000) == 50_005_000)
    index.invalidateMeasurements()
    index.updateMeasuredHeight(at: 18_000, height: 75)
    index.invalidateMeasurements()
    index.updateMeasuredHeight(at: 19_999, height: 75)
    index.remove(range: 1..<18_000)
    #expect(index.measuredCount == 1)
    #expect(index.height(at: 1) == 75)
    #expect(!index.isRowMeasured(at: 1))
    #expect(index.isRowMeasured(at: 2_000))
    index.insert(count: 1_000_000_000, at: 1)
    #expect(index.offset(of: 1_000_000_001) == 44_000_000_001)
    #expect(index.rowIndex(atOffset: 44_000_000_076) == 1_000_000_002)
    index.remove(range: 1..<1_000_000_001)
    var measured: [Int: Double] = [:]
    index.forEachMeasuredHeight { measured[$0] = $1 }
    #expect(measured == [2_000: 75])
    for i in 0..<2_001 { index.updateMeasuredHeight(at: i, height: Double(i + 1)) }
    #expect(index.measuredCount == 2_001)
    #expect(index.totalContentExtent == 2_003_001)
  }

  @Test("Current measurements change only floating rows and adjust the full anchor prefix")
  func adaptiveAnchor() {
    let index = VariableHeightIndex(count: 6, estimate: .runningMean(fallback: 10))
    index.updateMeasuredHeight(at: 0, height: 20)
    index.updateMeasuredHeight(at: 3, height: 60)
    let stamp = index.stamp
    index.invalidateMeasurements()
    #expect(index.stamp != stamp)
    #expect(index.measuredCount == 0)
    #expect(index.estimatedRowHeight == 40)
    var scroll = index.offset(of: 3) - 7
    index.updateMeasuredHeightAnchored(
      at: 5, height: 50, scrollOffset: &scroll, anchorIndex: 3)
    #expect(scroll == 113)
    #expect(index.offset(of: 3) - scroll == 7)
    #expect(index.height(at: 0) == 20)
    #expect(index.height(at: 2) == 50)
    index.updateMeasuredHeightAnchored(
      at: 3, height: 60, scrollOffset: &scroll, anchorIndex: 3)
    #expect(index.estimatedRowHeight == 55)
    #expect(scroll == 123)
    #expect(index.offset(of: 3) - scroll == 7)
    index.reset(count: 6)
    #expect(index.estimatedRowHeight == 10)
    #expect(index.measuredCount == 0)
  }

  @Test("Zero measured rows keep a 20,000-row adaptive list virtualized across invalidation")
  func zeroAdaptiveMean() {
    let index = VariableHeightIndex(count: 20_000, estimate: .runningMean(fallback: 44))
    index.updateMeasuredHeight(at: 0, height: 0)
    #expect(index.isRowMeasured(at: 0))
    #expect(index.height(at: 0) == 0)
    #expect(index.totalContentExtent == 19_999 * 44)
    #expect(index.visibleRange(viewportOffset: 0, viewportExtent: 500) == 0..<17)
    index.invalidateMeasurements()
    #expect(!index.isRowMeasured(at: 0))
    #expect(index.height(at: 0) == 0)
    #expect(index.estimatedRowHeight == 44)
    index.updateMeasuredHeight(at: 1, height: 50)
    index.invalidateMeasurements()
    index.updateMeasuredHeight(at: 0, height: 0)
    index.updateMeasuredHeight(at: 2, height: 0.001)
    #expect(index.estimatedRowHeight == 50)
    #expect(index.height(at: 2) == 0.001)
    #expect(index.height(at: 3) == 50)
    #expect(index.visibleRange(viewportOffset: 0, viewportExtent: 500) == 0..<16)
  }

  @Test("Invalid ranges and impossible counts are atomic, malformed heights remain estimates")
  func defensiveSplicing() {
    let index = VariableHeightIndex(count: 3, estimatedRowHeight: 10, spacing: 1)
    index.updateMeasuredHeight(at: 1, height: 30)
    index.insert(count: Int.max, at: 1)
    index.remove(range: Int.min..<Int.max)
    index.splice(removing: 0..<1, inserting: -2)
    index.splice(removing: 1..<4, inserting: 3)
    #expect(index.count == 3)
    #expect(index.isRowMeasured(at: 1))
    let delta = index.splice(
      removing: 0..<1, inserting: 4, measuredHeights: [.infinity, .nan, -2, nil, 20])
    #expect(index.count == 6)
    #expect(index.measuredCount == 2)
    #expect(index.height(at: 2) == 0)
    #expect(index.height(at: 4) == 30)
    #expect(index.totalContentExtent == 75)
    #expect(delta.extentDelta == 23)

    let huge = VariableHeightIndex(count: Int.max, estimatedRowHeight: 1)
    huge.updateMeasuredHeight(at: 0, height: 7)
    huge.insert(count: 2, at: 0)
    #expect(huge.count == Int.max - 1)
    huge.remove(range: 1..<(Int.max - 2))
    #expect(huge.count == 2)
    #expect(huge.totalContentExtent == 8)
  }
}
