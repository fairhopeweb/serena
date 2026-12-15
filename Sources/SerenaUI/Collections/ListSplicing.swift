internal import SerenaLayout

extension ListController {
  /// Applies a structural edit to an indexed list. The anchor is a row in the source order.
  /// Omit it to keep the first visible row fixed, or to follow a pinned size-change anchor.
  /// Collections conforming to SpliceableCollection deliver these edits automatically.
  public func applySplice(removing: Range<Int>, inserting: Int, anchor: Int? = nil) {
    let edit = ListSplice(removing: removing, inserting: inserting)
    guard edit.resultingCount(count) != nil, !removing.isEmpty || inserting > 0 else { return }
    updateRows {
      source = ListRowIndex()
      if case .offset = pending, count > 0 { pending = nil }
      var saved = captureAnchor(anchor)
      splice(edit, preserving: &saved)
      restore(saved)
    }
  }

  /// Installs measured heights keyed by zero-based row index and compensates the viewport once.
  public func seedMeasuredHeights(_ heights: [Int: Double]) {
    guard !heights.isEmpty else { return }
    updateRows {
      let saved = captureAnchor()
      for (row, height) in heights {
        index.updateMeasuredHeight(at: row, height: height)
      }
      restore(saved)
    }
  }

  /// Exports current measurements keyed by zero-based row for an application cache.
  public func exportMeasuredHeights() -> [Int: Double] {
    var result: [Int: Double] = [:]
    index.forEachMeasuredHeight { row, height in result[row] = height }
    return result
  }

  /// Invalidates current measurements in O(1), retaining them as estimates until remeasured.
  public func invalidateMeasurements() {
    withMutation(keyPath: \.materializedRange) {
      index.invalidateMeasurements()
    }
  }

  public func isRowMeasured(at index: Int) -> Bool {
    self.index.isRowMeasured(at: index)
  }

  /// Records a measurement without moving the anchor, including when the running mean changes.
  @discardableResult
  public func reportMeasuredHeight(at rowIndex: Int, height: Double, anchorIndex: Int? = nil)
    -> Double
  {
    guard rowIndex >= 0 && rowIndex < count && height.isFinite else { return 0 }
    var delta = 0.0
    updateRows {
      let saved = captureAnchor(anchorIndex)
      delta = index.updateMeasuredHeight(at: rowIndex, height: height)
      restore(saved)
    }
    return delta
  }

  internal func rowIndex(for key: AnyHashable) -> Int? {
    guard let position = source.rowIndex(for: key), position >= 0, position < count else {
      return nil
    }
    return position
  }

  internal func reconcileRows(
    _ data: ListRowSource?, total: Int, preserving saved: inout ListViewportAnchor
  ) {
    if let edits = source.synchronize(data, from: count, to: total),
      Self.isValid(edits, from: count, to: total)
    {
      for edit in edits {
        splice(edit, preserving: &saved)
      }
    } else {
      // A missing or inconsistent journal cannot associate any measurement with a current row.
      index.reset(count: total)
      saved = captureAnchor()
      jumpGeneration = Self.issueJumpGeneration()
    }
  }

  private static func isValid(_ edits: [ListSplice], from start: Int, to end: Int) -> Bool {
    var count = start
    for edit in edits {
      guard let next = edit.resultingCount(count) else { return false }
      count = next
    }
    return count == end
  }

  private func splice(_ edit: ListSplice, preserving saved: inout ListViewportAnchor) {
    guard !edit.removing.isEmpty || edit.inserting > 0 else { return }
    if case .row(let row, let residual) = saved {
      saved = .row(edit.translated(row), residual)
    }
    if case .row(let row, let anchor, let offset) = pending, row >= 0, row < count {
      pending = .row(edit.translated(row), anchor, offset)
    } else if case .arrival(let row) = pending {
      pending = .arrival(edit.translated(row))
    } else if case .bottom = saved, pending == nil, count > 0, edit.removing.lowerBound == count {
      pending = .arrival(count)
    }
    index.splice(
      removing: edit.removing, inserting: edit.inserting, measuredHeights: edit.measuredHeights
    )
  }
}
