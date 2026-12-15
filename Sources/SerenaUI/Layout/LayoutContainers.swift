private import SerenaA11y
internal import SerenaCore
public import SerenaLayout
internal import SerenaRuntime

/// Transparent grouping container preserving flat lowering with zero extra layout box.
public struct Group<Content: View>: PrimitiveView, ViewLowerable {
  internal let provenance: SourceProvenance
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
  internal let provenance: SourceProvenance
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
    let resolvedRect = session.previousVisualRect(for: nodePath.nodeID) ?? fallbackRect
    var namedOrigins: [CoordinateSpace: SIMD2<Float>] = [:]
    var reportedSpaces: [(space: CoordinateSpace, nodeID: NodeID, reportedOrigin: SIMD2<Float>?)] =
      []
    for entry in session.activeCoordinateSpaces {
      if let spaceRect = session.previousVisualRect(for: entry.nodeID) {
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
    let initialLayerCount = session.preferenceLayerCount
    let built = contentBuilder(proxy)
    let children = session.withBuilderInput(.geometry(proxy)) { session in
      session.withParentStackAxis(nil) { session in
        session.withContainerDepth { session in
          session.lowerView(built, path: nodePath.child(0), overlayPatch: nil)
        }
      }
    }
    var node = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: children
    )
    let report = GeometryReaderReport(reportedRect: proxy.frame, coordinateSpaces: reportedSpaces)
    node.geometryReaderReport = report
    // A layer inside this reader can capture its proxy, even through a cached boundary.
    if session.preferenceLayerCount != initialLayerCount {
      session.preferenceGeometry[nodePath.nodeID] = report
    }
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
  internal let provenance: SourceProvenance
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
