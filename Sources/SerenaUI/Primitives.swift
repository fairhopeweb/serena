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
    let previousAxis = session.parentStackAxis
    let previousEnclosing = session.enclosingStackAxis
    session.parentStackAxis = nil
    session.enclosingStackAxis = nil
    session.containerDepth += 1
    let children = session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    session.containerDepth -= 1
    session.parentStackAxis = previousAxis
    session.enclosingStackAxis = previousEnclosing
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
  public let alignment: HorizontalAlignment
  public let spacing: Float?
  public let justify: JustifyContent?
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    alignment: HorizontalAlignment = .center,
    spacing: Float? = nil,
    justify: JustifyContent? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.alignment = alignment
    self.spacing = spacing.flatMap { $0.isFinite ? max($0, 0) : nil }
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
    let resolvedSpacing = spacing ?? 0
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.alignItems = alignment.alignItems
    base.layout.justifyContent = justify ?? .start
    base.layout.rowGap = resolvedSpacing
    base.layout.columnGap = resolvedSpacing
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let isRoot = session.containerDepth == 0
    let previousAxis = session.parentStackAxis
    let previousEnclosing = session.enclosingStackAxis
    session.parentStackAxis = .vertical
    session.enclosingStackAxis = .vertical
    session.containerDepth += 1
    let children = session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    session.containerDepth -= 1
    session.parentStackAxis = previousAxis
    session.enclosingStackAxis = previousEnclosing
    let hasMatchingGuide = children.contains {
      $0.alignmentGuides?.hasHorizontal(alignment) == true
    }
    if hasMatchingGuide {
      var customPatch = merged
      customPatch.layout.display = .custom
      let solver = StackCustomSolvers.makeGuidedVStackSolver(
        alignment: alignment,
        spacing: resolvedSpacing,
        childGuides: children.map(\.alignmentGuides),
        isRoot: isRoot,
        hasDefiniteH: customPatch.layout.height != .auto
      )
      return [
        session.makeContainerNode(
          path: nodePath,
          patch: customPatch,
          customLayout: solver,
          provenance: provenance,
          children: children
        )
      ]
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
  public let alignment: VerticalAlignment
  public let spacing: Float?
  public let justify: JustifyContent?
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    alignment: VerticalAlignment = .center,
    spacing: Float? = nil,
    justify: JustifyContent? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.alignment = alignment
    self.spacing = spacing.flatMap { $0.isFinite ? max($0, 0) : nil }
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
    let resolvedSpacing = spacing ?? 0
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .row
    base.layout.alignItems = alignment.alignItems
    base.layout.justifyContent = justify ?? .start
    base.layout.rowGap = resolvedSpacing
    base.layout.columnGap = resolvedSpacing
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let isRoot = session.containerDepth == 0
    let previousAxis = session.parentStackAxis
    let previousEnclosing = session.enclosingStackAxis
    session.parentStackAxis = .horizontal
    session.enclosingStackAxis = .horizontal
    session.containerDepth += 1
    let children = session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    session.containerDepth -= 1
    session.parentStackAxis = previousAxis
    session.enclosingStackAxis = previousEnclosing
    let hasMatchingGuide = children.contains { $0.alignmentGuides?.hasVertical(alignment) == true }
    if hasMatchingGuide {
      var customPatch = merged
      customPatch.layout.display = .custom
      let solver = StackCustomSolvers.makeGuidedHStackSolver(
        alignment: alignment,
        spacing: resolvedSpacing,
        childGuides: children.map(\.alignmentGuides),
        isRoot: isRoot,
        hasDefiniteH: customPatch.layout.height != .auto
      )
      return [
        session.makeContainerNode(
          path: nodePath,
          patch: customPatch,
          customLayout: solver,
          provenance: provenance,
          children: children
        )
      ]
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

/// Depth-layering container sizing itself to the bounding union of all children and aligning every
/// child in 2D (including baselines, `.alignmentGuide`, and RTL) on Frame 0.
public struct ZStack<Content: View>: PrimitiveView, ViewLowerable {
  public let alignment: Alignment
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    alignment: Alignment = .center,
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
    base.layout.display = .custom
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let isRoot = session.containerDepth == 0
    let previousAxis = session.parentStackAxis
    let previousEnclosing = session.enclosingStackAxis
    session.parentStackAxis = nil
    session.enclosingStackAxis = nil
    session.containerDepth += 1
    let children = session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    session.containerDepth -= 1
    session.parentStackAxis = previousAxis
    session.enclosingStackAxis = previousEnclosing

    let solver = StackCustomSolvers.makeZStackSolver(
      alignment: alignment,
      childGuides: children.map(\.alignmentGuides),
      isRoot: isRoot,
      hasDefiniteH: merged.layout.height != .auto,
      containerStyle: merged.layout
    )
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        customLayout: solver,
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
    let previousAxis = session.parentStackAxis
    let previousEnclosing = session.enclosingStackAxis
    session.parentStackAxis = nil
    session.enclosingStackAxis = nil
    session.containerDepth += 1
    let children = session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    session.containerDepth -= 1
    session.parentStackAxis = previousAxis
    session.enclosingStackAxis = previousEnclosing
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
