internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

/// A command stays live until the viewport and its materialized heights have settled.
internal enum ListPosition {
  case initial
  case offset(Double)
  case row(Int, ScrollAnchor, Double)
  case key(AnyHashable, ScrollAnchor, Double, [AnyHashable])
  case arrival(Int)
}

internal enum ListViewportAnchor {
  case offset(Double)
  case bottom
  case fraction(Double)
  case row(Int, Double)
}

extension ListController {
  internal func prepare(
    _ spec: LazyStackHelpers.PrepareSpec, view: Double, explicit: Bool, session: LoweringSession
  ) {
    let anchors = session.environment[DefaultScrollAnchorsKey.self]
    let horizontal = spec.isHorizontal
    func fraction(_ point: UnitPoint?) -> Double? {
      guard let point else { return nil }
      let value = horizontal ? point.x : point.y
      return value.isFinite ? Double(min(max(value, 0), 1)) : nil
    }
    initialAnchor = fraction(anchors.initialOffset)
    sizeAnchor = fraction(anchors.sizeChanges)
    let previous = currentOffset
    var saved = captureAnchor()
    alignment = fraction(anchors.alignment) ?? 0
    if !explicit { bufferRows = spec.overscan }
    // After the first layout, use the resolved container extent until the next probe.
    // A declared height may itself be constrained by the parent.
    if (!spec.probesLayout || measuredWidth == nil) && viewport != view { viewportExtent = view }
    reconcileRows(spec.data, total: spec.count, preserving: &saved)
    if case .key = pending, let request = pending, count > 0, resolve(request) == nil {
      pending = measuredWidth == nil ? .initial : nil
    }
    if let offset = spec.explicitScrollOffset {
      if abs(previous - clampOffset(offset)) > 1e-6 { jumpGeneration = Self.issueJumpGeneration() }
      pending = .offset(offset)
    }
    restore(saved)
    if !spec.probesLayout { pending = nil }
  }

  internal func captureAnchor(_ anchor: Int? = nil) -> ListViewportAnchor {
    if anchor == nil, pending == nil, let sizeAnchor {
      let position = sizeAnchor == 0 ? 0 : maxScrollOffset * sizeAnchor
      if abs(currentOffset - position) < 1e-6 {
        return sizeAnchor == 1 ? .bottom : .fraction(sizeAnchor)
      }
    }
    guard count > 0 else { return .offset(currentOffset) }
    let row = anchor ?? index.rowIndex(atOffset: currentOffset - contentOrigin)
    let clamped = min(max(0, row), count)
    return .row(clamped, currentOffset - index.offset(of: clamped))
  }

  internal func restore(_ saved: ListViewportAnchor) {
    let target: Double
    if let pending, let command = resolve(pending) {
      target = command
    } else {
      switch saved {
      case .row(let row, let partial): target = index.offset(of: row) + partial
      case .bottom: target = maxScrollOffset
      case .fraction(let amount): target = amount == 0 ? 0 : amount * maxScrollOffset
      case .offset(let offset): target = offset
      }
    }
    let next = clampOffset(target)
    if currentOffset != next {
      let sum = adjustment + (next - currentOffset)
      adjustment = sum.isFinite ? sum : 0
      adjustmentGeneration &+= 1
      currentOffset = next
    }
    recomputeMaterializedRange()
  }

  internal func resolve(_ request: ListPosition) -> Double? {
    switch request {
    case .initial:
      guard let initialAnchor else { return nil }
      return initialAnchor == 0 ? 0 : maxScrollOffset * initialAnchor
    case .offset(let offset): return clampOffset(offset)
    case .row(let row, let anchor, let offset):
      return resolveTargetOffset(rowIndex: row, anchor: anchor, offset: offset)
    case .key(let key, let anchor, let offset, let before):
      if let row = rowIndex(for: key) {
        return resolveTargetOffset(rowIndex: row, anchor: anchor, offset: offset)
      }
      for key in before {
        if let row = rowIndex(for: key) { return resolveTargetOffset(rowIndex: row) }
      }
      return nil
    case .arrival(let first):
      let available = viewport - Double(insets.top) - Double(insets.bottom)
      if first < count && index.height(at: first) > available {
        return resolveTargetOffset(rowIndex: first)
      }
      return maxScrollOffset
    }
  }

  /// Settle viewport, inset and measured-row changes together before scene emission.
  internal func resolveLayout(
    viewport: Double, width: Double, insets: EdgeInsets, rows: [(nodeID: NodeID, index: Int)],
    rectFor: (NodeID) -> LayoutRect?
  ) -> Bool {
    let offset = currentOffset
    let window = mounted
    let safeView = viewport.isFinite ? max(0, viewport) : 0
    let safeWidth = width.isFinite ? max(0, width) : 0
    let layoutChanged = self.viewport != safeView || self.insets != insets
    let saved = captureAnchor()
    if self.viewport != safeView { viewportExtent = safeView }
    self.insets = insets
    if let measuredWidth, measuredWidth != safeWidth { index.invalidateMeasurements() }
    measuredWidth = safeWidth
    var resized = false
    for row in rows {
      guard let rect = rectFor(row.nodeID), rect.height.isFinite, rect.height >= 0 else {
        continue
      }
      let delta = index.updateMeasuredHeight(at: row.index, height: Double(rect.height))
      if delta != 0 { resized = true }
    }
    probeBuffer = 0
    restore(saved)
    if !rows.isEmpty { extendProbeIfNeeded(from: window) }
    let retry = layoutChanged || resized || window != mounted || currentOffset != offset
    if !retry && count > 0 && safeView > 0 { pending = nil }
    return retry
  }

  /// If short rows expose unmeasured space on either side, use the measured stride to
  /// predict the next window. Limit growth per pass when a run of rows collapses to zero.
  private func extendProbeIfNeeded(from window: Range<Int>) {
    guard !window.isEmpty, window.upperBound <= count, viewport > 0 else { return }
    let offset = currentOffset - contentOrigin
    let top = index.offset(of: window.lowerBound)
    let bottom = index.offset(of: window.upperBound)
    let before = window.lowerBound > 0 ? max(0, top - offset) : 0
    let after = window.upperBound < count ? max(0, offset + viewport - bottom) : 0
    let gap = max(before, after)
    guard gap > 0, gap.isFinite else { return }
    let stride = (bottom - top) / Double(window.count)
    let limit = min(4_096, window.count) * 8
    let forecast = stride > 0 ? (gap / stride).rounded(.up) : Double(limit)
    probeBuffer = Int(min(Double(limit), forecast))
    if probeBuffer > bufferRows { recomputeMaterializedRange() }
  }
}
