private import SerenaA11y
public import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Concentric Container Corner Environment

/// Ancestor container corner specification propagated down `EnvironmentValues` for
/// `ConcentricRectangle` concentric corner radius adaptation.
internal struct ContainerCornerStyle: BitwiseCopyable, Sendable, Equatable, Hashable {
  internal var radii: SIMD4<Float>
  internal var isContinuous: Bool

  internal static let zero = Self(radii: .zero, isContinuous: false)

  internal init(radii: SIMD4<Float>, isContinuous: Bool) {
    self.radii = SIMD4(
      radii.x.isFinite ? max(radii.x, 0) : 0,
      radii.y.isFinite ? max(radii.y, 0) : 0,
      radii.z.isFinite ? max(radii.z, 0) : 0,
      radii.w.isFinite ? max(radii.w, 0) : 0
    )
    self.isContinuous = isContinuous
  }

  internal init(signedRadii: SIMD4<Float>) {
    let continuous =
      signedRadii.x < 0 || signedRadii.y < 0 || signedRadii.z < 0 || signedRadii.w < 0
    self.init(
      radii: SIMD4(abs(signedRadii.x), abs(signedRadii.y), abs(signedRadii.z), abs(signedRadii.w)),
      isContinuous: continuous
    )
  }

  internal func inset(by padding: EdgeInsets) -> Self {
    let tl = min(max(padding.top, 0), max(padding.leading, 0))
    let tr = min(max(padding.top, 0), max(padding.trailing, 0))
    let br = min(max(padding.bottom, 0), max(padding.trailing, 0))
    let bl = min(max(padding.bottom, 0), max(padding.leading, 0))
    return Self(
      radii: SIMD4(
        max(radii.x - tl, 0),
        max(radii.y - tr, 0),
        max(radii.z - br, 0),
        max(radii.w - bl, 0)
      ),
      isContinuous: isContinuous
    )
  }
}

private struct ContainerCornerStyleKey: EnvironmentKey {
  static let defaultValue = ContainerCornerStyle.zero
}

extension EnvironmentValues {
  internal var containerCornerStyle: ContainerCornerStyle {
    get { self[ContainerCornerStyleKey.self] }
    set { self[ContainerCornerStyleKey.self] = newValue }
  }
}

// MARK: - 2D Affine Transform Modifiers

extension View {
  /// Scales rendered output and inverse hit-testing around `anchor` by `(scale.x, scale.y)`.
  public func scaleEffect(
    _ scale: SIMD2<Float>,
    anchor: UnitPoint = .center
  ) -> StyledView {
    let safeScale = SIMD2<Float>(
      scale.x.isFinite ? scale.x : 1.0,
      scale.y.isFinite ? scale.y : 1.0
    )
    let safeAnchor = SIMD2<Float>(anchor.x, anchor.y)
    let conflicts = StylePatchFields.transformGroup.union(.offsetGroup)
    return updatingStyle(barrierConflictsWith: conflicts) { patch in
      patch.visual.scale = safeScale
      patch.visual.scaleAnchor = safeAnchor
      patch.assigned.insert(.scaleEffect)
    }
  }

  /// Uniformly scales rendered output and inverse hit-testing around `anchor` by `s`.
  public func scaleEffect(
    _ s: Float,
    anchor: UnitPoint = .center
  ) -> StyledView {
    scaleEffect(SIMD2(s, s), anchor: anchor)
  }

  /// Scales rendered output and inverse hit-testing around `anchor` by `(x, y)`.
  public func scaleEffect(
    x: Float = 1,
    y: Float = 1,
    anchor: UnitPoint = .center
  ) -> StyledView {
    scaleEffect(SIMD2(x, y), anchor: anchor)
  }

  /// Rotates rendered output and inverse hit-testing around `anchor` by `angle`.
  public func rotationEffect(
    _ angle: Angle,
    anchor: UnitPoint = .center
  ) -> StyledView {
    let radians = Float(angle.radians)
    let safeRadians: Float = (radians.isFinite && radians != 0.0) ? radians : 0.0
    let safeAnchor = SIMD2<Float>(anchor.x, anchor.y)
    let conflicts = StylePatchFields.transformGroup.union(.offsetGroup)
    return updatingStyle(barrierConflictsWith: conflicts) { patch in
      patch.visual.rotationRadians = safeRadians
      patch.visual.rotationAnchor = safeAnchor
      patch.assigned.insert(.rotationEffect)
    }
  }
}

// MARK: - ClipShapeView & .clipShape

/// Container clipping `content` to any `Shape`, using the analytic SDF fast-path for `Rectangle`
/// and `RoundedRectangle` and GPU `clipShapePrimitives` for arbitrary shapes.
public struct ClipShapeView<Content: View, ClipShape: Shape>: PrimitiveView, ViewLowerable {
  public let content: Content
  public let shape: ClipShape
  public let fillStyle: FillStyle
  public let provenance: SourceProvenance

  public init(
    content: Content,
    shape: ClipShape,
    style: FillStyle = FillStyle(),
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.content = content
    self.shape = shape
    self.fillStyle = style
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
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
    base.visual.clipToBounds = true
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)

    var cornerOverride: ContainerCornerStyle?
    let isFastRect = (shape as? Rectangle)?.insetAmount == 0
    let roundedShape = (shape as? RoundedRectangle).flatMap { $0.insetAmount == 0 ? $0 : nil }
    if isFastRect {
      merged.visual.cornerRadii = .zero
      cornerOverride = .zero
    } else if let rounded = roundedShape {
      merged.visual.cornerRadii = rounded.signedRadii
      cornerOverride = ContainerCornerStyle(signedRadii: rounded.signedRadii)
    }

    var children = lowerClippedChildren(
      cornerOverride: cornerOverride,
      nodePath: nodePath,
      in: &session
    )
    BackgroundLayerView<Content, EmptyView>.adoptForegroundBounds(from: &children, into: &merged)

    var reportedRect: LayoutRect?
    if !isFastRect && roundedShape == nil {
      let resolved = ShapeLayoutHelper.resolveSize(
        merged: merged,
        nodeID: nodePath.nodeID,
        session: session
      )
      reportedRect = resolved.reportedRect
      merged.visual.clipShapePrimitives = shape.canvasPrimitives(
        in: resolved.size,
        fill: .white,
        stroke: .clear,
        lineWidth: 0
      )
    }

    var node = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: children
    )
    if let reportedRect {
      node.geometryReaderReport = GeometryReaderReport(
        reportedRect: reportedRect,
        coordinateSpaces: []
      )
    }
    return [node]
  }

  @AppActor
  private func lowerClippedChildren(
    cornerOverride: ContainerCornerStyle?,
    nodePath: StructuralPath,
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    if let cornerOverride {
      var scopedEnv = session.environment
      let shadowed = scopedEnv.setTrackingKeys(\.containerCornerStyle, to: cornerOverride)
      return session.withScopedEnvironment(
        scopedEnv,
        shadowedKeys: shadowed,
        apply: { $0.containerCornerStyle = cornerOverride },
        body: { session in
          session.withContainerDepth { session in
            session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
          }
        }
      )
    }
    return session.withContainerDepth { session in
      session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    }
  }
}

// MARK: - MaskLayerView & .mask

/// Container masking `content` using any `Mask` view lowered into `NodeDescriptor.maskDescriptor`.
public struct MaskLayerView<Content: View, Mask: View>: PrimitiveView, ViewLowerable {
  public let alignment: Alignment
  public let provenance: SourceProvenance
  public let content: Content
  public let mask: Mask

  public init(
    alignment: Alignment = .center,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    content: Content,
    @ViewBuilder mask: () -> Mask
  ) {
    self.alignment = alignment
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
    self.mask = mask()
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

    var fgChildren = session.withContainerDepth { session in
      session.lowerView(
        content,
        path: nodePath.child(tag: 0x16, value: 0),
        overlayPatch: nil
      )
    }
    BackgroundLayerView<Content, Mask>.adoptForegroundBounds(from: &fgChildren, into: &merged)
    let hintSize = ShapeLayoutHelper.resolveSize(
      merged: merged,
      nodeID: nodePath.nodeID,
      session: session
    ).size
    let savedHint = session.maskContainerSizeHint
    session.maskContainerSizeHint =
      (hintSize.x > 0 && hintSize.y > 0) ? hintSize : savedHint
    let maskChildren = session.withContainerDepth { session in
      session.lowerView(
        mask,
        path: nodePath.child(tag: 0x16, value: 1),
        overlayPatch: nil
      )
    }
    session.maskContainerSizeHint = savedHint
    let alignedMask = makeMaskAlignmentContainer(
      children: maskChildren,
      path: nodePath.child(tag: 0x16, value: 2),
      session: &session
    )
    var node = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: fgChildren
    )
    node.descriptor.maskDescriptor = [alignedMask.descriptor]
    node.maskNodes = [alignedMask]
    return [node]
  }

  @AppActor
  private func makeMaskAlignmentContainer(
    children: [LoweredNode],
    path: StructuralPath,
    session: inout LoweringSession
  ) -> LoweredNode {
    var patch = StylePatch()
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.position = .absolute
    patch.layout.insets = .all(0)
    patch.layout.alignItems = alignment.horizontal.alignItems
    patch.layout.justifyContent = alignment.vertical.justifyContent
    patch.role = .generic
    return session.makeContainerNode(
      path: path,
      patch: patch,
      provenance: provenance,
      children: children
    )
  }
}

extension View {
  /// Clips this view to the interior of `shape`.
  public func clipShape<S: Shape>(
    _ shape: S,
    style: FillStyle = FillStyle(),
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> ClipShapeView<Self, S> {
    ClipShapeView(
      content: self,
      shape: shape,
      style: style,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  /// Masks this view using the alpha output of the view tree built by `mask`.
  public func mask<Mask: View>(
    alignment: Alignment = .center,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder _ mask: () -> Mask
  ) -> MaskLayerView<Self, Mask> {
    MaskLayerView(
      alignment: alignment,
      fileID: fileID,
      line: line,
      column: column,
      content: self,
      mask: mask
    )
  }
}
