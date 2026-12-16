internal import SerenaA11y
package import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - Inspector Column Width Preference

internal struct InspectorColumnWidthSpec: Sendable, Equatable {
  internal var minWidth: Float?
  internal var idealWidth: Float
  internal var maxWidth: Float?
  internal var isFixed: Bool

  internal func resolve(
    viewportWidth: Float, dragged: Float?
  ) -> (width: Float, limits: ClosedRange<Float>) {
    let viewport = viewportWidth.isFinite ? max(viewportWidth, 0) : 800
    let available = max(min(viewport - 1, viewport * 0.85), 0)
    let safeIdeal = idealWidth.isFinite ? max(idealWidth, 80) : 260
    if isFixed {
      let width = min(safeIdeal, available)
      return (width, width...width)
    }
    let minW = min(available, minWidth.flatMap { $0.isFinite ? max($0, 80) : nil } ?? 160)
    let maxW = maxWidth.flatMap { $0.isFinite ? max($0, minW) : nil } ?? max(420, safeIdeal)
    let upper = min(maxW, available)
    let initial = min(safeIdeal, viewport * 0.45)
    return (min(max(dragged ?? initial, minW), upper), minW...upper)
  }
}

internal struct InspectorColumnWidthPreferenceKey: PreferenceKey {
  internal static let defaultValue: InspectorColumnWidthSpec? = nil

  internal static func reduce(
    value: inout InspectorColumnWidthSpec?,
    nextValue: () -> InspectorColumnWidthSpec?
  ) {
    if let next = nextValue() {
      value = next
    }
  }
}

// MARK: - Inspector Modifier

/// Adaptive trailing side inspector modifier with vertical divider, `@Environment(\.dismiss)`,
/// and configurable `.inspectorColumnWidth(...)` sizing.
package struct InspectorModifierView<
  Base: View,
  InspectorContent: View
>: PrimitiveView, ViewLowerable {
  package let base: Base
  package let isPresented: Binding<Bool>
  package let provenance: SourceProvenance
  private let inspectorBuilder: @AppActor () -> InspectorContent

  internal init(
    base: Base,
    isPresented: Binding<Bool>,
    fileID: StaticString,
    line: UInt,
    column: UInt,
    content: @escaping @AppActor () -> InspectorContent
  ) {
    self.base = base
    self.isPresented = isPresented
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.inspectorBuilder = content
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let contentPath = path.child(tag: 0x55, value: 0)
    let state = session.retainStateObject(at: path.child(tag: 0x55, value: 5)) {
      SplitPaneState()
    }
    guard isPresented.wrappedValue else {
      if session.isCommit { state.cancelDrag() }
      return session.lowerView(base, path: contentPath, overlayPatch: overlayPatch)
    }

    var outerPatch = StylePatch(role: .group)
    outerPatch.layout.display = .flex
    outerPatch.layout.direction = .row
    outerPatch.layout.alignItems = .stretch
    if let overlayPatch {
      outerPatch.formMerge(with: overlayPatch)
    }
    let nodePath = session.resolvePath(path, key: outerPatch.id)

    var baseNodes = session.withContainerDepth { s in
      s.withParentStackAxis(.vertical) { inner in
        inner.lowerView(base, path: contentPath, overlayPatch: nil)
      }
    }
    liftBaseBounds(from: &baseNodes, into: &outerPatch)

    let (inspectorChildren, widthSpec) = lowerInspectorContent(
      nodePath: nodePath,
      in: &session
    )
    let viewport = session.environment.viewportSize
    let frame =
      session.previousVisualRect(for: nodePath.nodeID)
      ?? LayoutRect(x: 0, y: 0, width: viewport.x, height: viewport.y)
    let width = outerPatch.layout.width
    let specified = width.resolve(against: session.containerDepth == 0 ? viewport.x : nil)
    let metrics = widthSpec.resolve(
      viewportWidth: min(specified ?? frame.width, viewport.x), dragged: state.size
    )
    let anchorKey = PresentationPortalHelpers.anchorKey(for: baseNodes, overlayPatch: overlayPatch)
    let mainPane = makeMainPane(
      baseNodes: baseNodes,
      outerHeight: outerPatch.layout.height,
      path: nodePath.child(tag: 0x55, value: 2),
      in: session
    )
    let divider = SplitDivider.lower(
      id: anchorKey.map { "\($0).inspector.divider" } ?? "inspector.divider",
      axis: .horizontal, trailing: true, state: state,
      size: metrics.width, limits: metrics.limits, path: nodePath.child(tag: 0x55, value: 3),
      provenance: provenance, in: session
    )
    let inspectorPane = makeInspectorPane(
      width: metrics.width,
      outerHeight: outerPatch.layout.height,
      key: anchorKey.map { "\($0).inspector" } ?? "inspector.pane",
      children: inspectorChildren,
      path: nodePath.child(tag: 0x55, value: 4),
      in: session
    )
    var node = session.makeContainerNode(
      path: nodePath, patch: outerPatch, provenance: provenance,
      children: [mainPane, divider, inspectorPane]
    )
    if specified == nil {
      node.geometryReaderReport = GeometryReaderReport(reportedRect: frame, coordinateSpaces: [])
    }
    return [node]
  }

  @AppActor
  private func lowerInspectorContent(
    nodePath: StructuralPath,
    in session: inout LoweringSession
  ) -> ([LoweredNode], InspectorColumnWidthSpec) {
    let binding = isPresented
    let envDismiss = DismissAction { binding.wrappedValue = false }
    let navKeyID = EnvironmentKeyID.custom(ObjectIdentifier(NavigationStackContextKey.self))
    var scopedEnv = session.environment
    scopedEnv.dismiss = envDismiss
    scopedEnv.navigationStackContext = nil
    let (children, prefs) = session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [.dismiss, navKeyID],
      apply: { env in
        env.dismiss = envDismiss
        env.navigationStackContext = nil
      },
      body: { s in
        s.withContainerDepth { inner in
          inner.withParentStackAxis(.vertical) { inner in
            inner.capturePreferences { captured in
              captured.lowerView(
                inspectorBuilder(),
                path: nodePath.child(tag: 0x55, value: 1),
                overlayPatch: nil
              )
            }
          }
        }
      }
    )
    let widthSpec =
      prefs.value(for: InspectorColumnWidthPreferenceKey.self)
      ?? InspectorColumnWidthSpec(minWidth: 200, idealWidth: 260, maxWidth: 360, isFixed: false)
    var forwarded = prefs
    forwarded.remove(InspectorColumnWidthPreferenceKey.self)
    session.collectedPreferences.merge(forwarded)
    return (children, widthSpec)
  }

  private func liftBaseBounds(
    from baseNodes: inout [LoweredNode],
    into outerPatch: inout StylePatch
  ) {
    guard baseNodes.count == 1 else { return }
    let hadExplicitWidth = outerPatch.assigned.contains(.width)
    BackgroundLayerView<EmptyView, EmptyView>.adoptForegroundBounds(
      from: &baseNodes,
      into: &outerPatch
    )
    if !hadExplicitWidth {
      if case .points = baseNodes[0].descriptor.style.width {
        baseNodes[0].descriptor.style.width = .percent(1.0)
      }
    }
    if !outerPatch.assigned.contains(.flexGrow) && baseNodes[0].descriptor.style.flexGrow > 0 {
      outerPatch.layout.flexGrow = baseNodes[0].descriptor.style.flexGrow
      baseNodes[0].descriptor.style.flexGrow = 1
    }
    if !outerPatch.assigned.contains(.alignSelf),
      let childAlign = baseNodes[0].descriptor.style.alignSelf
    {
      outerPatch.layout.alignSelf = childAlign
    }
  }

  @AppActor
  private func makeMainPane(
    baseNodes: [LoweredNode],
    outerHeight: Dimension,
    path: StructuralPath,
    in session: LoweringSession
  ) -> LoweredNode {
    var patch = StylePatch(role: .group)
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.width = .points(0)
    patch.layout.flexGrow = 1
    patch.layout.flexShrink = 1
    patch.layout.alignSelf = .stretch
    if outerHeight != .auto {
      patch.layout.height = .percent(1.0)
    }
    patch.assigned.formUnion([
      .display, .direction, .alignItems, .width, .flexGrow, .flexShrink, .alignSelf,
    ])
    return session.makeContainerNode(
      path: path,
      patch: patch,
      provenance: provenance,
      children: baseNodes
    )
  }

  @AppActor
  private func makeInspectorPane(
    width: Float,
    outerHeight: Dimension,
    key: String,
    children: [LoweredNode],
    path: StructuralPath,
    in session: LoweringSession
  ) -> LoweredNode {
    let theme = session.environment.theme
    var patch = StylePatch(role: .group, label: "Inspector")
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.width = .points(width)
    patch.layout.flexShrink = 0
    patch.layout.alignSelf = .stretch
    if outerHeight != .auto {
      patch.layout.height = .percent(1.0)
    }
    patch.visual.background = theme.palette.surfaceSubtle
    patch.visual.clipToBounds = true
    patch.id = key
    patch.assigned.formUnion([
      .display, .direction, .alignItems, .width, .flexShrink, .alignSelf, .background,
      .clipToBounds, .id, .role, .label,
    ])
    return session.makeContainerNode(
      path: path,
      patch: patch,
      provenance: provenance,
      children: children
    )
  }
}

// MARK: - Help Tooltip Modifier

/// Hover-triggered auto-anchored floating tooltip modifier that also sets `.accessibilityHint(_:)`
/// and never intercepts pointer hit-testing.
package struct HelpModifierView<Base: View>: PrimitiveView, ViewLowerable {
  package let base: Base
  package let text: String
  package let provenance: SourceProvenance

  internal init(
    base: Base,
    text: String,
    fileID: StaticString,
    line: UInt,
    column: UInt
  ) {
    self.base = base
    self.text = text
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var baseNodes = session.lowerView(base, path: path, overlayPatch: overlayPatch)
    let state = session.retainStateObject(at: path.child(tag: 0x57, value: 0)) {
      HelpTooltipState()
    }

    for idx in baseNodes.indices {
      baseNodes[idx].semantic.description = text
      var record =
        baseNodes[idx].action
        ?? ActionRecord(
          nodeID: baseNodes[idx].descriptor.id,
          key: baseNodes[idx].semantic.key ?? baseNodes[idx].descriptor.key,
          disabled: baseNodes[idx].semantic.states.contains(.disabled),
          scrollEnabled: baseNodes[idx].descriptor.scrollEnabled
        )
      record.helpTooltip = text.isEmpty ? nil : state
      baseNodes[idx].action = record
    }

    guard let anchorRect = state.anchor, !text.isEmpty else { return baseNodes }
    let anchorKey = PresentationPortalHelpers.anchorKey(for: baseNodes, overlayPatch: overlayPatch)
    let viewport = PresentationPortalHelpers.viewportRect(in: session)
    guard
      let tooltipNode = makeTooltipNode(
        anchorRect: anchorRect,
        anchorKey: anchorKey,
        viewport: viewport,
        path: path.child(tag: 0x57, value: 1),
        in: &session
      )
    else { return baseNodes }
    let entry = PresentationOverlayEntry(
      node: tooltipNode,
      escapeHandler: PresentationEscapeHandler()
    )
    session.collectedPresentationOverlays.append(entry)
    return baseNodes
  }

  @AppActor
  private func makeTooltipNode(
    anchorRect: LayoutRect,
    anchorKey: String?,
    viewport: LayoutRect,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode? {
    let theme = session.environment.theme
    let key = anchorKey.map { "\($0).help" } ?? "help.tooltip"
    let resolvedPath = session.resolvePath(path, key: key)
    var textStyle = theme.typography.caption
    textStyle.fontSize = 12
    let inset = SIMD2(theme.spacing.sm, theme.spacing.xs) * 2 + 2
    let available = viewport.size - 16 - inset
    let maxWidth = min(300 - inset.x, available.x).rounded(.down)
    guard inset.x.isFinite, inset.y.isFinite, inset.x >= 2, inset.y >= 2,
      maxWidth >= 12, available.y >= 12
    else { return nil }
    // Keep the full accessibility description even when a small window needs an ellipsis.
    var lines = 6
    var measured: SIMD2<Float>
    repeat {
      textStyle.maxLines = lines
      measured = session.cache.measureLayoutText(text, style: textStyle, maxWidth: maxWidth)
      lines -= 1
    } while measured.y.rounded(.up) > available.y && lines > 0
    guard measured.y.rounded(.up) <= available.y else { return nil }
    let size = SIMD2(min(maxWidth, measured.x.rounded(.up)), measured.y.rounded(.up)) + inset
    let resolved = AnchorGeometry.resolve(
      anchor: anchorRect,
      contentSize: size,
      viewport: viewport,
      placement: .topCenter,
      offset: 6,
      margin: 8
    )
    return buildTooltipContainer(
      resolvedPath: resolvedPath,
      key: key,
      rect: resolved.rect,
      style: textStyle,
      theme: theme,
      in: session
    )
  }

  @AppActor
  private func buildTooltipContainer(
    resolvedPath: StructuralPath,
    key: String,
    rect: LayoutRect,
    style: TextStyle,
    theme: Theme,
    in session: LoweringSession
  ) -> LoweredNode {
    let isDark = theme.colorScheme == .dark
    let fill = isDark ? theme.palette.surfaceElevated : Theme.dark.palette.surfaceElevated
    let fg = isDark ? theme.palette.foreground : Theme.dark.palette.foreground
    let border = isDark ? theme.palette.borderStrong : Theme.dark.palette.border

    var textStyle = style
    textStyle.color = fg
    let labelChild = session.makeLeafNode(
      path: resolvedPath.child(0),
      patch: StylePatch(role: .text, label: text),
      text: (text, textStyle),
      provenance: provenance
    )
    var patch = StylePatch(role: .text, label: text)
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.position = .absolute
    patch.layout.insets = PositionInsets(top: rect.y, left: rect.x)
    patch.layout.padding = EdgeInsets(
      top: theme.spacing.xs,
      leading: theme.spacing.sm,
      bottom: theme.spacing.xs,
      trailing: theme.spacing.sm
    )
    patch.layout.border = .all(1)
    patch.layout.width = .points(rect.width)
    patch.layout.minHeight = .points(rect.height)
    patch.visual = NodeVisual(
      background: fill,
      borderColor: border,
      borderWidth: 1,
      cornerRadii: SIMD4(repeating: theme.radii.sm),
      layerIsolation: true,
      allowsHitTesting: false,
      shadow: .init(
        color: theme.elevation.sm.color,
        sigma: theme.elevation.sm.sigma,
        offset: theme.elevation.sm.offset
      )
    )
    patch.id = key
    patch.focusable = false
    patch.assigned.formUnion([
      .display, .direction, .position, .insets, .padding, .borderLayout, .width, .minHeight,
      .background, .border, .cornerRadii, .shadow, .layerIsolation, .allowsHitTesting, .id, .role,
      .label, .focusable,
    ])
    return session.makeContainerNode(
      path: resolvedPath,
      patch: patch,
      provenance: provenance,
      children: [labelChild]
    )
  }
}

// MARK: - View Extensions (.inspector, .inspectorColumnWidth, .help)

extension View {
  /// Presents an adaptive trailing inspector side pane beside this view whenever `isPresented` is
  /// `true`. Drag the divider within adaptive column bounds. The inspector content
  /// can close the pane with `@Environment(\.dismiss)`.
  public func inspector<Content: View>(
    isPresented: Binding<Bool>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) -> some View {
    InspectorModifierView(
      base: self,
      isPresented: isPresented,
      fileID: fileID,
      line: line,
      column: column,
      content: content
    )
  }

  /// Sets a fixed preferred column width in points for an enclosing `.inspector(...)` pane.
  public func inspectorColumnWidth(_ width: Float) -> some View {
    let safe = width.isFinite ? max(width, 80) : 260
    let spec = InspectorColumnWidthSpec(
      minWidth: safe,
      idealWidth: safe,
      maxWidth: safe,
      isFixed: true
    )
    return preference(key: InspectorColumnWidthPreferenceKey.self, value: spec)
  }

  /// Sets adaptive `min`, `ideal`, and `max` column widths for an enclosing `.inspector(...)` pane.
  public func inspectorColumnWidth(
    min: Float? = nil,
    ideal: Float,
    max: Float? = nil
  ) -> some View {
    preference(
      key: InspectorColumnWidthPreferenceKey.self,
      value: InspectorColumnWidthSpec(
        minWidth: min,
        idealWidth: ideal,
        maxWidth: max,
        isFixed: false
      )
    )
  }

  /// Attaches an accessibility hint and a noninteractive tooltip. The hint is immediate.
  /// The tooltip appears after a brief pause and dismisses on scroll, click or key input.
  public func help(
    _ text: String,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    HelpModifierView(
      base: self,
      text: text,
      fileID: fileID,
      line: line,
      column: column
    )
  }
}
