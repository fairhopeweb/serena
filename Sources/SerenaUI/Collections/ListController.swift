public import Observation
public import SerenaLayout
public import SerenaRuntime

/// Observable scroll and measurement state for a variable-height list or lazy stack.
@AppActor
@Observable
public final class ListController {
  package let index: VariableHeightIndex

  // A layout probe updates these backing values silently. Public mutations deliver observation
  // events, while the host decides which prepaint probes require another lowering.
  @ObservationIgnored internal var currentOffset: Double
  @ObservationIgnored internal var viewport: Double
  @ObservationIgnored internal var bufferRows: Int
  @ObservationIgnored internal var probeBuffer = 0
  @ObservationIgnored internal var mounted: Range<Int>
  @ObservationIgnored internal weak var selectionPins: ListSelectionPins?
  @ObservationIgnored internal var commits: UInt64 = 1
  @ObservationIgnored internal var insets: EdgeInsets = .zero
  @ObservationIgnored internal var measuredWidth: Double?
  @ObservationIgnored internal var source = ListRowIndex()
  @ObservationIgnored internal var pending: ListPosition? = .initial
  @ObservationIgnored internal var initialAnchor: Double?
  @ObservationIgnored internal var sizeAnchor: Double?
  @ObservationIgnored internal var alignment: Double = 0
  @ObservationIgnored internal var adjustment: Double = 0
  @ObservationIgnored internal var adjustmentGeneration: UInt64 = 0
  @ObservationIgnored internal var jumpGeneration = ListController.issueJumpGeneration()

  // A single node may alternate between different controllers. Their jump tokens must remain
  // distinct even when both controllers have received the same number of commands.
  private static var nextGeneration: UInt64 = 0

  internal static func issueJumpGeneration() -> UInt64 {
    nextGeneration &+= 1
    return nextGeneration
  }

  public var scrollOffset: Double {
    access(keyPath: \.scrollOffset)
    return currentOffset
  }

  public var viewportExtent: Double {
    get {
      access(keyPath: \.viewportExtent)
      return viewport
    }
    set {
      withMutation(keyPath: \.viewportExtent) {
        viewport = newValue.isFinite ? max(0, newValue) : 0
      }
    }
  }

  public var overscan: Int {
    get {
      access(keyPath: \.overscan)
      return bufferRows
    }
    set {
      withMutation(keyPath: \.overscan) {
        bufferRows = max(0, newValue)
      }
    }
  }

  public var materializedRange: Range<Int> {
    access(keyPath: \.materializedRange)
    return mounted
  }

  public var windowCommitCount: UInt64 {
    access(keyPath: \.windowCommitCount)
    return commits
  }

  public convenience init(
    count: Int,
    estimatedRowHeight: Double = 44.0,
    spacing: Double = 0.0,
    viewportExtent: Double = 600.0,
    overscan: Int = 4,
    initialScrollOffset: Double = 0.0
  ) {
    self.init(
      count: count, estimate: .fixed(estimatedRowHeight), spacing: spacing,
      viewportExtent: viewportExtent, overscan: overscan, initialScrollOffset: initialScrollOffset
    )
  }

  public init(
    count: Int,
    estimate: RowHeightEstimate,
    spacing: Double = 0.0,
    viewportExtent: Double = 600.0,
    overscan: Int = 4,
    initialScrollOffset: Double = 0.0
  ) {
    let idx = VariableHeightIndex(count: count, estimate: estimate, spacing: spacing)
    let safeView = viewportExtent.isFinite ? max(0.0, viewportExtent) : 600.0
    let safeOver = max(0, overscan)
    let maxOff = max(0.0, idx.totalContentExtent - safeView)
    let safeOff = initialScrollOffset.isFinite ? min(max(initialScrollOffset, 0.0), maxOff) : 0.0
    self.index = idx
    self.viewport = safeView
    self.bufferRows = safeOver
    self.currentOffset = safeOff
    self.mounted = idx.visibleRange(
      viewportOffset: safeOff, viewportExtent: safeView, overscan: safeOver
    )
    if initialScrollOffset.isFinite && initialScrollOffset > 0 {
      pending = .offset(initialScrollOffset)
    }
  }

  public var count: Int { index.count }
  /// Number of rows measured for the current layout, including rows matching the estimate.
  public var measuredRowCount: Int { index.measuredCount }
  public var totalContentExtent: Double { index.totalContentExtent }
  public var maxScrollOffset: Double {
    max(0, totalContentExtent + Double(insets.top) + Double(insets.bottom) - viewportExtent)
  }

  internal var contentOrigin: Double {
    let slack = viewport - Double(insets.top) - Double(insets.bottom) - totalContentExtent
    return Double(insets.top) + max(0, slack) * alignment
  }

  /// Returns false while the viewport stays inside the buffered window.
  public func needsWindowCommit(forScrollOffset newOffset: Double) -> Bool {
    guard count > 0 && viewportExtent > 0 else { return !materializedRange.isEmpty }
    let lo = materializedRange.lowerBound
    let hi = materializedRange.upperBound
    if lo < 0 || hi > count { return true }
    let vis = index.visibleRange(
      viewportOffset: clampOffset(newOffset) - contentOrigin,
      viewportExtent: viewportExtent,
      overscan: 0
    )
    guard !vis.isEmpty else { return !materializedRange.isEmpty }
    guard !materializedRange.isEmpty else { return true }
    if vis.lowerBound < lo || vis.upperBound > hi { return true }
    if overscan == 0 { return false }
    let m = overscan >= 2 ? 1 : 0
    return (lo > 0 && vis.lowerBound <= lo + m) || (hi < count && vis.upperBound >= hi - m)
  }

  /// Explicitly positions the list and reports whether the buffered window needs refreshing.
  @discardableResult
  public func updateScrollOffset(_ newOffset: Double) -> Bool {
    setOffset(newOffset, request: .offset(newOffset))
  }

  internal func syncScroll(by delta: Float) {
    guard delta.isFinite else { return }
    _ = setOffset(currentOffset + Double(delta), request: nil)
  }

  @discardableResult
  internal func setOffset(_ newOffset: Double, request: ListPosition?) -> Bool {
    let clamped = clampOffset(newOffset)
    let refresh = needsWindowCommit(forScrollOffset: clamped)
    pending = request
    if request != nil { jumpGeneration = Self.issueJumpGeneration() }
    guard currentOffset != clamped || refresh || request != nil else { return false }
    ScrollDirtyScope.$isActive.withValue(true) {
      withMutation(keyPath: \.scrollOffset) {
        currentOffset = clamped
      }
      if refresh || request != nil {
        withMutation(keyPath: \.materializedRange) {
          if refresh {
            withMutation(keyPath: \.windowCommitCount) {
              recomputeMaterializedRange()
            }
          }
        }
      }
    }
    return refresh
  }

  /// Resolves the point offset for a row in O(log N). A positive offset scrolls into the row.
  public func resolveTargetOffset(
    rowIndex: Int, anchor: ScrollAnchor = .top, offset: Double = 0
  ) -> Double {
    guard count > 0 else { return 0 }
    let idx = min(max(rowIndex, 0), count - 1)
    let height = index.height(at: idx)
    let available = viewportExtent - Double(insets.top) - Double(insets.bottom)
    let displacement: Double =
      switch anchor {
      case .top, .leading: 0
      case .center: (height - available) * 0.5
      case .bottom, .trailing: height - available
      }
    return clampOffset(index.offset(of: idx) + displacement + (offset.isFinite ? offset : 0))
  }

  @discardableResult
  public func scrollTo(rowIndex: Int, anchor: ScrollAnchor = .top, offset: Double = 0) -> Double {
    let target = resolveTargetOffset(rowIndex: rowIndex, anchor: anchor, offset: offset)
    setOffset(target, request: .row(rowIndex, anchor, offset))
    return target
  }

  /// Restores a saved position, even before the first lowering. If the key has been deleted,
  /// the nearest surviving predecessor opens at its top. Supply predecessors nearest first.
  @discardableResult
  public func scrollTo<ID: Hashable>(
    id: ID, anchor: ScrollAnchor = .top, offset: Double = 0, fallbackBefore: [ID] = []
  ) -> Double? {
    let mark = ListPosition.key(
      AnyHashable(id), anchor, offset, fallbackBefore.map { AnyHashable($0) })
    let target = resolve(mark)
    // The next commit can bind a different collection or a version containing this key.
    setOffset(target ?? currentOffset, request: mark)
    return target
  }

  public func ensureVisible(rowIndex: Int) {
    guard count > 0 && viewportExtent > 0 else { return }
    let top = resolveTargetOffset(rowIndex: rowIndex)
    let bottom = resolveTargetOffset(rowIndex: rowIndex, anchor: .bottom)
    if top < currentOffset {
      updateScrollOffset(top)
    } else if bottom > currentOffset {
      updateScrollOffset(bottom)
    }
  }

  public func updateViewportExtent(_ newExtent: Double) {
    let safe = newExtent.isFinite ? max(0, newExtent) : 0
    guard safe != viewport else { return }
    withMutation(keyPath: \.viewportExtent) {
      updateRows {
        let anchor = captureAnchor()
        viewport = safe
        restore(anchor)
      }
    }
  }

  public func reset(count: Int) {
    updateRows {
      source = ListRowIndex()
      pending = nil
      index.reset(count: count)
      currentOffset = clampOffset(currentOffset)
      jumpGeneration = Self.issueJumpGeneration()
      recomputeMaterializedRange()
    }
  }

  internal func updateRows(_ body: () -> Void) {
    withMutation(keyPath: \.scrollOffset) {
      withMutation(keyPath: \.windowCommitCount) {
        withMutation(keyPath: \.materializedRange, body)
      }
    }
  }

  internal func clampOffset(_ raw: Double) -> Double {
    guard raw.isFinite else { return raw == .infinity ? maxScrollOffset : 0 }
    return min(max(raw, 0), maxScrollOffset)
  }

  internal func recomputeMaterializedRange() {
    let next = index.visibleRange(
      viewportOffset: currentOffset - contentOrigin,
      viewportExtent: viewport,
      overscan: max(bufferRows, probeBuffer)
    )
    if next != mounted {
      mounted = next
      commits &+= 1
    }
  }
}
