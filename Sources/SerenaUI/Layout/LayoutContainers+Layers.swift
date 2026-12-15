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
    var layer = session.makeContainerNode(
      path: path,
      patch: layerPatch,
      provenance: provenance,
      children: children
    )
    layer.descriptor.visual.hitTestChildrenOnly = true
    return layer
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
    let prevConsumed = session.consumedSafeAreaInsets
    session.consumedSafeAreaInsets = EdgeInsets(
      top: prevConsumed.top + safe.top,
      leading: prevConsumed.leading + safe.leading,
      bottom: prevConsumed.bottom + safe.bottom,
      trailing: prevConsumed.trailing + safe.trailing
    )
    let nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    session.consumedSafeAreaInsets = prevConsumed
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

  /// Fixes this view at its ideal size along the specified axes using a Frame-0
  /// `DisplayMode.custom` ideal-size probe without mutating flex shrinkage along non-fixed axes.
  public func fixedSize(
    horizontal: Bool = true,
    vertical: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    FixedSizeView(
      horizontal: horizontal,
      vertical: vertical,
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Sets SwiftUI layout priority directly on `CompactStyle.layoutPriority` for two-pass priority
  /// allocation in `HStack`/`VStack` without stretching via `flexGrow`.
  public func layoutPriority(_ value: Float) -> StyledView {
    let safePriority = value.isFinite ? value : 0
    return updatingStyle { patch in
      patch.layoutPriority = safePriority
      patch.layout.layoutPriority = safePriority
      patch.assigned.insert(.layoutPriority)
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

  /// Marks this view's committed frame as a draggable window titlebar region.
  public func windowDragRegion(_ active: Bool = true) -> StyledView {
    updatingStyle { patch in
      patch.isWindowDragRegion = active
      patch.assigned.insert(.isWindowDragRegion)
    }
  }
}

/// Pure 2D rectangle clamping and disjoint subtraction for `.windowDragRegion()` cutouts.
internal enum WindowDragRegionMath {
  static let maxFragmentsPerRegion = 256

  static func clampToViewport(_ rect: LayoutRect, viewport: SIMD2<Float>) -> LayoutRect? {
    guard rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite,
      viewport.x.isFinite && viewport.y.isFinite,
      viewport.x > 0.0 && viewport.y > 0.0
    else {
      return nil
    }
    let x0 = min(max(rect.x, 0.0), viewport.x)
    let y0 = min(max(rect.y, 0.0), viewport.y)
    let x1 = min(max(rect.x + rect.width, 0.0), viewport.x)
    let y1 = min(max(rect.y + rect.height, 0.0), viewport.y)
    guard x1 > x0 && y1 > y0 else { return nil }
    return LayoutRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }

  static func subtract(_ cutouts: [LayoutRect], from initial: LayoutRect) -> [LayoutRect] {
    var fragments: [LayoutRect] = [initial]
    for cutout in cutouts {
      guard !fragments.isEmpty else { break }
      var next: [LayoutRect] = []
      next.reserveCapacity(fragments.count)
      for piece in fragments {
        appendDifference(piece, minus: cutout, into: &next)
        if next.count >= maxFragmentsPerRegion { break }
      }
      fragments = next
    }
    return fragments
  }

  private static func appendDifference(
    _ target: LayoutRect,
    minus cutout: LayoutRect,
    into out: inout [LayoutRect]
  ) {
    let x0 = target.x
    let y0 = target.y
    let x1 = target.x + target.width
    let y1 = target.y + target.height
    let ix0 = max(x0, cutout.x)
    let iy0 = max(y0, cutout.y)
    let ix1 = min(x1, cutout.x + cutout.width)
    let iy1 = min(y1, cutout.y + cutout.height)
    guard ix1 > ix0 && iy1 > iy0 else {
      out.append(target)
      return
    }
    if iy0 > y0 {
      out.append(LayoutRect(x: x0, y: y0, width: x1 - x0, height: iy0 - y0))
    }
    if y1 > iy1 {
      out.append(LayoutRect(x: x0, y: iy1, width: x1 - x0, height: y1 - iy1))
    }
    if ix0 > x0 {
      out.append(LayoutRect(x: x0, y: iy0, width: ix0 - x0, height: iy1 - iy0))
    }
    if x1 > ix1 {
      out.append(LayoutRect(x: ix1, y: iy0, width: x1 - ix1, height: iy1 - iy0))
    }
  }
}
