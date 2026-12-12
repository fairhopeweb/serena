internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

/// `@AppActor` collaborator owning preference reduction snapshots, deduplicated `.onGeometryChange`
/// callbacks, `GeometryReader` convergence retries, and auto-measured virtual list row heights.
@AppActor
internal final class GeometryPreferenceStore {
  private static let maxGeometryReaderRetries = 4

  internal var geometryReaderReportsByNodeID: [NodeID: GeometryReaderReport] = [:]
  internal var geometryReaderRetriesByNodeID: [NodeID: Int] = [:]
  internal var autoMeasureRetriesByNodeID: [NodeID: Int] = [:]
  internal var autoMeasureLastOffsetByNodeID: [NodeID: Double] = [:]
  internal var lastExternalInvalidationEpoch: UInt64 = 0
  internal var orderedGeometryObservers: [(nodeID: NodeID, observers: [GeometryChangeObserver])] =
    []
  internal var geometryChangeValuesByNodeID: [NodeID: [any Sendable]] = [:]
  internal var preferenceValuesByKey: [PreferenceObserverKey: AnyPreferenceValue] = [:]

  internal func resetForCommit() {
    geometryReaderReportsByNodeID.removeAll(keepingCapacity: true)
    orderedGeometryObservers.removeAll(keepingCapacity: true)
  }

  internal func resetExternalRetriesIfNeeded(externalEpoch: UInt64) {
    guard externalEpoch != lastExternalInvalidationEpoch else { return }
    geometryReaderRetriesByNodeID.removeAll(keepingCapacity: true)
    autoMeasureRetriesByNodeID.removeAll(keepingCapacity: true)
    lastExternalInvalidationEpoch = externalEpoch
  }

  internal func reconcileGeometry(
    liveNodeIDs: Set<NodeID>,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) {
    reconcileGeometryReaders(
      liveNodeIDs: liveNodeIDs,
      session: session,
      subtreeCache: subtreeCache
    )
    reconcileGeometryChangeObservers(session: session)
  }

  internal func reconcilePreferences(from result: LoweredRootResult) {
    let observers = result.preferenceObservers
    let visitedKeys = result.visitedPreferenceKeys
    if !preferenceValuesByKey.isEmpty {
      preferenceValuesByKey = preferenceValuesByKey.filter { visitedKeys.contains($0.key) }
    }
    guard !observers.isEmpty else { return }
    var callbacks: [@UIActor () -> Void] = []
    for observer in observers {
      if let previous = preferenceValuesByKey[observer.key],
        previous.matches(observer.value)
      {
        continue
      }
      preferenceValuesByKey[observer.key] = observer.value
      callbacks.append(observer.fire)
    }
    for callback in callbacks {
      callback()
    }
  }

  internal func reconcileAutoMeasuredListRows(
    liveNodeIDs: Set<NodeID>,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) {
    let bucket = subtreeCache.scrollHost
    if !autoMeasureRetriesByNodeID.isEmpty {
      for staleID in autoMeasureRetriesByNodeID.keys
      where !liveNodeIDs.contains(staleID) || bucket.autoMeasureLists[staleID] == nil {
        autoMeasureRetriesByNodeID.removeValue(forKey: staleID)
        autoMeasureLastOffsetByNodeID.removeValue(forKey: staleID)
      }
    }
    guard !bucket.autoMeasureLists.isEmpty else { return }
    for listID in Array(bucket.autoMeasureLists.keys) {
      guard liveNodeIDs.contains(listID), let entry = bucket.autoMeasureLists[listID] else {
        bucket.autoMeasureLists.removeValue(forKey: listID)
        autoMeasureRetriesByNodeID.removeValue(forKey: listID)
        autoMeasureLastOffsetByNodeID.removeValue(forKey: listID)
        continue
      }
      let currentOffset = entry.controller.scrollOffset
      if let prevOffset = autoMeasureLastOffsetByNodeID[listID],
        abs(currentOffset - prevOffset) > 0.5
      {
        autoMeasureRetriesByNodeID[listID] = 0
      }
      autoMeasureLastOffsetByNodeID[listID] = currentOffset

      let retries = autoMeasureRetriesByNodeID[listID] ?? 0
      guard retries < 3 else { continue }

      var anyChanged = false
      for item in entry.rows {
        guard let rect = session.lastLayoutRect(for: item.nodeID),
          rect.height.isFinite, rect.height > 0
        else { continue }
        let measuredH = Double(rect.height)
        let currentH = entry.controller.index.height(at: item.index)
        if abs(measuredH - currentH) > 0.5 {
          let delta = entry.controller.reportMeasuredHeight(at: item.index, height: measuredH)
          if abs(delta) > 0.5 { anyChanged = true }
        }
      }
      if anyChanged {
        let nextRetries = retries + 1
        autoMeasureRetriesByNodeID[listID] = nextRetries
        if nextRetries < 3 {
          subtreeCache.markSubtreesContainingForGeometryRetry(listID)
        }
      } else {
        autoMeasureRetriesByNodeID[listID] = 0
      }
    }
  }

  private func reconcileGeometryReaders(
    liveNodeIDs: Set<NodeID>,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) {
    let staleRetries = geometryReaderRetriesByNodeID.keys.filter {
      !liveNodeIDs.contains($0) || geometryReaderReportsByNodeID[$0] == nil
    }
    for key in staleRetries {
      geometryReaderRetriesByNodeID.removeValue(forKey: key)
    }
    for (nodeID, report) in geometryReaderReportsByNodeID {
      let actualRect = GeometryProxy(frame: session.lastLayoutRect(for: nodeID) ?? .zero).frame
      var matches = Self.matchesReport(actualRect, report)
      if matches {
        for entry in report.coordinateSpaces {
          let actualSpace = session.lastLayoutRect(for: entry.nodeID)
          let actualOrigin = actualSpace.map {
            SIMD2<Float>($0.x.isFinite ? $0.x : 0, $0.y.isFinite ? $0.y : 0)
          }
          if !Self.optionalPointsApproximatelyEqual(actualOrigin, entry.reportedOrigin) {
            matches = false
            break
          }
        }
      }
      if matches {
        geometryReaderRetriesByNodeID[nodeID] = 0
      } else {
        let retries = geometryReaderRetriesByNodeID[nodeID, default: 0]
        if retries < Self.maxGeometryReaderRetries {
          geometryReaderRetriesByNodeID[nodeID] = retries + 1
          subtreeCache.markSubtreesContainingForGeometryRetry(nodeID)
        }
      }
    }
  }

  private func reconcileGeometryChangeObservers(session: AppSession) {
    let activeObserverNodeIDs = Set(orderedGeometryObservers.map(\.nodeID))
    let staleKeys = geometryChangeValuesByNodeID.keys.filter {
      !activeObserverNodeIDs.contains($0)
    }
    for key in staleKeys {
      geometryChangeValuesByNodeID.removeValue(forKey: key)
    }

    var callbacksToFire: [@AppActor () -> Void] = []
    for entry in orderedGeometryObservers {
      let nodeID = entry.nodeID
      let actualRect = session.lastLayoutRect(for: nodeID) ?? .zero
      let previousValues = geometryChangeValuesByNodeID[nodeID] ?? []
      var nextValues: [any Sendable] = []
      nextValues.reserveCapacity(entry.observers.count)
      for (idx, observer) in entry.observers.enumerated() {
        var namedOrigins: [CoordinateSpace: SIMD2<Float>] = [:]
        for spaceEntry in observer.coordinateSpaces {
          if let rect = session.lastLayoutRect(for: spaceEntry.nodeID) {
            namedOrigins[spaceEntry.space] = SIMD2(
              rect.x.isFinite ? rect.x : 0,
              rect.y.isFinite ? rect.y : 0
            )
          }
        }
        let proxy = GeometryProxy(
          frame: actualRect,
          safeAreaInsets: observer.safeAreaInsets,
          namedOrigins: namedOrigins
        )
        let prev: (any Sendable)? = idx < previousValues.count ? previousValues[idx] : nil
        let result = observer.evaluate(proxy, prev)
        nextValues.append(result.nextValue)
        if let fire = result.fire {
          callbacksToFire.append(fire)
        }
      }
      geometryChangeValuesByNodeID[nodeID] = nextValues
    }
    for callback in callbacksToFire {
      callback()
    }
  }

  private static func matchesReport(_ actual: LayoutRect, _ report: GeometryReaderReport) -> Bool {
    let rhs = report.reportedRect
    let epsilon: Float = 1e-3
    if let checkedAxes = report.checkedAxes {
      let wOK = !checkedAxes.contains(.horizontal) || abs(actual.width - rhs.width) <= epsilon
      let hOK = !checkedAxes.contains(.vertical) || abs(actual.height - rhs.height) <= epsilon
      return wOK && hOK
    }
    return abs(actual.x - rhs.x) <= epsilon
      && abs(actual.y - rhs.y) <= epsilon
      && abs(actual.width - rhs.width) <= epsilon
      && abs(actual.height - rhs.height) <= epsilon
  }

  private static func optionalPointsApproximatelyEqual(
    _ lhs: SIMD2<Float>?,
    _ rhs: SIMD2<Float>?
  ) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil):
      return true
    case (let a?, let b?):
      let epsilon: Float = 1e-3
      return abs(a.x - b.x) <= epsilon && abs(a.y - b.y) <= epsilon
    default:
      return false
    }
  }
}
