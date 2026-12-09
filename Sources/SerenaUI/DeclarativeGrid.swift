private import SerenaA11y
public import SerenaCore
private import SerenaLayout
internal import SerenaRuntime

// MARK: - Grid Cell Metadata & Modifiers

internal struct GridCellMetadata: Equatable {
  var columnSpan: Int?
  var columnAlignment: HorizontalAlignment?
  var unsizedAxes: Axis.Set = []

  func merged(with inner: Self) -> Self {
    Self(
      columnSpan: columnSpan ?? inner.columnSpan,
      columnAlignment: columnAlignment ?? inner.columnAlignment,
      unsizedAxes: unsizedAxes.union(inner.unsizedAxes)
    )
  }
}

internal struct CollectedGridRow {
  let alignment: VerticalAlignment?
  let backgroundColor: Color?
  let path: StructuralPath
  let provenance: SourceProvenance
}

/// Modifier view attaching declarative `Grid` cell metadata (`.gridCellColumns`,
/// `.gridColumnAlignment`, `.gridCellUnsizedAxes`) to its lowered cell node(s).
package struct GridCellModifierView<Content: View>: PrimitiveView, ViewLowerable {
  package let content: Content
  internal let metadata: GridCellMetadata

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    for idx in nodes.indices {
      if let existing = nodes[idx].gridCell {
        nodes[idx].gridCell = metadata.merged(with: existing)
      } else {
        nodes[idx].gridCell = metadata
      }
    }
    return nodes
  }
}

extension View {
  /// Spans this cell across `min(max(1, count), 1024)` columns inside an enclosing `GridRow`.
  public func gridCellColumns(_ count: Int) -> some View {
    GridCellModifierView(
      content: self,
      metadata: GridCellMetadata(columnSpan: min(max(1, count), 1_024))
    )
  }

  /// Sets the preferred horizontal alignment for every row in this cell's `Grid` column.
  public func gridColumnAlignment(_ guide: HorizontalAlignment) -> some View {
    GridCellModifierView(
      content: self,
      metadata: GridCellMetadata(columnAlignment: guide)
    )
  }

  /// Prevents this cell from expanding its enclosing `Grid` column or row intrinsic size along
  /// the specified `axes`.
  public func gridCellUnsizedAxes(_ axes: Axis.Set) -> some View {
    GridCellModifierView(
      content: self,
      metadata: GridCellMetadata(unsizedAxes: axes)
    )
  }
}

// MARK: - GridRow

/// Horizontal row of cells inside a declarative `Grid`, with an optional per-row vertical
/// alignment override.
public struct GridRow<Content: View>: PrimitiveView, ViewLowerable {
  public let alignment: VerticalAlignment?
  public let content: Content
  public let provenance: SourceProvenance

  public init(
    alignment: VerticalAlignment? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.alignment = alignment
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .row
    base.layout.alignItems = (alignment ?? .center).alignItems
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let cells = session.withParentStackAxis(nil) { session in
      session.withContainerDepth { session in
        session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
      }
    }
    var node = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: cells
    )
    node.gridRow = CollectedGridRow(
      alignment: alignment,
      backgroundColor: merged.assigned.contains(.background) ? merged.visual.background : nil,
      path: nodePath,
      provenance: provenance
    )
    return [node]
  }
}

// MARK: - Grid

/// Two-dimensional declarative grid aligning columns uniformly across all `GridRow` children and
/// automatically spanning non-`GridRow` children (such as `Divider`) across the full grid width.
public struct Grid<Content: View>: PrimitiveView, ViewLowerable {
  public let alignment: Alignment
  public let horizontalSpacing: Float?
  public let verticalSpacing: Float?
  public let content: Content
  public let provenance: SourceProvenance

  public init(
    alignment: Alignment = .center,
    horizontalSpacing: Float? = nil,
    verticalSpacing: Float? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.alignment = alignment
    self.horizontalSpacing = horizontalSpacing.flatMap { $0.isFinite ? max($0, 0) : nil }
    self.verticalSpacing = verticalSpacing.flatMap { $0.isFinite ? max($0, 0) : nil }
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let hSpacing = horizontalSpacing ?? 8
    let vSpacing = verticalSpacing ?? 8
    var base = StylePatch()
    base.layout.display = .grid
    base.layout.alignItems = .stretch
    base.layout.columnGap = hSpacing
    base.layout.rowGap = vSpacing
    base.role = .group
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)

    let rawEntries = session.withParentStackAxis(.vertical) { session in
      session.withContainerDepth { session in
        session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
      }
    }
    guard !rawEntries.isEmpty else {
      return [
        session.makeContainerNode(
          path: nodePath,
          patch: merged,
          provenance: provenance,
          children: []
        )
      ]
    }

    let solved = GridLayoutBuilder.build(
      rawEntries: rawEntries,
      alignment: alignment,
      hSpacing: hSpacing,
      vSpacing: vSpacing,
      containerStyle: merged.layout,
      nodePath: nodePath,
      provenance: provenance,
      session: session
    )
    merged.gridColumns = solved.columns
    merged.gridRows = solved.rows
    merged.assigned.formUnion([.display, .alignItems, .columnGap, .rowGap, .gridTemplate])
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: solved.gridItems
      )
    ]
  }
}
