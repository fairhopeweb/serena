private import SerenaA11y
internal import SerenaCore
private import SerenaLayout
internal import SerenaRuntime

/// Column visibility policy for `NavigationSplitView`.
@frozen
public enum NavigationSplitViewVisibility:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case automatic = 0
  case all = 1
  case doubleColumn = 2
  case detailOnly = 3
}

/// Adaptive 2-column or 3-column master-detail split view with collapsible sidebar state,
/// `.navigationSplitViewColumnWidth(min:ideal:max:)` point constraints, and draggable dividers.
public struct NavigationSplitView<Sidebar: View, Content: View, Detail: View>:
  PrimitiveView, ViewLowerable
{
  private static var defaultSidebarMin: Float { 160 }
  private static var defaultSidebarMax: Float { 420 }
  private static var defaultContentMin: Float { 200 }
  private static var defaultContentMax: Float { 560 }

  public let columnVisibility: Binding<NavigationSplitViewVisibility>?
  public let sidebarWidth: Float
  public let contentWidth: Float
  public let showsHeaderBar: Bool
  internal let sidebar: Sidebar
  internal let content: Content
  internal let detail: Detail
  internal let provenance: SourceProvenance
  internal let isThreeColumn: Bool

  /// Creates a 2-column split view pairing a collapsible `sidebar` with a primary `detail` pane.
  public init(
    columnVisibility: Binding<NavigationSplitViewVisibility>? = nil,
    sidebarWidth: Float = 240,
    showsHeaderBar: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder sidebar: () -> Sidebar,
    @ViewBuilder detail: () -> Detail
  ) where Content == EmptyView {
    self.columnVisibility = columnVisibility
    self.sidebarWidth = sidebarWidth.isFinite ? max(sidebarWidth, 120) : 240
    self.contentWidth = 0
    self.showsHeaderBar = showsHeaderBar
    self.sidebar = sidebar()
    self.content = EmptyView()
    self.detail = detail()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.isThreeColumn = false
  }

  /// Creates a 3-column split view pairing `sidebar`, middle `content`, and trailing `detail`.
  public init(
    columnVisibility: Binding<NavigationSplitViewVisibility>? = nil,
    sidebarWidth: Float = 220,
    contentWidth: Float = 260,
    showsHeaderBar: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder sidebar: () -> Sidebar,
    @ViewBuilder content: () -> Content,
    @ViewBuilder detail: () -> Detail
  ) {
    self.columnVisibility = columnVisibility
    self.sidebarWidth = sidebarWidth.isFinite ? max(sidebarWidth, 120) : 220
    self.contentWidth = contentWidth.isFinite ? max(contentWidth, 140) : 260
    self.showsHeaderBar = showsHeaderBar
    self.sidebar = sidebar()
    self.content = content()
    self.detail = detail()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.isThreeColumn = true
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let viewportWidth = session.environment.viewportSize.x
    let splitStyle = session.environment.navigationSplitViewStyle
    let layoutDirection = session.environment.layoutDirection
    let nodePath = session.resolvePath(path, key: overlayPatch?.id)
    let state = retainState(at: nodePath.child(tag: 0x61, value: 0), in: &session)

    let activeVisibility = columnVisibility?.wrappedValue ?? state.internalVisibility
    let layout = resolvedColumnVisibility(
      for: activeVisibility,
      viewportWidth: viewportWidth,
      style: splitStyle
    )
    let visibilityBinding = columnVisibility
    let threeColumn = isThreeColumn
    let toggleAction: @AppActor () -> Void = {
      let next: NavigationSplitViewVisibility =
        layout.showSidebar ? (threeColumn ? .doubleColumn : .detailOnly) : .all
      if let visibilityBinding {
        visibilityBinding.wrappedValue = next
      } else {
        state.internalVisibility = next
      }
    }

    var rootChildren: [LoweredNode] = []
    if showsHeaderBar {
      let barView = VStack(alignment: .leading, spacing: 0) {
        splitHeaderBar(showSidebar: layout.showSidebar, theme: theme, onToggle: toggleAction)
        Divider()
      }
      .fillCrossAxis()
      .flexShrink(0)
      let headerNodes = session.withContainerDepth { s in
        s.withParentStackAxis(.vertical) { inner in
          inner.lowerView(barView, path: nodePath.child(tag: 0x61, value: 1), overlayPatch: nil)
        }
      }
      rootChildren.append(contentsOf: headerNodes)
    }

    rootChildren.append(
      lowerColumnsRow(
        showSidebar: layout.showSidebar, showContent: isThreeColumn && layout.showContent,
        viewportWidth: viewportWidth, state: state, theme: theme,
        layoutDirection: layoutDirection, nodePath: nodePath, in: &session
      )
    )

    var outerPatch = StylePatch(role: .group, label: "Navigation Split View")
    outerPatch.layout.display = .flex
    outerPatch.layout.direction = .column
    outerPatch.layout.alignItems = .stretch
    outerPatch.layout.width = .percent(1.0)
    outerPatch.layout.height = .percent(1.0)
    outerPatch.layout.flexGrow = 1
    outerPatch.layout.flexShrink = 1
    outerPatch.assigned.formUnion([
      .display, .direction, .alignItems, .width, .height, .flexGrow, .flexShrink, .role, .label,
    ])
    let merged = overlayPatch.map { outerPatch.merged(with: $0) } ?? outerPatch
    return [
      session.makeContainerNode(
        path: nodePath, patch: merged, provenance: provenance, children: rootChildren
      )
    ]
  }
}

extension NavigationSplitView {
  @AppActor
  private func lowerOptionalColumn<V: View>(
    _ view: V,
    isVisible: Bool,
    fallbackIdeal: Float,
    defaultMin: Float,
    defaultMax: Float,
    draggedWidth: Float?,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> (nodes: [LoweredNode], min: Float, max: Float, desired: Float)? {
    guard isVisible else { return nil }
    let (paneNodes, spec) = lowerColumnContent(view, path: path, in: &session)
    let b = resolveColumnBounds(
      spec: spec, fallbackIdeal: fallbackIdeal, defaultMin: defaultMin, defaultMax: defaultMax
    )
    let desired = min(max(draggedWidth ?? b.ideal, b.min), b.max)
    return (paneNodes, b.min, b.max, desired)
  }

  @AppActor
  private func lowerColumnsRow(
    showSidebar: Bool,
    showContent: Bool,
    viewportWidth: Float,
    state: SplitViewColumnState,
    theme: Theme,
    layoutDirection: LayoutDirection,
    nodePath: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let sbLowered = lowerOptionalColumn(
      sidebar, isVisible: showSidebar, fallbackIdeal: sidebarWidth,
      defaultMin: Self.defaultSidebarMin, defaultMax: Self.defaultSidebarMax,
      draggedWidth: state.draggedSidebarWidth, path: nodePath.child(tag: 0x61, value: 2),
      in: &session
    )
    let ctLowered = lowerOptionalColumn(
      content, isVisible: showContent, fallbackIdeal: contentWidth,
      defaultMin: Self.defaultContentMin, defaultMax: Self.defaultContentMax,
      draggedWidth: state.draggedContentWidth, path: nodePath.child(tag: 0x61, value: 5),
      in: &session
    )
    let metrics = SplitColumnViewportMath.resolve(
      viewportWidth: viewportWidth,
      sidebar: sbLowered.map { ($0.min, $0.max, $0.desired) },
      content: ctLowered.map { ($0.min, $0.max, $0.desired) }
    )
    var rowChildren: [LoweredNode] = []
    if let sb = sbLowered {
      appendResizableColumnNodes(
        paneChildren: sb.nodes,
        config: ResizableColumnConfig(
          columnID: "split.sidebar", dividerID: "split.divider.sidebar",
          renderedWidth: metrics.sidebarWidth, dragMin: metrics.sidebarDragMin,
          dragMax: metrics.sidebarDragMax, background: theme.palette.surfaceSubtle,
          baseTag: 2, isSidebar: true
        ),
        state: state, theme: theme, layoutDirection: layoutDirection,
        nodePath: nodePath, into: &rowChildren, in: session
      )
    }
    if let ct = ctLowered {
      appendResizableColumnNodes(
        paneChildren: ct.nodes,
        config: ResizableColumnConfig(
          columnID: "split.content", dividerID: "split.divider.content",
          renderedWidth: metrics.contentWidth, dragMin: metrics.contentDragMin,
          dragMax: metrics.contentDragMax, background: theme.palette.surface,
          baseTag: 5, isSidebar: false
        ),
        state: state, theme: theme, layoutDirection: layoutDirection,
        nodePath: nodePath, into: &rowChildren, in: session
      )
    }
    let (detailChildren, _) = lowerColumnContent(
      detail, path: nodePath.child(tag: 0x61, value: 8), in: &session
    )
    rowChildren.append(
      makeDetailColumnNode(
        background: theme.palette.canvas, path: nodePath.child(tag: 0x61, value: 9),
        children: detailChildren, in: session
      )
    )
    var rowPatch = StylePatch(role: .generic)
    rowPatch.layout.display = .flex
    rowPatch.layout.direction = .row
    rowPatch.layout.alignItems = .stretch
    rowPatch.layout.alignSelf = .stretch
    rowPatch.layout.flexGrow = 1
    rowPatch.layout.flexShrink = 1
    rowPatch.assigned.formUnion([
      .display, .direction, .alignItems, .alignSelf, .flexGrow, .flexShrink,
    ])
    return session.makeContainerNode(
      path: nodePath.child(tag: 0x61, value: 10),
      patch: rowPatch, provenance: provenance, children: rowChildren
    )
  }

  private struct ResizableColumnConfig {
    let columnID: String
    let dividerID: String
    let renderedWidth: Float
    let dragMin: Float
    let dragMax: Float
    let background: Color
    let baseTag: UInt64
    let isSidebar: Bool
  }

  @AppActor
  private func appendResizableColumnNodes(
    paneChildren: [LoweredNode],
    config: ResizableColumnConfig,
    state: SplitViewColumnState,
    theme: Theme,
    layoutDirection: LayoutDirection,
    nodePath: StructuralPath,
    into rowChildren: inout [LoweredNode],
    in session: LoweringSession
  ) {
    rowChildren.append(
      makeFixedColumnNode(
        id: config.columnID,
        width: config.renderedWidth,
        background: config.background,
        path: nodePath.child(tag: 0x61, value: config.baseTag + 1),
        children: paneChildren,
        in: session
      )
    )
    let isSidebar = config.isSidebar
    rowChildren.append(
      SplitColumnDivider.lower(
        id: config.dividerID,
        currentWidth: config.renderedWidth,
        minWidth: config.dragMin,
        maxWidth: config.dragMax,
        layoutDirection: layoutDirection,
        onDragStart: { startX, originW in
          guard startX.isFinite && originW.isFinite else { return }
          if isSidebar {
            guard state.sidebarDragStartX == nil else { return }
            state.sidebarDragStartX = startX
            state.sidebarDragOriginWidth = originW
          } else {
            guard state.contentDragStartX == nil else { return }
            state.contentDragStartX = startX
            state.contentDragOriginWidth = originW
          }
        },
        onDragMove: { currentX, minW, maxW, dir in
          let startX = isSidebar ? state.sidebarDragStartX : state.contentDragStartX
          guard let startX, currentX.isFinite, minW.isFinite, maxW.isFinite else { return }
          let originW = isSidebar ? state.sidebarDragOriginWidth : state.contentDragOriginWidth
          let rawDelta = dir == .rightToLeft ? (startX - currentX) : (currentX - startX)
          guard rawDelta.isFinite && abs(rawDelta) > 0 else { return }
          let next = min(max(originW + rawDelta, minW), maxW)
          if isSidebar {
            if state.draggedSidebarWidth != next { state.draggedSidebarWidth = next }
          } else {
            if state.draggedContentWidth != next { state.draggedContentWidth = next }
          }
        },
        onDragEnd: {
          if isSidebar { state.sidebarDragStartX = nil } else { state.contentDragStartX = nil }
        },
        theme: theme,
        path: nodePath.child(tag: 0x61, value: config.baseTag + 2),
        provenance: provenance,
        in: session
      )
    )
  }

  @AppActor
  private func lowerColumnContent<V: View>(
    _ view: V,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> ([LoweredNode], SplitColumnWidthSpec?) {
    let (nodes, captured) = session.capturePreferences { s in
      s.withContainerDepth { inner in
        inner.withParentStackAxis(.vertical) { inner in
          inner.lowerView(view, path: path, overlayPatch: nil)
        }
      }
    }
    let widthSpec = captured.value(for: SplitColumnWidthPreferenceKey.self)
    var forwarded = captured
    forwarded.replace(SplitColumnWidthPreferenceKey.self, value: nil)
    session.collectedPreferences.merge(forwarded)
    return (nodes, widthSpec)
  }

  private func resolveColumnBounds(
    spec: SplitColumnWidthSpec?,
    fallbackIdeal: Float,
    defaultMin: Float,
    defaultMax: Float
  ) -> (min: Float, ideal: Float, max: Float) {
    if let spec {
      return spec.resolvedBounds(defaultMin: defaultMin, defaultMax: defaultMax)
    }
    let lo = min(defaultMin, fallbackIdeal)
    let hi = max(defaultMax, fallbackIdeal)
    return (lo, min(max(fallbackIdeal, lo), hi), hi)
  }

  @AppActor
  private func makeFixedColumnNode(
    id: String,
    width: Float,
    background: Color,
    path: StructuralPath,
    children: [LoweredNode],
    in session: LoweringSession
  ) -> LoweredNode {
    var patch = StylePatch(role: .generic)
    patch.id = id
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.width = .points(width)
    patch.layout.height = .percent(1.0)
    patch.layout.alignSelf = .stretch
    patch.layout.flexShrink = 0
    patch.visual.background = background
    patch.visual.clipToBounds = true
    patch.assigned.formUnion([
      .id, .display, .direction, .alignItems, .width, .height, .alignSelf, .flexShrink,
      .background, .clipToBounds,
    ])
    return session.makeContainerNode(
      path: path, patch: patch, provenance: provenance, children: children
    )
  }

  @AppActor
  private func makeDetailColumnNode(
    background: Color,
    path: StructuralPath,
    children: [LoweredNode],
    in session: LoweringSession
  ) -> LoweredNode {
    var patch = StylePatch(role: .generic)
    patch.id = "split.detail"
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.width = .points(0)
    patch.layout.height = .percent(1.0)
    patch.layout.alignSelf = .stretch
    patch.layout.flexGrow = 1
    patch.layout.flexShrink = 1
    patch.visual.background = background
    patch.visual.clipToBounds = true
    patch.assigned.formUnion([
      .id, .display, .direction, .alignItems, .width, .height, .alignSelf, .flexGrow,
      .flexShrink, .background, .clipToBounds,
    ])
    return session.makeContainerNode(
      path: path, patch: patch, provenance: provenance, children: children
    )
  }
}

extension NavigationSplitView {
  @AppActor
  private func retainState(
    at statePath: StructuralPath,
    in session: inout LoweringSession
  ) -> SplitViewColumnState {
    if !session.isCommit {
      return session.cache.viewStateStore.existingEntry(
        as: SplitViewColumnState.self, at: statePath, slot: 0
      ) ?? SplitViewColumnState()
    }
    session.visitedStatePaths.insert(statePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: SplitViewColumnState.self, at: statePath, slot: 0
    ) {
      return existing
    }
    let created = SplitViewColumnState()
    session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }

  @AppActor
  private func splitHeaderBar(
    showSidebar: Bool,
    theme: Theme,
    onToggle: @escaping @AppActor () -> Void
  ) -> some View {
    HStack(alignment: .center, spacing: theme.spacing.sm) {
      HStack(alignment: .center, spacing: 4) {
        Image(systemName: "panel-left", size: 16)
          .foregroundStyle(theme.palette.foreground)
      }
      .padding(horizontal: 8, vertical: 5)
      .background(showSidebar ? theme.palette.surfaceInteractive : .clear)
      .cornerRadius(theme.radii.sm)
      .controlSemantics(
        role: .button,
        label: "Toggle Sidebar",
        value: showSidebar ? "Visible" : "Hidden",
        focusable: true,
        onPress: onToggle
      )
      .id("split.sidebar.toggle")
      Spacer()
    }
    .padding(horizontal: theme.spacing.sm, vertical: 6)
    .frame(minHeight: 36)
    .background(theme.palette.surface)
    .fillCrossAxis()
    .flexShrink(0)
    .accessibilityRole(.toolbar)
    .accessibilityLabel("Split View Controls")
  }

  private func resolvedColumnVisibility(
    for visibility: NavigationSplitViewVisibility,
    viewportWidth: Float,
    style: NavigationSplitViewStyle
  ) -> (showSidebar: Bool, showContent: Bool) {
    switch visibility {
    case .all:
      return (true, isThreeColumn)
    case .doubleColumn:
      return isThreeColumn ? (false, true) : (true, false)
    case .detailOnly:
      return (false, false)
    case .automatic:
      let width = viewportWidth.isFinite ? viewportWidth : 800
      let threeAllMin: Float = style == .prominentDetail ? 900 : 760
      let threeDoubleMin: Float = style == .prominentDetail ? 600 : 480
      let twoSidebarMin: Float = style == .prominentDetail ? 640 : 520
      if isThreeColumn {
        if width >= threeAllMin { return (true, true) }
        if width >= threeDoubleMin { return (false, true) }
        return (false, false)
      }
      return (width >= twoSidebarMin, false)
    }
  }
}
