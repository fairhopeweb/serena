private import Observation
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

  internal func resolvedWidth(viewportWidth: Float) -> Float {
    let vpW = viewportWidth.isFinite && viewportWidth > 0 ? viewportWidth : 800
    let safeIdeal = idealWidth.isFinite ? max(idealWidth, 80) : 260
    if isFixed {
      return min(safeIdeal, max(vpW * 0.85, 80))
    }
    let minW = minWidth.flatMap { $0.isFinite ? max($0, 80) : nil } ?? 160
    let maxW = maxWidth.flatMap { $0.isFinite ? max($0, minW) : nil } ?? max(420, safeIdeal)
    let clamped = min(max(safeIdeal, minW), maxW)
    let adaptiveCap = max(vpW * 0.45, minW)
    return min(clamped, adaptiveCap)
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
    guard isPresented.wrappedValue else {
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
    let resolvedWidth = widthSpec.resolvedWidth(viewportWidth: session.environment.viewportSize.x)
    let anchorKey = PresentationPortalHelpers.anchorKey(for: baseNodes, overlayPatch: overlayPatch)
    let mainPane = makeMainPane(
      baseNodes: baseNodes,
      outerHeight: outerPatch.layout.height,
      path: nodePath.child(tag: 0x55, value: 2),
      in: session
    )
    let dividerPath = nodePath.child(tag: 0x55, value: 3)
    let dividerNodes = session.withParentStackAxis(.horizontal) { s in
      s.lowerView(Divider(orientation: .vertical), path: dividerPath, overlayPatch: nil)
    }
    let inspectorPane = makeInspectorPane(
      width: resolvedWidth,
      outerHeight: outerPatch.layout.height,
      key: anchorKey.map { "\($0).inspector" } ?? "inspector.pane",
      children: inspectorChildren,
      path: nodePath.child(tag: 0x55, value: 4),
      in: session
    )
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: outerPatch,
        provenance: provenance,
        children: [mainPane] + dividerNodes + [inspectorPane]
      )
    ]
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

@AppActor
@Observable
internal final class HelpTooltipState {
  internal var isHovered: Bool = false
}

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
    let state = retainState(at: path.child(tag: 0x57, value: 0), in: &session)
    let layer = session.environmentLayer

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
      let prevHover = record.onHover
      record.onHover = { isHovering in
        layer.withCurrent {
          state.isHovered = isHovering
        }
        prevHover?(isHovering)
      }
      baseNodes[idx].action = record
    }

    guard state.isHovered && !text.isEmpty else {
      return baseNodes
    }

    let anchorKey = PresentationPortalHelpers.anchorKey(for: baseNodes, overlayPatch: overlayPatch)
    let viewport = PresentationPortalHelpers.viewportRect(in: session)
    let anchorRect =
      PresentationPortalHelpers.anchorBounds(for: baseNodes, in: session)
      ?? LayoutRect(x: 0, y: 0, width: 80, height: 28)
    let tooltipNode = makeTooltipNode(
      anchorRect: anchorRect,
      anchorKey: anchorKey,
      viewport: viewport,
      path: path.child(tag: 0x57, value: 1),
      in: &session
    )
    let entry = PresentationOverlayEntry(
      node: tooltipNode,
      escapeHandler: PresentationEscapeHandler()
    )
    session.collectedPresentationOverlays.append(entry)
    return baseNodes
  }

  @AppActor
  private func retainState(
    at statePath: StructuralPath,
    in session: inout LoweringSession
  ) -> HelpTooltipState {
    if !session.isCommit {
      return session.cache.viewStateStore.existingEntry(
        as: HelpTooltipState.self, at: statePath, slot: 0
      ) ?? HelpTooltipState()
    }
    session.visitedStatePaths.insert(statePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: HelpTooltipState.self, at: statePath, slot: 0
    ) {
      return existing
    }
    let created = HelpTooltipState()
    session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }

  @AppActor
  private func makeTooltipNode(
    anchorRect: LayoutRect,
    anchorKey: String?,
    viewport: LayoutRect,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let theme = session.environment.theme
    let key = anchorKey.map { "\($0).help" } ?? "help.tooltip"
    let resolvedPath = session.resolvePath(path, key: key)
    let maxW: Float = 240
    let charCount = max(text.count, 1)
    let estW = min(max(Float(charCount) * 7.2 + 20, 48), maxW)
    let charsPerLine = max(Int((estW - 20) / 7.2), 1)
    let lines = max((charCount + charsPerLine - 1) / charsPerLine, 1)
    let estH = Float(lines) * 16 + 10
    let measured = session.previousLayoutRect(for: resolvedPath.nodeID)
    let size: SIMD2<Float> =
      if let measured, measured.width > 0, measured.height > 0 {
        SIMD2(measured.width, measured.height)
      } else {
        SIMD2(estW, estH)
      }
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
      theme: theme,
      in: session
    )
  }

  @AppActor
  private func buildTooltipContainer(
    resolvedPath: StructuralPath,
    key: String,
    rect: LayoutRect,
    theme: Theme,
    in session: LoweringSession
  ) -> LoweredNode {
    let isDark = theme.colorScheme == .dark
    let fill = isDark ? theme.palette.surfaceElevated : Theme.dark.palette.surfaceElevated
    let fg = isDark ? theme.palette.foreground : Theme.dark.palette.foreground
    let border = isDark ? theme.palette.borderStrong : Theme.dark.palette.border

    var textStyle = theme.typography.caption
    textStyle.fontSize = 12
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
  /// `true`, wiring `@Environment(\.dismiss)` inside the inspector content.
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

  /// Attaches an auto-anchored hover tooltip and `.accessibilityHint(_:)` to this view without
  /// intercepting hit-testing.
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
