private import SerenaA11y
public import SerenaCore
public import SerenaLayout
internal import SerenaRuntime

/// Transparent grouping container preserving flat lowering with zero extra layout box.
public struct Group<Content: View>: PrimitiveView, ViewLowerable {
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let nodes = session.lowerView(
      content,
      path: path.child(tag: 0x0D, value: 1),
      overlayPatch: nil
    )
    guard let overlayPatch else {
      return nodes
    }
    guard !nodes.isEmpty else {
      return []
    }
    if nodes.count == 1 || overlayPatch.assigned.contains(.id) {
      return session.applyOverlayPatch(
        overlayPatch,
        to: nodes,
        path: path,
        fallbackProvenance: provenance
      )
    }
    return nodes.enumerated().flatMap { idx, node in
      session.applyOverlayPatch(
        overlayPatch,
        to: [node],
        path: path.child(tag: 0x0D, value: UInt64(bitPattern: Int64(idx + 2))),
        fallbackProvenance: provenance
      )
    }
  }
}

/// Snapshot of the geometry and named coordinate spaces observed by one `GeometryReader` pass.
internal final class GeometryReaderReport {
  let reportedRect: LayoutRect
  let coordinateSpaces: [(space: CoordinateSpace, nodeID: NodeID, reportedOrigin: SIMD2<Float>?)]
  let checkedAxes: Axis.Set?

  init(
    reportedRect: LayoutRect,
    coordinateSpaces: [(space: CoordinateSpace, nodeID: NodeID, reportedOrigin: SIMD2<Float>?)],
    checkedAxes: Axis.Set? = nil
  ) {
    self.reportedRect = reportedRect
    self.coordinateSpaces = coordinateSpaces
    self.checkedAxes = checkedAxes
  }
}

/// Container that supplies its committed geometry via `GeometryProxy`, falling back to the host
/// viewport on frame 0 and scheduling a follow-up commit whenever measured bounds or ancestor
/// coordinate spaces change.
public struct GeometryReader<Content: View>: PrimitiveView, ViewLowerable {
  public let provenance: SourceProvenance
  internal let contentBuilder: @AppActor (GeometryProxy) -> Content

  public init(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor (GeometryProxy) -> Content
  ) {
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.contentBuilder = content
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.flexGrow = 1
    base.layout.alignSelf = .stretch
    if session.containerDepth == 0 {
      base.layout.width = .percent(1.0)
      base.layout.height = .percent(1.0)
    }
    base.role = .generic

    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let fallbackRect = LayoutRect(
      x: 0,
      y: 0,
      width: session.environment.viewportSize.x,
      height: session.environment.viewportSize.y
    )
    let resolvedRect = session.previousLayoutRect(for: nodePath.nodeID) ?? fallbackRect
    var namedOrigins: [CoordinateSpace: SIMD2<Float>] = [:]
    var reportedSpaces: [(space: CoordinateSpace, nodeID: NodeID, reportedOrigin: SIMD2<Float>?)] =
      []
    for entry in session.activeCoordinateSpaces {
      if let spaceRect = session.previousLayoutRect(for: entry.nodeID) {
        let origin = SIMD2<Float>(
          spaceRect.x.isFinite ? spaceRect.x : 0,
          spaceRect.y.isFinite ? spaceRect.y : 0
        )
        namedOrigins[entry.space] = origin
        reportedSpaces.append((entry.space, entry.nodeID, origin))
      } else {
        reportedSpaces.append((entry.space, entry.nodeID, nil))
      }
    }

    let proxy = GeometryProxy(
      frame: resolvedRect,
      safeAreaInsets: session.environment.safeAreaInsets,
      namedOrigins: namedOrigins
    )
    let built = contentBuilder(proxy)
    let children = session.withParentStackAxis(nil) { session in
      session.withContainerDepth { session in
        session.lowerView(built, path: nodePath.child(0), overlayPatch: nil)
      }
    }
    var node = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: children
    )
    node.geometryReaderReport = GeometryReaderReport(
      reportedRect: proxy.frame,
      coordinateSpaces: reportedSpaces
    )
    return [node]
  }
}

internal struct GeometryChangeObserver {
  let coordinateSpaces: [(space: CoordinateSpace, nodeID: NodeID)]
  let safeAreaInsets: EdgeInsets
  let evaluate:
    @AppActor (GeometryProxy, (any Sendable)?) -> (
      nextValue: any Sendable,
      fire: (@AppActor () -> Void)?
    )
}

/// Modifier view observing derived `GeometryProxy` values and firing only when the derived value
/// changes.
package struct GeometryChangeModifierView<
  Content: View,
  Value: Equatable & Sendable
>: PrimitiveView, ViewLowerable {
  package let provenance: SourceProvenance
  package let content: Content
  internal let transform: @AppActor (GeometryProxy) -> Value
  internal let action: @AppActor (Value, Value) -> Void

  package init(
    transform: @escaping @AppActor (GeometryProxy) -> Value,
    action: @escaping @AppActor (Value, Value) -> Void,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.transform = transform
    self.action = action
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let spacesSnapshot = session.activeCoordinateSpaces
    let safeArea = session.environment.safeAreaInsets
    let nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    let transformFn = transform
    let actionFn = action
    let observer = GeometryChangeObserver(
      coordinateSpaces: spacesSnapshot,
      safeAreaInsets: safeArea
    ) { proxy, previousBox in
      let next = transformFn(proxy)
      if let previous = previousBox as? Value {
        guard previous != next else {
          return (next, nil)
        }
        return (next, { actionFn(previous, next) })
      }
      return (next, { actionFn(next, next) })
    }

    if nodes.count == 1 {
      var target = nodes[0]
      target.geometryChangeObservers.append(observer)
      return [target]
    }
    var container = session.makeContainerNode(
      path: path,
      patch: StylePatch(),
      provenance: provenance,
      children: nodes
    )
    container.geometryChangeObservers.append(observer)
    return [container]
  }
}

extension SerenaAppHost {
  private static var maxGeometryReaderRetries: Int { 4 }

  internal func reconcileGeometryAfterCommit(liveNodeIDs: Set<NodeID>) {
    // 1. Prune GeometryReader retry counters and schedule bounded convergence retries.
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

    // 2. Prune cached `.onGeometryChange` values for unmounted or detached observer nodes.
    let activeObserverNodeIDs = Set(orderedGeometryObservers.map(\.nodeID))
    let staleKeys = geometryChangeValuesByNodeID.keys.filter {
      !activeObserverNodeIDs.contains($0)
    }
    for key in staleKeys {
      geometryChangeValuesByNodeID.removeValue(forKey: key)
    }

    // 3. Evaluate `.onGeometryChange` observers with live `GeometryProxy` and deduplicate.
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
