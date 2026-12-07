private import SerenaA11y
public import SerenaCore
public import SerenaLayout
internal import SerenaRuntime

/// Two-dimensional alignment grid for `.background(alignment:)` and `.overlay(alignment:)`.
@frozen
public enum StackAlignment: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case topLeading = 0
  case top = 1
  case topTrailing = 2
  case leading = 3
  case center = 4
  case trailing = 5
  case bottomLeading = 6
  case bottom = 7
  case bottomTrailing = 8

  /// Horizontal flex alignment corresponding to this `StackAlignment`.
  @inlinable
  public var horizontal: AlignItems {
    switch self {
    case .topLeading, .leading, .bottomLeading:
      .start
    case .top, .center, .bottom:
      .center
    case .topTrailing, .trailing, .bottomTrailing:
      .end
    }
  }

  /// Vertical flex alignment corresponding to this `StackAlignment`.
  @inlinable
  public var vertical: JustifyContent {
    switch self {
    case .topLeading, .top, .topTrailing:
      .start
    case .leading, .center, .trailing:
      .center
    case .bottomLeading, .bottom, .bottomTrailing:
      .end
    }
  }
}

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

/// Resolved layout geometry passed into `GeometryReader` content builders.
@frozen
public struct GeometryProxy: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let size: SIMD2<Float>
  public let frame: LayoutRect

  @inlinable
  public init(frame: LayoutRect) {
    let safeX = frame.x.isFinite ? frame.x : 0
    let safeY = frame.y.isFinite ? frame.y : 0
    let safeW = frame.width.isFinite ? max(frame.width, 0) : 0
    let safeH = frame.height.isFinite ? max(frame.height, 0) : 0
    self.frame = LayoutRect(x: safeX, y: safeY, width: safeW, height: safeH)
    self.size = SIMD2(safeW, safeH)
  }

  @inlinable
  public init(size: SIMD2<Float>, frame: LayoutRect? = nil) {
    let safeW = size.x.isFinite ? max(size.x, 0) : 0
    let safeH = size.y.isFinite ? max(size.y, 0) : 0
    self.size = SIMD2(safeW, safeH)
    if let frame {
      self.frame = LayoutRect(
        x: frame.x.isFinite ? frame.x : 0,
        y: frame.y.isFinite ? frame.y : 0,
        width: frame.width.isFinite ? max(frame.width, 0) : safeW,
        height: frame.height.isFinite ? max(frame.height, 0) : safeH
      )
    } else {
      self.frame = LayoutRect(x: 0, y: 0, width: safeW, height: safeH)
    }
  }
}

/// Container that supplies its committed `LayoutRect` via `GeometryProxy`, falling back to the
/// host viewport on frame 0 and scheduling a follow-up commit whenever its measured rect changes.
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
    let proxy = GeometryProxy(frame: resolvedRect)
    let built = contentBuilder(proxy)
    let children = session.withContainerDepth { session in
      session.lowerView(built, path: nodePath.child(0), overlayPatch: nil)
    }
    var node = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: children
    )
    node.geometryReaderReportedRect = proxy.frame
    return [node]
  }
}

internal struct GeometryChangeObserver {
  let evaluate:
    @AppActor (LayoutRect, (any Sendable)?) -> (
      nextValue: any Sendable,
      fire: (@AppActor () -> Void)?
    )
}

/// Modifier view observing derived geometry values and firing only when the derived value changes.
package struct GeometryChangeModifierView<
  Content: View,
  Value: Equatable & Sendable
>: PrimitiveView, ViewLowerable {
  package let provenance: SourceProvenance
  package let content: Content
  internal let transform: @AppActor (LayoutRect) -> Value
  internal let action: @AppActor (Value, Value) -> Void

  package init(
    transform: @escaping @AppActor (LayoutRect) -> Value,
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
    let nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    let transformFn = transform
    let actionFn = action
    let observer = GeometryChangeObserver { rect, previousBox in
      let next = transformFn(rect)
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
    for (nodeID, reportedRect) in geometryReaderReportsByNodeID {
      let actualRect = GeometryProxy(frame: session.lastLayoutRect(for: nodeID) ?? .zero).frame
      if Self.rectsApproximatelyEqual(actualRect, reportedRect) {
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

    // 3. Evaluate `.onGeometryChange` observers and fire deduplicated callbacks.
    var callbacksToFire: [@AppActor () -> Void] = []
    for entry in orderedGeometryObservers {
      let nodeID = entry.nodeID
      let actualRect = session.lastLayoutRect(for: nodeID) ?? .zero
      let previousValues = geometryChangeValuesByNodeID[nodeID] ?? []
      var nextValues: [any Sendable] = []
      nextValues.reserveCapacity(entry.observers.count)
      for (idx, observer) in entry.observers.enumerated() {
        let prev: (any Sendable)? = idx < previousValues.count ? previousValues[idx] : nil
        let result = observer.evaluate(actualRect, prev)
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

  private static func rectsApproximatelyEqual(_ lhs: LayoutRect, _ rhs: LayoutRect) -> Bool {
    let epsilon: Float = 1e-3
    return abs(lhs.x - rhs.x) <= epsilon
      && abs(lhs.y - rhs.y) <= epsilon
      && abs(lhs.width - rhs.width) <= epsilon
      && abs(lhs.height - rhs.height) <= epsilon
  }
}
