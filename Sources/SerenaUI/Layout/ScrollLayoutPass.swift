import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRuntime

/// Associates an inset's layout node with its scroll viewport. Keep the measured extent on
/// the host so a cached subtree can participate in the next proposal without another build.
internal struct ScrollInsetOverlay {
  let scrollID: NodeID
  let insetID: NodeID
  let vertical: Bool
  let extent: Float
}

/// Stop cycling layouts without capping the number of previously unknown rows that can
/// enter the viewport while opening a list with a high estimate.
internal struct ScrollLayoutProgress {
  private var stalled = 0
  private var attempts = 0
  private var coverage: [NodeID: Int] = [:]
  var canMeasure: Bool { stalled < 4 && attempts < 32 }

  mutating func begin() {
    attempts += 1
    stalled += 1
  }
  mutating func record(_ id: NodeID, count: Int) {
    if let previous = coverage[id], count > previous { stalled = 0 }
    if count > coverage[id, default: 0] {
      coverage[id] = count
    }
  }
}

extension ScrollHostBucket {
  internal func pruneLayouts(keeping live: Set<NodeID>) {
    for id in insetOverlays.keys where !live.contains(id) {
      insetOverlays.removeValue(forKey: id)
    }
    // Provisional rows do not appear, so they have no disappearance callback.
    for id in scrollRegistrations.keys where !live.contains(id) {
      ScrollRuntimeCoordinator.unregister(in: self, id: id)
      for proxy in proxyRegistries.values { proxy.unregisterResolver(key: id) }
    }
    for id in retainedControllers.keys where !live.contains(id) {
      retainedControllers.removeValue(forKey: id)
      autoMeasureLists.removeValue(forKey: id)
      virtualListIdentities.removeValue(forKey: id)
      selectionCursors.removeValue(forKey: id)
    }
  }
}

extension SerenaAppHost {
  /// Measure the bounded window of materialized rows against the actual parent proposal.
  /// Requests another lowering only for a viewport, measured row or inset that changed.
  internal func resolveScrollLayout(
    in root: LoweredNode, progress: inout ScrollLayoutProgress
  ) -> Bool {
    let bucket = subtreeCache.scrollHost
    guard !bucket.autoMeasureLists.isEmpty || !bucket.insetOverlays.isEmpty else { return false }
    progress.begin()
    let descriptor = root.materializeDescriptor()
    session.measureScrollLayout(root: descriptor, viewport: environment.viewportSize)
    var needsLayout = false
    var pendingInsets: Set<NodeID> = []
    var stack = [descriptor]
    while let node = stack.popLast() {
      if let overlay = bucket.insetOverlays[node.id],
        let rect = session.lastLayoutRect(for: overlay.insetID),
        (overlay.vertical ? rect.height : rect.width) != overlay.extent
      {
        pendingInsets.insert(overlay.scrollID)
        subtreeCache.markSubtreesContainingForGeometryRetry(node.id)
        needsLayout = true
      }
      if !pendingInsets.contains(node.id), let list = bucket.autoMeasureLists[node.id],
        let rect = session.lastLayoutRect(for: node.id),
        list.controller.resolveLayout(
          viewport: Double(rect.height), width: Double(rect.width),
          insets: node.scrollContentInsets, rows: list.rows,
          rectFor: { session.lastLayoutRect(for: $0) }
        )
      {
        progress.record(node.id, count: list.controller.measuredRowCount)
        subtreeCache.markSubtreesContainingForGeometryRetry(node.id)
        needsLayout = true
      }
      stack.append(contentsOf: node.children)
    }
    return needsLayout
  }
}

extension SafeAreaInsetView {
  @AppActor
  internal func overlayScrollView(
    in main: inout LoweredNode, insetID: NodeID, wrapper: NodeID, session: LoweringSession
  ) -> Bool {
    let bucket = session.scrollHost
    let vertical: Bool
    switch placement {
    case .vertical: vertical = true
    case .horizontal: vertical = false
    }
    let rect = session.previousLayoutRect(for: insetID) ?? .zero
    let extent = vertical ? rect.height : rect.width
    let amount = extent > 0 ? extent + (spacing ?? 0) : 0
    let id = main.descriptor.id
    let axis = main.descriptor.scrollAxisLock
    let scrollsAlongInset = vertical ? axis != .horizontal : axis != .vertical
    let target =
      main.descriptor.scrollEnabled && scrollsAlongInset
      ? id : bucket.insetOverlays[id]?.scrollID
    guard let target, applyInset(amount, to: &main, target: target) else {
      if session.isCommit { bucket.insetOverlays.removeValue(forKey: wrapper) }
      return false
    }
    if session.isCommit {
      bucket.insetOverlays[wrapper] = ScrollInsetOverlay(
        scrollID: target, insetID: insetID, vertical: vertical, extent: extent
      )
    }
    return true
  }

  private func applyInset(_ amount: Float, to node: inout LoweredNode, target: NodeID) -> Bool {
    if node.descriptor.id != target {
      guard !node.children.isEmpty else { return false }
      return applyInset(amount, to: &node.children[0], target: target)
    }
    guard node.descriptor.scrollEnabled else { return false }
    var insets = node.descriptor.scrollContentInsets
    switch placement {
    case .vertical(.top, _): insets.top += amount
    case .vertical(.bottom, _): insets.bottom += amount
    case .horizontal(.leading, _): insets.leading += amount
    case .horizontal(.trailing, _): insets.trailing += amount
    }
    node.descriptor.scrollContentInsets = insets
    return true
  }
}
