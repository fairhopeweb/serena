private import SerenaA11y
public import SerenaCore
public import SerenaLayout
internal import SerenaMotion
public import SerenaRuntime

// MARK: - RoundedCornerStyle, Shape, & InsettableShape

/// Corner curvature style for `RoundedRectangle` and `Path.addRoundedRect`.
@frozen
public enum RoundedCornerStyle:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case circular = 0
  case continuous = 1
}

/// Declarative GPU-accelerated 2D vector shape emitting `CanvasPrimitive` records directly onto a
/// single retained node without intermediate layout boxes or CPU rasterization.
public protocol Shape: View {
  /// Geometry in the supplied local bounds, used for trimming, dashes and clipping.
  func path(in rect: LayoutRect) -> Path

  func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive]
}

/// A `Shape` that can be inset inward to render interior borders via `.strokeBorder(_:lineWidth:)`.
public protocol InsettableShape: Shape {
  associatedtype InsetShape: InsettableShape
  func inset(by amount: Float) -> InsetShape
}

extension Shape {
  public func canvasPrimitives(
    in size: SIMD2<Float>, fill: Color, stroke: Color, lineWidth: Float
  ) -> [CanvasPrimitive] {
    let path = path(in: LayoutRect(x: 0, y: 0, width: size.x, height: size.y))
    return path.canvasPrimitives(in: size, fill: fill, stroke: stroke, lineWidth: lineWidth)
  }

  public func trim(from start: Double = 0, to end: Double = 1) -> TrimmedShape<Self> {
    TrimmedShape(content: self, start: start, end: end)
  }

  public func stroke<S: ShapeStyle>(_ content: S, style: StrokeStyle) -> StyledShapeView<Self> {
    StyledShapeView(
      shape: self, fill: Color.clear, stroke: content, lineWidth: style.lineWidth,
      outline: style)
  }

  public func stroke(style: StrokeStyle) -> StyledShapeView<Self> {
    stroke(HierarchicalShapeStyle.primary, style: style)
  }

  @AppActor
  public var body: StyledShapeView<Self> {
    StyledShapeView(
      shape: self,
      fill: HierarchicalShapeStyle.primary,
      stroke: Color.clear,
      lineWidth: 0
    )
  }

  /// Renders this shape filled with `style` via GPU primitives with zero extra layout box.
  public func fill<S: ShapeStyle>(_ style: S) -> StyledShapeView<Self> {
    StyledShapeView(shape: self, fill: style, stroke: Color.clear)
  }

  /// Renders this shape stroked with `style` and `lineWidth` via GPU primitives.
  public func stroke<S: ShapeStyle>(_ style: S, lineWidth: Float = 1) -> StyledShapeView<Self> {
    StyledShapeView(
      shape: self,
      fill: Color.clear,
      stroke: style,
      lineWidth: ShapeLayoutHelper.positive(lineWidth)
    )
  }

  /// Renders this shape stroked with `.primary` foreground style and `lineWidth`.
  public func stroke(lineWidth: Float = 1) -> StyledShapeView<Self> {
    stroke(HierarchicalShapeStyle.primary, lineWidth: lineWidth)
  }
}

extension InsettableShape {
  /// Renders an interior stroke of `lineWidth` inset by half the stroke width so it never overflows
  /// the shape's bounds.
  public func strokeBorder<S: ShapeStyle>(
    _ content: S,
    lineWidth: Float = 1
  ) -> StyledShapeView<InsetShape> {
    let safeWidth = ShapeLayoutHelper.positive(lineWidth)
    return inset(by: safeWidth * 0.5).stroke(content, lineWidth: safeWidth)
  }

  /// Renders an interior `.primary` stroke of `lineWidth`.
  public func strokeBorder(lineWidth: Float = 1) -> StyledShapeView<InsetShape> {
    strokeBorder(HierarchicalShapeStyle.primary, lineWidth: lineWidth)
  }
}

/// Concrete primitive view lowering any `Shape` directly into one leaf node's `canvasPrimitives`.
public struct StyledShapeView<Content: Shape>: PrimitiveView, ViewLowerable, PaintedLeafView {
  private let shape: Content
  private let fillStyle: AnyShapeStyle
  private let strokeStyle: AnyShapeStyle
  private let outline: StrokeStyle?
  private let lineWidth: Float
  private let provenance: SourceProvenance

  fileprivate init<F: ShapeStyle, S: ShapeStyle>(
    shape: Content,
    fill: F,
    stroke: S,
    lineWidth: Float = 0,
    outline: StrokeStyle? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.shape = shape
    self.fillStyle = AnyShapeStyle(fill)
    self.strokeStyle = AnyShapeStyle(stroke)
    self.lineWidth = ShapeLayoutHelper.positive(lineWidth)
    self.outline = outline
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  private init(
    shape: Content,
    fillStyle: AnyShapeStyle,
    strokeStyle: AnyShapeStyle,
    lineWidth: Float,
    outline: StrokeStyle? = nil,
    provenance: SourceProvenance
  ) {
    self.shape = shape
    self.fillStyle = fillStyle
    self.strokeStyle = strokeStyle
    self.lineWidth = ShapeLayoutHelper.positive(lineWidth)
    self.outline = outline
    self.provenance = provenance
  }

  /// Sets the fill style while preserving any existing stroke style on this shape.
  public func fill<S: ShapeStyle>(_ style: S) -> Self {
    Self(
      shape: shape,
      fillStyle: AnyShapeStyle(style),
      strokeStyle: strokeStyle,
      lineWidth: lineWidth,
      outline: outline,
      provenance: provenance
    )
  }

  public func stroke<S: ShapeStyle>(_ content: S, style: StrokeStyle) -> Self {
    Self(
      shape: shape, fillStyle: fillStyle, strokeStyle: AnyShapeStyle(content),
      lineWidth: style.lineWidth, outline: style, provenance: provenance)
  }

  /// Sets the stroke style and width while preserving any existing fill style on this shape.
  public func stroke<S: ShapeStyle>(_ style: S, lineWidth: Float = 1) -> Self {
    Self(
      shape: shape,
      fillStyle: fillStyle,
      strokeStyle: AnyShapeStyle(style),
      lineWidth: lineWidth,
      provenance: provenance
    )
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = ShapeLayoutHelper.basePatch(overlay: overlayPatch, depth: session.containerDepth)
    base.role = .generic
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let resolved = ShapeLayoutHelper.resolveSize(
      merged: merged,
      nodeID: nodePath.nodeID,
      session: session
    )
    if overlayPatch?.assigned.contains(.canvasPrimitives) != true {
      let paint = ShapePaint(
        fill: fillStyle.resolve(in: session.environment),
        stroke: strokeStyle.resolve(in: session.environment),
        size: resolved.size, scale: session.scale, lineWidth: lineWidth, outline: outline,
        animatesDashes: merged.loopSpecs.contains { $0.property == .lineDashPhase }
      )
      paint.apply(shape, to: &merged.visual)
      if let animated = shape as? any Shape & Animatable {
        merged.visual.canvasAnimation = animated.animation(paint)
      }
    }
    var node = session.makeLeafNode(
      path: nodePath,
      patch: merged,
      text: nil,
      provenance: provenance
    )
    node.geometryReaderReport = resolved.report
    return [node]
  }
}

/// The target and all intermediate samples use identical fill, stroke and clipping paths.
internal struct ShapePaint: Sendable {
  let fill: ResolvedShapeStyle
  let stroke: ResolvedShapeStyle
  let size: SIMD2<Float>
  let scale: Float
  let lineWidth: Float
  let outline: StrokeStyle?
  let animatesDashes: Bool

  func apply(_ shape: some Shape, to visual: inout NodeVisual) {
    let gradientStroke: Bool = if case .gradient = stroke { true } else { false }
    if outline != nil || gradientStroke || (shape is any PathBackedShape && lineWidth > 0) {
      let path = shape.path(in: LayoutRect(x: 0, y: 0, width: size.x, height: size.y))
      var ctx = GraphicsContext()
      ctx.displayScale = scale
      ctx.animatesDashes = animatesDashes
      if case .material(let tint, let sigma) = fill {
        visual.background = tint
        visual.backdropBlurSigma = sigma
        applyGradientClip(shape, stroke: .clear, to: &visual)
      } else {
        ctx.fill(path, with: .init(fill))
      }
      ctx.stroke(
        path, with: .init(stroke), style: outline ?? StrokeStyle(lineWidth: lineWidth))
      visual.canvasPrimitives = ctx.primitives
      return
    }
    let strokeColor = stroke.primaryColor
    switch fill {
    case .color(let color):
      visual.canvasPrimitives = shape.canvasPrimitives(
        in: size,
        fill: color,
        stroke: strokeColor,
        lineWidth: lineWidth
      )
    case .gradient(let gradient):
      visual.gradient = gradient
      applyGradientClip(shape, stroke: strokeColor, to: &visual)
    case .material(let tint, let blurSigma):
      visual.background = tint
      visual.backdropBlurSigma = blurSigma
      applyGradientClip(shape, stroke: strokeColor, to: &visual)
    }
  }

  private func applyGradientClip(
    _ shape: some Shape,
    stroke: Color,
    to visual: inout NodeVisual
  ) {
    if let rounded = shape as? RoundedRectangle, rounded.insetAmount == 0 {
      visual.cornerRadii = rounded.signedRadii
      visual.clipToBounds = true
    } else if let rect = shape as? Rectangle, rect.insetAmount == 0 {
      visual.clipToBounds = true
    } else {
      visual.clipShapePrimitives = shape.canvasPrimitives(
        in: size,
        fill: .white,
        stroke: .clear,
        lineWidth: 0
      )
    }
    if stroke.alpha > 0 && lineWidth > 0 {
      visual.canvasPrimitives = shape.canvasPrimitives(
        in: size,
        fill: .clear,
        stroke: stroke,
        lineWidth: lineWidth
      )
    }
  }
}

// MARK: - Internal Sizing & Sanitization Helper

internal enum ShapeLayoutHelper {
  internal static func positive(_ value: Float) -> Float {
    (value.isFinite && value > 0) ? value : 0
  }

  internal static func positiveRadii(_ raw: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(positive(raw.x), positive(raw.y), positive(raw.z), positive(raw.w))
  }

  internal static func isFinitePoint(_ p: SIMD2<Float>) -> Bool {
    p.x.isFinite && p.y.isFinite
  }

  internal static func isValidSize(_ s: SIMD2<Float>) -> Bool {
    s.x.isFinite && s.y.isFinite && s.x > 0 && s.y > 0
  }

  internal static func insetBounds(
    size: SIMD2<Float>,
    inset: Float
  ) -> (origin: SIMD2<Float>, size: SIMD2<Float>)? {
    guard isValidSize(size), inset.isFinite else { return nil }
    let w = size.x - inset * 2.0
    let h = size.y - inset * 2.0
    guard w.isFinite && h.isFinite && w > 0 && h > 0 else { return nil }
    return (SIMD2(inset, inset), SIMD2(w, h))
  }

  internal static func basePatch(overlay: StylePatch?, depth: Int) -> StylePatch {
    var base = StylePatch()
    let hasW = overlay?.assigned.contains(.width) == true
    let hasH = overlay?.assigned.contains(.height) == true
    if depth == 0 {
      if !hasW { base.layout.width = .percent(1.0) }
      if !hasH { base.layout.height = .percent(1.0) }
    } else if !hasW && !hasH {
      base.layout.flexGrow = 1
      base.layout.alignSelf = .stretch
    }
    return base
  }

  /// Paths and drawing closures consume local sizes. A scroll changes the visual origin
  /// without changing the drawing, and a fixed dimension needs no layout feedback.
  internal struct ResolvedSize {
    let size: SIMD2<Float>
    let measuredAxes: Axis.Set

    var report: GeometryReaderReport? {
      guard !measuredAxes.isEmpty else { return nil }
      return GeometryReaderReport(
        reportedRect: LayoutRect(x: 0, y: 0, width: size.x, height: size.y),
        coordinateSpaces: [], checkedAxes: measuredAxes
      )
    }
  }

  @AppActor
  internal static func resolveSize(
    merged: StylePatch,
    nodeID: NodeID,
    session: LoweringSession
  ) -> ResolvedSize {
    let prev = session.previousLayoutRect(for: nodeID)
    let (w, exactW) = resolveAxis(
      dim: merged.layout.width,
      minDim: merged.layout.minWidth,
      prev: prev?.width,
      hint: session.maskContainerSizeHint?.x,
      viewport: session.environment.viewportSize.x,
      isRoot: session.containerDepth == 0
    )
    let (h, exactH) = resolveAxis(
      dim: merged.layout.height,
      minDim: merged.layout.minHeight,
      prev: prev?.height,
      hint: session.maskContainerSizeHint?.y,
      viewport: session.environment.viewportSize.y,
      isRoot: session.containerDepth == 0
    )
    let size = SIMD2<Float>(max(w, 0), max(h, 0))
    var measuredAxes: Axis.Set = []
    if !exactW { measuredAxes.insert(.horizontal) }
    if !exactH { measuredAxes.insert(.vertical) }
    return ResolvedSize(size: size, measuredAxes: measuredAxes)
  }

  private static func resolveAxis(
    dim: Dimension,
    minDim: Dimension,
    prev: Float?,
    hint: Float?,
    viewport: Float,
    isRoot: Bool
  ) -> (Float, Bool) {
    if case .points(let v) = dim, v.isFinite, v >= 0 { return (v, true) }
    if let prev, prev.isFinite, prev >= 0 { return (prev, false) }
    if let hint, hint.isFinite, hint > 0 { return (hint, false) }
    if case .points(let mv) = minDim, mv.isFinite, mv >= 0 { return (mv, false) }
    return (isRoot ? viewport : 0, false)
  }
}
