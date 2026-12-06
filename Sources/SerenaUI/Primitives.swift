private import SerenaA11y
public import SerenaCore
public import SerenaLayout
internal import SerenaRuntime

/// General-purpose container view backed by a flex column layout node.
public struct Box<Content: View>: PrimitiveView, ViewLowerable {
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

  public init(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) where Content == EmptyView {
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = EmptyView()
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
    base.role = .generic
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let children = session.withContainerDepth { session in
      session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    }
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: children
      )
    ]
  }
}

/// Vertical flex container arranging children top-to-bottom.
public struct VStack<Content: View>: PrimitiveView, ViewLowerable {
  public let alignment: AlignItems
  public let justify: JustifyContent
  public let spacing: Float
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    alignment: AlignItems = .stretch,
    justify: JustifyContent = .start,
    spacing: Float = 0,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.alignment = alignment
    self.justify = justify
    self.spacing = spacing.isFinite ? max(spacing, 0) : 0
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
    base.layout.direction = .column
    base.layout.alignItems = alignment
    base.layout.justifyContent = justify
    base.layout.rowGap = spacing
    base.layout.columnGap = spacing
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let children = session.withContainerDepth { session in
      session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    }
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: children
      )
    ]
  }
}

/// Horizontal flex container arranging children left-to-right.
public struct HStack<Content: View>: PrimitiveView, ViewLowerable {
  public let alignment: AlignItems
  public let justify: JustifyContent
  public let spacing: Float
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    alignment: AlignItems = .center,
    justify: JustifyContent = .start,
    spacing: Float = 0,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.alignment = alignment
    self.justify = justify
    self.spacing = spacing.isFinite ? max(spacing, 0) : 0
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
    base.layout.alignItems = alignment
    base.layout.justifyContent = justify
    base.layout.rowGap = spacing
    base.layout.columnGap = spacing
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let children = session.withContainerDepth { session in
      session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    }
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: children
      )
    ]
  }
}

/// Depth-layering container painting subsequent children over the first base child.
public struct ZStack<Content: View>: PrimitiveView, ViewLowerable {
  public let alignment: AlignItems
  public let justify: JustifyContent
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    alignment: AlignItems = .center,
    justify: JustifyContent = .center,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.alignment = alignment
    self.justify = justify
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
    base.layout.direction = .column
    base.layout.alignItems = alignment
    base.layout.justifyContent = justify
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    var children = session.withContainerDepth { session in
      session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    }
    if children.count > 1 {
      for idx in 1..<children.count {
        if children[idx].descriptor.style.position != .absolute {
          children[idx].descriptor.style.position = .absolute
          let hasWidth = children[idx].descriptor.style.width != .auto
          let hasHeight = children[idx].descriptor.style.height != .auto
          children[idx].descriptor.style.insets = PositionInsets(
            top: 0,
            right: hasWidth ? nil : 0,
            bottom: hasHeight ? nil : 0,
            left: 0
          )
        }
      }
    }
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: children
      )
    ]
  }
}

/// CSS Grid container backed by `SerenaLayout`'s explicit track solver.
public struct GridView<Content: View>: PrimitiveView, ViewLowerable {
  public let columns: [GridTrack]
  public let rows: [GridTrack]
  public let rowGap: Float
  public let columnGap: Float
  public let alignment: AlignItems
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    columns: [GridTrack],
    rows: [GridTrack] = [],
    rowGap: Float = 0,
    columnGap: Float = 0,
    alignment: AlignItems = .stretch,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.columns = columns
    self.rows = rows
    self.rowGap = rowGap.isFinite ? max(rowGap, 0) : 0
    self.columnGap = columnGap.isFinite ? max(columnGap, 0) : 0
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
    base.layout.display = .grid
    base.layout.alignItems = alignment
    base.layout.rowGap = rowGap
    base.layout.columnGap = columnGap
    base.gridColumns = columns
    base.gridRows = rows
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let children = session.withContainerDepth { session in
      session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    }
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: children
      )
    ]
  }
}
