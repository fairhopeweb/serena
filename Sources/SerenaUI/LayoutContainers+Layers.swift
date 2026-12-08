private import SerenaA11y
package import SerenaCore
public import SerenaLayout
internal import SerenaRuntime

/// Layering wrapper placing `background` behind `content` without expanding `content`'s bounds.
package struct BackgroundLayerView<
  Content: View,
  Background: View
>: PrimitiveView, ViewLowerable {
  package let alignment: Alignment
  package let provenance: SourceProvenance
  package let content: Content
  package let background: Background

  package init(
    alignment: Alignment = .center,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    content: Content,
    @ViewBuilder background: () -> Background
  ) {
    self.alignment = alignment
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
    self.background = background()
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
    base.layout.alignItems = .stretch
    base.role = .group
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)

    let (bgChildren, fgChildrenInitial) = session.withContainerDepth { session in
      let bg = session.lowerView(
        background,
        path: nodePath.child(tag: 0x0E, value: 0),
        overlayPatch: nil
      )
      let fg = session.lowerView(
        content,
        path: nodePath.child(tag: 0x0E, value: 1),
        overlayPatch: nil
      )
      return (bg, fg)
    }
    var fgChildren = fgChildrenInitial
    Self.adoptForegroundBounds(from: &fgChildren, into: &merged)
    let bgLayer = Self.makeAbsoluteLayerNode(
      children: bgChildren,
      alignment: alignment,
      path: nodePath.child(tag: 0x0E, value: 2),
      provenance: provenance,
      session: &session
    )
    var children: [LoweredNode] = [bgLayer]
    children.append(contentsOf: fgChildren)
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: children
      )
    ]
  }

  internal static func adoptForegroundBounds(
    from fgChildren: inout [LoweredNode],
    into merged: inout StylePatch
  ) {
    guard fgChildren.count == 1 else {
      return
    }
    let fgStyle = fgChildren[0].descriptor.style
    let mH = Self.safeInset(fgStyle.margin.leading) + Self.safeInset(fgStyle.margin.trailing)
    let mV = Self.safeInset(fgStyle.margin.top) + Self.safeInset(fgStyle.margin.bottom)
    let borderPadH =
      Self.safeInset(merged.layout.padding.leading) + Self.safeInset(merged.layout.padding.trailing)
      + Self.safeInset(merged.layout.border.leading) + Self.safeInset(merged.layout.border.trailing)
    let borderPadV =
      Self.safeInset(merged.layout.padding.top) + Self.safeInset(merged.layout.padding.bottom)
      + Self.safeInset(merged.layout.border.top) + Self.safeInset(merged.layout.border.bottom)
    if !merged.assigned.contains(.width) {
      switch fgStyle.width {
      case .points(let w) where w.isFinite:
        merged.layout.width = .points(max(w, 0) + mH + borderPadH)
      case .percent(let p) where p.isFinite:
        merged.layout.width = .percent(p)
        fgChildren[0].descriptor.style.width = .percent(1.0)
      default:
        break
      }
    }
    if !merged.assigned.contains(.height) {
      switch fgStyle.height {
      case .points(let h) where h.isFinite:
        merged.layout.height = .points(max(h, 0) + mV + borderPadV)
      case .percent(let p) where p.isFinite:
        merged.layout.height = .percent(p)
        fgChildren[0].descriptor.style.height = .percent(1.0)
      default:
        break
      }
    }
  }

  private static func safeInset(_ value: Float) -> Float {
    (value.isFinite && value > 0) ? value : 0
  }

  @AppActor
  internal static func makeAbsoluteLayerNode(
    children rawChildren: [LoweredNode],
    alignment: Alignment,
    insets: PositionInsets = .all(0),
    path: StructuralPath,
    provenance: SourceProvenance,
    session: inout LoweringSession
  ) -> LoweredNode {
    var children = rawChildren
    if children.count == 1 && Self.isFlexibleEmptyBox(children[0]) {
      children[0].descriptor.style.width = .percent(1.0)
      children[0].descriptor.style.height = .percent(1.0)
    }
    var layerPatch = StylePatch()
    layerPatch.layout.display = .flex
    layerPatch.layout.direction = .column
    layerPatch.layout.position = .absolute
    layerPatch.layout.insets = insets
    layerPatch.layout.alignItems = alignment.horizontal.alignItems
    layerPatch.layout.justifyContent = alignment.vertical.justifyContent
    layerPatch.role = .generic
    return session.makeContainerNode(
      path: path,
      patch: layerPatch,
      provenance: provenance,
      children: children
    )
  }

  private static func isFlexibleEmptyBox(_ node: LoweredNode) -> Bool {
    node.children.isEmpty
      && node.descriptor.text == nil
      && node.descriptor.visual.image == nil
      && node.descriptor.visual.canvasPrimitives.isEmpty
      && node.descriptor.style.width == .auto
      && node.descriptor.style.height == .auto
  }
}

/// Layering wrapper placing `overlay` in front of `content` without expanding `content`'s bounds.
package struct OverlayLayerView<
  Content: View,
  Overlay: View
>: PrimitiveView, ViewLowerable {
  package let alignment: Alignment
  package let provenance: SourceProvenance
  package let content: Content
  package let overlay: Overlay

  package init(
    alignment: Alignment = .center,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    content: Content,
    @ViewBuilder overlay: () -> Overlay
  ) {
    self.alignment = alignment
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
    self.overlay = overlay()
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
    base.layout.alignItems = .stretch
    base.role = .group
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)

    let (fgChildrenInitial, ovChildren) = session.withContainerDepth { session in
      let fg = session.lowerView(
        content,
        path: nodePath.child(tag: 0x0F, value: 0),
        overlayPatch: nil
      )
      let ov = session.lowerView(
        overlay,
        path: nodePath.child(tag: 0x0F, value: 1),
        overlayPatch: nil
      )
      return (fg, ov)
    }
    var fgChildren = fgChildrenInitial
    BackgroundLayerView<Content, Overlay>.adoptForegroundBounds(from: &fgChildren, into: &merged)
    let ovLayer = BackgroundLayerView<Content, Overlay>.makeAbsoluteLayerNode(
      children: ovChildren,
      alignment: alignment,
      path: nodePath.child(tag: 0x0F, value: 2),
      provenance: provenance,
      session: &session
    )
    var children = fgChildren
    children.append(ovLayer)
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

/// Modifier adding active `EnvironmentValues.safeAreaInsets` plus optional extra insets to padding.
package struct SafeAreaPaddingView<Content: View>: PrimitiveView, ViewLowerable {
  package let extraInsets: EdgeInsets
  package let provenance: SourceProvenance
  package let content: Content

  package init(
    edges: EdgeInsets,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.extraInsets = EnvironmentValues.sanitizeInsets(edges)
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let safe = EnvironmentValues.sanitizeInsets(session.environment.safeAreaInsets)
    let added = EdgeInsets(
      top: safe.top + extraInsets.top,
      leading: safe.leading + extraInsets.leading,
      bottom: safe.bottom + extraInsets.bottom,
      trailing: safe.trailing + extraInsets.trailing
    )
    let nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    if nodes.count == 1 {
      var updated = nodes[0]
      let current = updated.descriptor.style.padding
      updated.descriptor.style.padding = EdgeInsets(
        top: (current.top.isFinite ? current.top : 0) + added.top,
        leading: (current.leading.isFinite ? current.leading : 0) + added.leading,
        bottom: (current.bottom.isFinite ? current.bottom : 0) + added.bottom,
        trailing: (current.trailing.isFinite ? current.trailing : 0) + added.trailing
      )
      return [updated]
    }
    var patch = StylePatch()
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.padding = added
    patch.assigned.insert(.padding)
    return [
      session.makeContainerNode(
        path: path,
        patch: patch,
        provenance: provenance,
        children: nodes
      )
    ]
  }
}

extension View {
  /// Fires `action` on `@AppActor` when the value derived from this view's committed
  /// `GeometryProxy` is first measured and whenever it subsequently changes.
  public func onGeometryChange<T: Equatable & Sendable>(
    for type: T.Type,
    of transform: @escaping @AppActor (GeometryProxy) -> T,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    action: @escaping @AppActor (_ oldValue: T, _ newValue: T) -> Void
  ) -> some View {
    GeometryChangeModifierView(
      transform: transform,
      action: action,
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Layers `content` behind this view without expanding this view's measured bounds.
  public func background<Background: View>(
    alignment: Alignment = .center,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Background
  ) -> some View {
    BackgroundLayerView(
      alignment: alignment,
      fileID: fileID,
      line: line,
      column: column,
      content: self,
      background: content
    )
  }

  /// Layers `content` in front of this view without expanding this view's measured bounds.
  public func overlay<Overlay: View>(
    alignment: Alignment = .center,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Overlay
  ) -> some View {
    OverlayLayerView(
      alignment: alignment,
      fileID: fileID,
      line: line,
      column: column,
      content: self,
      overlay: content
    )
  }

  /// Clips this view's rendered content to its bounding frame.
  public func clipped(_ antialiased: Bool = true) -> StyledView {
    _ = antialiased
    return clipToBounds(true)
  }

  /// Prevents unwanted flex compression along the specified axes.
  public func fixedSize(
    horizontal: Bool = true,
    vertical: Bool = true
  ) -> StyledView {
    updatingStyle { patch in
      if horizontal || vertical {
        patch.layout.flexShrink = 0
        patch.assigned.insert(.flexShrink)
      }
      if horizontal {
        patch.layout.maxWidth = .auto
        patch.assigned.insert(.maxWidth)
      }
      if vertical {
        patch.layout.maxHeight = .auto
        patch.assigned.insert(.maxHeight)
      }
    }
  }

  /// Maps layout priority onto `StylePatch` priority metadata and flex growth/shrink resistance.
  public func layoutPriority(_ value: Float) -> StyledView {
    let safePriority = value.isFinite ? value : 0
    return updatingStyle { patch in
      patch.layoutPriority = safePriority
      if safePriority > 0 {
        if !patch.assigned.contains(.flexGrow) {
          patch.layout.flexGrow = safePriority
          patch.assigned.insert(.flexGrow)
        }
        if !patch.assigned.contains(.flexShrink) {
          patch.layout.flexShrink = max(0, 1.0 / (1.0 + safePriority))
          patch.assigned.insert(.flexShrink)
        }
      } else if safePriority < 0 {
        if !patch.assigned.contains(.flexGrow) {
          patch.layout.flexGrow = 0
          patch.assigned.insert(.flexGrow)
        }
        if !patch.assigned.contains(.flexShrink) {
          patch.layout.flexShrink = 1.0 + abs(safePriority)
          patch.assigned.insert(.flexShrink)
        }
      }
    }
  }

  /// Adds active environment safe-area insets plus `edges` onto this view's padding.
  public func safeAreaPadding(
    _ edges: EdgeInsets,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    SafeAreaPaddingView(
      edges: edges,
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Adds active environment safe-area insets plus uniform `amount` onto this view's padding.
  public func safeAreaPadding(
    _ amount: Float = 0,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    let safeAmount = amount.isFinite ? max(amount, 0) : 0
    return safeAreaPadding(
      .all(safeAmount),
      fileID: fileID,
      line: line,
      column: column
    )
  }
}
