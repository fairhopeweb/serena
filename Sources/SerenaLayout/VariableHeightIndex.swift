/// Fenwick-tree (Binary Indexed Tree) variable-height row index with `Double`-precision
/// virtual coordinates for 1,000,000+ row lists.
///
/// Unmeasured rows default to `estimatedRowHeight` with `O(1)` lazy initialization (zero BIT
/// allocation until a measured row differs from `estimatedRowHeight`). Once specialized, height
/// updates, offset queries, and offset-to-row lookups all run in `O(log N)` using a non-negative
/// actual-stride `UniqueArray<Double>` Fenwick tree and direct binary lifting.
package final class VariableHeightIndex {
  private static let defaultEstimatedRowHeight = 44.0
  private static let heightEpsilon = 1e-6
  private static let minRebuildInterval = 4_096

  package private(set) var count: Int
  package let estimatedRowHeight: Double
  package let spacing: Double

  private let stride: Double
  private var measuredOverrides: [Int: Double]
  private var bit: UniqueArray<Double>
  private var mutationCount: Int

  /// Creates an index for `count` rows using `estimatedRowHeight` and inter-row `spacing`.
  ///
  /// Non-finite or non-positive `estimatedRowHeight` falls back to `44.0`; negative or non-finite
  /// `spacing` falls back to `0.0`. No Fenwick buffer is allocated until a measured height
  /// diverges from `estimatedRowHeight`.
  package init(count: Int, estimatedRowHeight: Double, spacing: Double = 0.0) {
    let safeCount = min(max(count, 0), Int.max - 1)
    let safeEstimated =
      estimatedRowHeight.isFinite && estimatedRowHeight > 0.0
      ? estimatedRowHeight
      : Self.defaultEstimatedRowHeight
    let rawSpacing = spacing.isFinite && spacing >= 0.0 ? spacing : 0.0
    let safeSpacing = (safeEstimated + rawSpacing).isFinite ? rawSpacing : 0.0

    self.count = safeCount
    self.estimatedRowHeight = safeEstimated
    self.spacing = safeSpacing
    self.stride = safeEstimated + safeSpacing
    self.measuredOverrides = [:]
    self.bit = UniqueArray<Double>()
    self.mutationCount = 0
  }

  /// Number of rows with recorded measured height overrides.
  package var measuredCount: Int {
    measuredOverrides.count
  }

  /// Total scrollable extent across all rows and inter-row spacing in points.
  ///
  /// Computed directly from `offset(of: count - 1) + height(at: count - 1)` so
  /// `offset(of: count - 1) <= offset(of: count) == totalContentExtent` holds bit-for-bit.
  package var totalContentExtent: Double {
    guard count > 0 else {
      return 0.0
    }
    return offset(of: count - 1) + height(at: count - 1)
  }

  /// Returns the current height (measured override or `estimatedRowHeight`) for `index`,
  /// or `0.0` when `index` is out of bounds.
  package func height(at index: Int) -> Double {
    guard index >= 0 && index < count else {
      return 0.0
    }
    return measuredOverrides[index] ?? estimatedRowHeight
  }

  /// Returns the leading coordinate of row `index` in points.
  ///
  /// Indices `<= 0` return `0.0`; indices `>= count` return `totalContentExtent` (without trailing
  /// spacing after the final row).
  package func offset(of index: Int) -> Double {
    guard count > 0 && index > 0 else {
      return 0.0
    }
    if index >= count {
      return totalContentExtent
    }
    if bit.isEmpty {
      return Double(index) * stride
    }
    return prefixSum(upTo: index)
  }

  /// Maps a virtual content offset `y` to the row index covering `y` in `O(1)` (uniform) or
  /// `O(log N)` (specialized binary lifting).
  ///
  /// Returns `0` when `count == 0`, `!y.isFinite`, or `y <= 0.0`, and `count - 1` when
  /// `y >= totalContentExtent`. For any interior offset, returns `i` such that
  /// `offset(of: i) <= y < offset(of: i + 1)`.
  package func rowIndex(atOffset y: Double) -> Int {
    guard count > 1 && y.isFinite && y > 0.0 else {
      return 0
    }
    let total = totalContentExtent
    if y >= total {
      return count - 1
    }
    if bit.isEmpty {
      return uniformRowIndex(atOffset: y)
    }
    return fenwickRowIndex(atOffset: y)
  }

  /// Records a measured `height` for `index` and returns `delta = newHeight - oldHeight`.
  ///
  /// Out-of-bounds indices, non-finite heights, and changes smaller than `1e-6` are no-ops
  /// returning `0.0`. Finite negative heights are clamped to `0.0`. Reverting all rows back to
  /// `estimatedRowHeight` releases the Fenwick buffer and restores the `O(1)` uniform fast path.
  @discardableResult
  package func updateMeasuredHeight(at index: Int, height: Double) -> Double {
    guard index >= 0 && index < count && height.isFinite else {
      return 0.0
    }
    let sanitizedHeight = max(0.0, height)
    let oldHeight = measuredOverrides[index] ?? estimatedRowHeight
    let isReverting = abs(sanitizedHeight - estimatedRowHeight) < Self.heightEpsilon
    let targetHeight = isReverting ? estimatedRowHeight : sanitizedHeight
    let delta = targetHeight - oldHeight
    guard abs(delta) >= Self.heightEpsilon else {
      return 0.0
    }

    if isReverting {
      measuredOverrides.removeValue(forKey: index)
      if measuredOverrides.isEmpty {
        bit = UniqueArray<Double>()
        mutationCount = 0
        return delta
      }
    } else {
      ensureBITAllocated()
      measuredOverrides[index] = targetHeight
    }

    addBITDelta(at: index + 1, delta: delta)
    return delta
  }

  /// Updates the measured height for `index` and shifts `scrollOffset` by `delta` when
  /// `index < anchorIndex`, keeping `anchorIndex` pixel-locked on screen with zero scroll jump.
  @discardableResult
  package func updateMeasuredHeightAnchored(
    at index: Int,
    height: Double,
    scrollOffset: inout Double,
    anchorIndex: Int
  ) -> Double {
    let delta = updateMeasuredHeight(at: index, height: height)
    if delta != 0.0 && index < anchorIndex {
      let adjusted = scrollOffset.isFinite ? scrollOffset + delta : 0.0
      if adjusted.isFinite {
        scrollOffset = max(0.0, adjusted)
      } else {
        scrollOffset = adjusted == .infinity ? .greatestFiniteMagnitude : 0.0
      }
    }
    return delta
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

  /// Resets the index to `count` unmeasured rows, releasing any allocated Fenwick storage.
  package func reset(count: Int) {
    self.count = min(max(count, 0), Int.max - 1)
    self.measuredOverrides.removeAll(keepingCapacity: false)
    self.bit = UniqueArray<Double>()
    self.mutationCount = 0
  }

  private func uniformRowIndex(atOffset y: Double) -> Int {
    let rawIndex = (y / stride).rounded(.down)
    var candidate = rawIndex >= Double(count - 1) ? count - 1 : max(Int(rawIndex), 0)
    while candidate + 1 < count && Double(candidate + 1) * stride <= y {
      candidate += 1
    }
    while candidate > 0 && Double(candidate) * stride > y {
      candidate -= 1
    }
    return candidate
  }

  private func fenwickRowIndex(atOffset y: Double) -> Int {
    var idx = 0
    var running = 0.0
    var bitMask = Self.highestPowerOfTwo(atMost: count - 1)
    while bitMask > 0 {
      let next = idx + bitMask
      if next < count {
        let nextTotal = running + bit[next]
        if nextTotal <= y {
          idx = next
          running = nextTotal
        }
      }
      bitMask >>= 1
    }
    return idx
  }

  private func ensureBITAllocated() {
    guard bit.isEmpty && count > 0 else {
      return
    }
    var tree = UniqueArray<Double>(repeating: 0.0, count: count + 1)
    for k in 1...count {
      tree[k] = Double(k & -k) * stride
    }
    bit = tree
    mutationCount = 0
  }

  private func rebuildBIT() {
    guard count > 0 else {
      bit = UniqueArray<Double>()
      mutationCount = 0
      return
    }
    var tree = UniqueArray<Double>(repeating: 0.0, count: count + 1)
    for i in 0..<count {
      let rowHeight = measuredOverrides[i] ?? estimatedRowHeight
      let oneBased = i + 1
      tree[oneBased] += rowHeight + spacing
      let step = oneBased & -oneBased
      if count - oneBased >= step {
        tree[oneBased + step] += tree[oneBased]
      }
    }
    bit = tree
    mutationCount = 0
  }

  private func addBITDelta(at oneBasedIndex: Int, delta: Double) {
    var cursor = oneBasedIndex
    let limit = count
    while cursor <= limit {
      let updated = bit[cursor] + delta
      bit[cursor] = updated
      if !updated.isFinite || updated < 0.0 {
        rebuildBIT()
        return
      }
      let step = cursor & -cursor
      if limit - cursor < step {
        break
      }
      cursor += step
    }
    mutationCount += 1
    if mutationCount >= max(Self.minRebuildInterval, count) {
      rebuildBIT()
    }
  }

  /// Sums non-negative actual-stride BIT buckets over `1...prefixCount` in MSB-to-LSB bit order so
  /// `offset(of:)` matches `fenwickRowIndex`'s binary-lifting accumulation bit-for-bit.
  private func prefixSum(upTo prefixCount: Int) -> Double {
    guard !bit.isEmpty && prefixCount > 0 else {
      return 0.0
    }
    var sum = 0.0
    var prefix = 0
    var remaining = min(prefixCount, count)
    while remaining > 0 {
      let highestBit = 1 << (Int.bitWidth - 1 - remaining.leadingZeroBitCount)
      prefix |= highestBit
      sum += bit[prefix]
      remaining ^= highestBit
    }
    return sum
  }

  private static func highestPowerOfTwo(atMost value: Int) -> Int {
    guard value > 0 else {
      return 0
    }
    return 1 << (Int.bitWidth - 1 - value.leadingZeroBitCount)
  }
}
