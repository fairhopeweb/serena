/// How a virtualized list assigns a height to rows that have never been measured.
@frozen
public enum RowHeightEstimate: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Keep the supplied row height until that row is measured.
  case fixed(Double)
  /// Use the current measurements' mean, rounded to 1/64 pt for exact pixel-grid sums.
  /// Keep the carried estimate or fallback when the rounded mean is zero, so empty
  /// measured rows cannot collapse the unmeasured part of the list.
  case runningMean(fallback: Double)
}

package struct SpliceDelta: BitwiseCopyable {
  package let extentDelta: Double
}

/// Double-precision row coordinates with O(1) uniform initialization, O(log N) edits,
/// and O(1) measurement invalidation. Each index belongs to one list controller.
package final class VariableHeightIndex {
  package private(set) var count: Int
  package let spacing: Double
  private let fallback: Double
  private let adaptive: Bool
  private var carried: Double
  private var tree = RowHeightTree()

  package convenience init(count: Int, estimatedRowHeight: Double, spacing: Double = 0.0) {
    self.init(count: count, estimate: .fixed(estimatedRowHeight), spacing: spacing)
  }

  package init(count: Int, estimate: RowHeightEstimate, spacing: Double = 0.0) {
    let raw: Double
    switch estimate {
    case .fixed(let value):
      adaptive = false
      raw = value
    case .runningMean(let value):
      adaptive = true
      raw = value
    }
    fallback = raw.isFinite && raw > 0 ? raw : 44
    carried = fallback
    self.count = min(max(count, 0), Int.max - 1)
    self.spacing = spacing > 0 && (spacing + fallback).isFinite ? spacing : 0
  }

  package var stamp: UInt32 { UInt32(truncatingIfNeeded: tree.generation) }
  package var measuredCount: Int { tree.current.measuredCount }

  package var estimatedRowHeight: Double {
    guard adaptive else { return fallback }
    let fresh = tree.current
    guard fresh.measuredCount > 0, fresh.measuredHeightSum.isFinite else { return carried }
    let mean = fresh.measuredHeightSum / Double(fresh.measuredCount)
    let scaled = mean * 64
    let rounded = scaled.isFinite ? scaled.rounded() / 64 : mean
    return rounded > 0 ? rounded : carried
  }

  /// The last row has no trailing gap. Derive the tail from its actual prefix to ensure
  /// exact equality with that prefix when the last row has zero height.
  package var totalContentExtent: Double {
    guard count > 0 else { return 0 }
    return offset(of: count - 1) + height(at: count - 1)
  }

  package func height(at index: Int) -> Double {
    guard index >= 0, index < count else { return 0 }
    guard tree.root >= 0 else { return estimatedRowHeight }
    let height = tree.row(at: index).height
    return height < 0 ? estimatedRowHeight : height
  }

  package func isRowMeasured(at index: Int) -> Bool {
    guard index >= 0, index < count, tree.root >= 0 else { return false }
    let row = tree.row(at: index)
    return row.height >= 0 && row.generation == tree.generation
  }

  package func forEachMeasuredHeight(_ body: (Int, Double) -> Void) {
    tree.visit(tree.root, at: 0, body: body)
  }

  /// Existing per-row values remain in the geometry as provisional heights.
  package func invalidateMeasurements() {
    carried = estimatedRowHeight
    tree.generation &+= 1
  }

  package func offset(of index: Int) -> Double {
    guard index > 0, count > 0 else { return 0 }
    if index >= count { return totalContentExtent }
    if tree.root < 0 { return Double(index) * (estimatedRowHeight + spacing) }
    return tree.prefix(index, estimate: estimatedRowHeight, spacing: spacing)
  }

  /// Return the row at the supplied coordinate, clamped to the content boundaries.
  package func rowIndex(atOffset y: Double) -> Int {
    guard count > 1, y.isFinite, y > 0 else { return 0 }
    if y >= totalContentExtent { return count - 1 }
    let estimate = estimatedRowHeight
    if tree.root < 0 {
      let stride = estimate + spacing
      let quotient = (y / stride).rounded(.down)
      var i = quotient >= Double(count - 1) ? count - 1 : Int(quotient)
      while i + 1 < count && Double(i + 1) * stride <= y { i += 1 }
      while i > 0 && Double(i) * stride > y { i -= 1 }
      return i
    }
    return min(count - 1, tree.index(at: y, estimate: estimate, spacing: spacing))
  }

  /// Record a fresh measurement even when it matches the estimate.
  @discardableResult
  package func updateMeasuredHeight(at index: Int, height: Double) -> Double {
    guard index >= 0, index < count, height.isFinite else { return 0 }
    let previous = self.height(at: index)
    let sanitized = max(0, height)
    let value = abs(sanitized - previous) < 1e-6 ? previous : sanitized
    if value != previous || !isRowMeasured(at: index) {
      tree.measure(index, height: value, count: count)
    }
    return value - previous
  }

  /// Include changes in the shared estimate when preserving the anchor's screen position.
  @discardableResult
  package func updateMeasuredHeightAnchored(
    at index: Int,
    height: Double,
    scrollOffset: inout Double,
    anchorIndex: Int
  ) -> Double {
    let before = adaptive ? offset(of: anchorIndex) : 0
    let delta = updateMeasuredHeight(at: index, height: height)
    let shift = adaptive ? offset(of: anchorIndex) - before : (index < anchorIndex ? delta : 0)
    if shift != 0 && !shift.isNaN {
      let adjusted = scrollOffset.isFinite ? scrollOffset + shift : 0
      scrollOffset = min(.greatestFiniteMagnitude, max(0, adjusted))
    }
    return delta
  }

  package func insert(count: Int, at index: Int) {
    splice(removing: index..<index, inserting: count)
  }

  package func remove(range: Range<Int>) {
    splice(removing: range, inserting: 0)
  }

  /// Edit an unmeasured range in O(log N) and seed supplied heights in O(k log N).
  /// Nil, omitted and non-finite heights are estimates. Invalid edits leave the index intact.
  @discardableResult
  package func splice(
    removing range: Range<Int>, inserting inserted: Int, measuredHeights: [Double?] = []
  ) -> SpliceDelta {
    guard range.lowerBound >= 0, range.upperBound <= count, inserted >= 0,
      inserted <= Int.max - 1 - (count - range.count)
    else { return SpliceDelta(extentDelta: 0) }
    let before = totalContentExtent
    tree.splice(removing: range, inserting: inserted)
    count = count - range.count + inserted
    for i in 0..<min(inserted, measuredHeights.count) {
      if let height = measuredHeights[i], height.isFinite {
        tree.measure(range.lowerBound + i, height: max(0, height), count: count)
      }
    }
    let after = totalContentExtent
    return SpliceDelta(extentDelta: after == before ? 0 : after - before)
  }

  package func reset(count: Int) {
    self.count = min(max(count, 0), Int.max - 1)
    carried = fallback
    tree = RowHeightTree()
  }

  /// Computes the materialized row range intersecting
  /// `[viewportOffset, viewportOffset + viewportExtent)`, expanded by `overscan` rows on both ends
  /// and clamped to `0..<count`. Returns `0..<0` when empty, invalid, or disjoint from content.
  package func visibleRange(
    viewportOffset: Double,
    viewportExtent: Double,
    overscan: Int = 4
  ) -> Range<Int> {
    guard
      count > 0,
      viewportOffset.isFinite,
      viewportExtent.isFinite,
      viewportExtent > 0.0
    else {
      return 0..<0
    }

    let total = totalContentExtent
    let viewportEnd = viewportOffset + viewportExtent
    let isPastEnd = total > 0.0 ? viewportOffset >= total : viewportOffset > 0.0
    guard viewportEnd > 0.0 && !isPastEnd else {
      return 0..<0
    }

    let safeOverscan = max(0, overscan)
    let first = rowIndex(atOffset: viewportOffset)
    let last =
      viewportEnd.isFinite ? max(first, rowIndex(atOffset: viewportEnd.nextDown)) : count - 1

    let lower = first > safeOverscan ? first - safeOverscan : 0
    let upperHeadroom = count - last - 1
    let upper = safeOverscan < upperHeadroom ? last + 1 + safeOverscan : count
    return lower..<upper
  }
}
