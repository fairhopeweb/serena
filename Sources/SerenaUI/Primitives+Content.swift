private import SerenaA11y
public import SerenaCore
public import SerenaHost
private import SerenaLayout
public import SerenaMotion
internal import SerenaRuntime
public import SerenaText

/// Leaf text view measured and rasterized by `SerenaText.TextSystem`.
public struct Text: PrimitiveView, Equatable, ViewLowerable {
  public var content: String
  public var spans: [TextSpan]
  public var explicitStyle: TextStyle?
  public var fontFamilyOverride: String?
  public var fontSizeOverride: Float?
  public var weightOverride: FontWeight?
  public var fontStyleOverride: FontStyle?
  public var colorOverride: Color?
  public var alignmentOverride: TextAlignment?
  public var maxLinesOverride: Int?
  public var underlineOverride: Bool?
  public var strikethroughOverride: Bool?
  public let provenance: SourceProvenance

  public init(
    _ content: String,
    style: TextStyle? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.content = content
    self.spans = []
    self.explicitStyle = style
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  internal init(
    content: String,
    spans: [TextSpan],
    explicitStyle: TextStyle?,
    fontFamilyOverride: String?,
    alignmentOverride: TextAlignment?,
    maxLinesOverride: Int?,
    provenance: SourceProvenance
  ) {
    self.content = content
    self.spans = spans
    self.explicitStyle = explicitStyle
    self.fontFamilyOverride = fontFamilyOverride
    self.alignmentOverride = alignmentOverride
    self.maxLinesOverride = maxLinesOverride
    self.provenance = provenance
  }

  public func font(_ style: TextStyle) -> Text {
    var copy = self
    copy.explicitStyle = style
    return copy
  }

  public func fontFamily(_ family: String) -> Text {
    var copy = self
    copy.fontFamilyOverride = family
    return copy
  }

  public func textAlignment(_ alignment: TextAlignment) -> Text {
    var copy = self
    copy.alignmentOverride = alignment
    return copy
  }

  public func maxLines(_ count: Int?) -> Text {
    var copy = self
    copy.maxLinesOverride = count
    return copy
  }

  public func underline(_ enabled: Bool = true) -> Text {
    var copy = self
    copy.underlineOverride = enabled
    return copy
  }

  public func strikethrough(_ enabled: Bool = true) -> Text {
    var copy = self
    copy.strikethroughOverride = enabled
    return copy
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.role = .text
    base.label = content
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let resolvedStyle = resolveTextStyle(theme: session.environment.theme, patch: merged)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: (content, resolvedStyle),
        textSpans: spans,
        provenance: provenance
      )
    ]
  }

  private func resolveTextStyle(theme: Theme, patch: StylePatch) -> TextStyle {
    var style = explicitStyle ?? theme.typography.body
    if let fontFamilyOverride { style.fontFamily = fontFamilyOverride }
    if let fontSizeOverride { style.fontSize = fontSizeOverride }
    if let weightOverride { style.weight = weightOverride }
    if let fontStyleOverride { style.style = fontStyleOverride }
    if let colorOverride { style.color = colorOverride }
    if let alignmentOverride { style.alignment = alignmentOverride }
    if let maxLinesOverride { style.maxLines = maxLinesOverride }
    if let underlineOverride { style.underline = underlineOverride }
    if let strikethroughOverride { style.strikethrough = strikethroughOverride }
    if let patchColor = patch.textColor { style.color = patchColor }
    if let patchSize = patch.fontSize { style.fontSize = patchSize }
    if let patchWeight = patch.fontWeight { style.weight = patchWeight }
    return style
  }
}

/// Flexible layout spacer expanding along its parent stack's main axis.
public struct Spacer: PrimitiveView, Equatable, ViewLowerable {
  public let minLength: Float
  public let provenance: SourceProvenance

  public init(
    minLength: Float = 0,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.minLength = minLength.isFinite ? max(minLength, 0) : 0
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.flexGrow = 1
    base.layout.flexShrink = 1
    if minLength > 0 {
      base.layout.minWidth = .points(minLength)
      base.layout.minHeight = .points(minLength)
    }
    base.role = .generic
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: nil,
        provenance: provenance
      )
    ]
  }
}

/// Visual separator rule supporting horizontal and vertical orientations.
public struct Divider: PrimitiveView, Equatable, ViewLowerable {
  @frozen
  public enum Orientation: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
    case horizontal = 0
    case vertical = 1
  }

  public let orientation: Orientation
  public let thickness: Float
  public let color: Color?
  public let provenance: SourceProvenance

  public init(
    orientation: Orientation = .horizontal,
    thickness: Float = 1.0,
    color: Color? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.orientation = orientation
    self.thickness = thickness.isFinite ? max(thickness, 0.5) : 1.0
    self.color = color
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.visual.background = color ?? session.environment.theme.palette.border
    base.layout.alignSelf = .stretch
    switch orientation {
    case .horizontal:
      base.layout.height = .points(thickness)
    case .vertical:
      base.layout.width = .points(thickness)
    }
    base.role = .separator
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: nil,
        provenance: provenance
      )
    ]
  }
}

/// Scrollable viewport container wired to `@RenderActor`'s inertial `ScrollPhysics`.
public struct ScrollView<Content: View>: PrimitiveView, ViewLowerable {
  public let axisLock: ScrollAxisLock
  public let clipToBounds: Bool
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    axisLock: ScrollAxisLock = .vertical,
    clipToBounds: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.axisLock = axisLock
    self.clipToBounds = clipToBounds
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
    base.layout.direction = axisLock == .horizontal ? .row : .column
    base.visual.clipToBounds = clipToBounds
    base.scrollEnabled = true
    base.scrollAxisLock = axisLock
    base.role = .scrollView
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    session.activeScrollContainerStack.append((nodeID: nodePath.nodeID, key: merged.id))
    defer { _ = session.activeScrollContainerStack.popLast() }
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

/// Anchored floating or modal overlay layer matching `SerenaHost.OverlaySpec`.
public struct OverlayView<Content: View>: PrimitiveView, ViewLowerable {
  public let spec: OverlaySpec
  public let isModal: Bool
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    spec: OverlaySpec = .floatingHUD,
    isModal: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.spec = spec
    self.isModal = isModal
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
    base.layout.position = .absolute
    base.layout.insets = PositionInsets(
      top: spec.anchors.contains(.top) ? 0 : nil,
      right: spec.anchors.contains(.right) ? 0 : nil,
      bottom: spec.anchors.contains(.bottom) ? 0 : nil,
      left: spec.anchors.contains(.left) ? 0 : nil
    )
    base.visual.cornerRadius = spec.cornerRadius
    base.visual.layerIsolation = true
    base.modal = isModal
    base.role = isModal ? .dialog : .group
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
