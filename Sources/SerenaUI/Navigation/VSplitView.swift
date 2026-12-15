private import SerenaA11y
internal import SerenaCore
private import SerenaLayout
internal import SerenaRuntime

/// Two vertically stacked panes separated by a draggable horizontal divider.
/// The top pane starts at its ideal height or half the available height. The bottom
/// pane takes the remaining space. Bounds yield when the container is too short.
public struct VSplitView<Top: View, Bottom: View>: PrimitiveView, ViewLowerable {
  private let top: Top
  private let bottom: Bottom
  private let minimum: Float
  private let ideal: Float?
  private let maximum: Float
  private let provenance: SourceProvenance

  /// Supplies the top and bottom panes in separate builders.
  public init(
    min: Float = 40, ideal: Float? = nil, max: Float? = nil,
    fileID: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
    @ViewBuilder top: () -> Top,
    @ViewBuilder bottom: () -> Bottom
  ) {
    self.top = top()
    self.bottom = bottom()
    let floor = min.isFinite ? Swift.max(min, 0) : 40
    minimum = floor
    self.ideal = ideal.flatMap { $0.isFinite ? $0 : nil }
    maximum = max.flatMap { $0.isFinite ? Swift.max($0, floor) : nil } ?? .greatestFiniteMagnitude
    provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Supplies both panes in a single builder, in top-to-bottom order.
  public init(
    min: Float = 40, ideal: Float? = nil, max: Float? = nil,
    fileID: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
    @ViewBuilder content: () -> TupleView<Top, Bottom>
  ) {
    let panes = content().children
    self.init(
      min: min, ideal: ideal, max: max, fileID: fileID, line: line, column: column,
      top: { panes.0 }, bottom: { panes.1 }
    )
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var patch = StylePatch(role: .group, label: "Vertical Split View")
    patch.layout.direction = .column
    patch.layout.display = .flex
    patch.layout.alignItems = .stretch
    patch.layout.alignSelf = .stretch
    patch.layout.height = .percent(1)
    patch.layout.flexGrow = 1
    patch.layout.flexShrink = 1
    if let overlayPatch { patch.formMerge(with: overlayPatch) }
    let root = session.resolvePath(path, key: patch.id)
    let state = session.retainStateObject(at: root.child(3)) { SplitPaneState() }
    let viewport = session.environment.viewportSize
    let frame =
      session.previousVisualRect(for: root.nodeID)
      ?? LayoutRect(x: 0, y: 0, width: viewport.x, height: viewport.y)
    let reference = session.containerDepth == 0 ? viewport.y : nil
    let specified = patch.layout.height.resolve(against: reference)
    let height = specified ?? frame.height
    let usable = height.isFinite ? max(height - 1, 0) : 0
    let upper = min(maximum, usable - min(40, usable * 0.25))
    let lower = min(minimum, upper)
    let size = min(max(state.size ?? ideal ?? usable / 2, lower), upper)
    let prefix = patch.id ?? "vsplit"
    let first = pane(top, height: size, id: "\(prefix).top", path: root.child(0), in: &session)
    let divider = SplitDivider.lower(
      id: "\(prefix).divider", axis: .vertical, state: state, size: size, limits: lower...upper,
      path: root.child(1), provenance: provenance, in: session
    )
    let last = pane(
      bottom, height: nil, id: "\(prefix).bottom", path: root.child(2), in: &session
    )
    var node = session.makeContainerNode(
      path: root, patch: patch, provenance: provenance, children: [first, divider, last]
    )
    if specified == nil {
      node.geometryReaderReport = GeometryReaderReport(reportedRect: frame, coordinateSpaces: [])
    }
    return [node]
  }

  @AppActor
  private func pane<Content: View>(
    _ content: Content, height: Float?, id: String, path: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let children = session.withContainerDepth { current in
      current.withParentStackAxis(.vertical) {
        $0.lowerView(content, path: path.child(0), overlayPatch: nil)
      }
    }
    var patch = StylePatch(role: .group)
    patch.id = id
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.height = .points(height ?? 0)
    patch.layout.flexGrow = height == nil ? 1 : 0
    patch.layout.flexShrink = 1
    patch.visual.clipToBounds = true
    return session.makeContainerNode(
      path: path, patch: patch, provenance: provenance, children: children
    )
  }
}
