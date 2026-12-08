private import SerenaA11y
public import SerenaCore
private import SerenaLayout
public import SerenaRuntime

// MARK: - Shape Protocol & StyledShapeView

/// Declarative GPU-accelerated 2D vector shape emitting `CanvasPrimitive` records directly onto a
/// single retained node without intermediate layout boxes or CPU rasterization.
public protocol Shape: View {
  func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive]
}

extension Shape {
  @AppActor
  public var body: StyledShapeView<Self> {
    StyledShapeView(
      shape: self,
      fill: EnvironmentValues.current.theme.palette.foreground,
      stroke: .clear,
      lineWidth: 0
    )
  }

  /// Renders this shape filled with `color` via GPU `CanvasPrimitive`s with zero extra layout box.
  public func fill(_ color: Color) -> StyledShapeView<Self> {
    StyledShapeView(shape: self, fill: color, stroke: .clear)
  }

  /// Renders this shape stroked with `color` and `lineWidth` via GPU `CanvasPrimitive`s.
  public func stroke(_ color: Color, lineWidth: Float = 1) -> StyledShapeView<Self> {
    StyledShapeView(
      shape: self,
      fill: .clear,
      stroke: color,
      lineWidth: ShapeLayoutHelper.positive(lineWidth)
    )
  }
}

/// Concrete primitive view lowering any `Shape` directly into one leaf node's `canvasPrimitives`.
public struct StyledShapeView<Content: Shape>: PrimitiveView, ViewLowerable, PaintedLeafView {
  public let shape: Content
  public let fillColor: Color
  public let strokeColor: Color
  public let lineWidth: Float
  public let provenance: SourceProvenance

  public init(
    shape: Content,
    fill: Color,
    stroke: Color,
    lineWidth: Float = 0,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.shape = shape
    self.fillColor = fill
    self.strokeColor = stroke
    self.lineWidth = ShapeLayoutHelper.positive(lineWidth)
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  private init(
    shape: Content,
    fill: Color,
    stroke: Color,
    lineWidth: Float,
    provenance: SourceProvenance
  ) {
    self.shape = shape
    self.fillColor = fill
    self.strokeColor = stroke
    self.lineWidth = ShapeLayoutHelper.positive(lineWidth)
    self.provenance = provenance
  }

  /// Sets the fill color while preserving any existing stroke style on this shape.
  public func fill(_ color: Color) -> Self {
    Self(
      shape: shape, fill: color, stroke: strokeColor, lineWidth: lineWidth, provenance: provenance)
  }

  /// Sets the stroke color and width while preserving any existing fill color on this shape.
  public func stroke(_ color: Color, lineWidth: Float = 1) -> Self {
    Self(shape: shape, fill: fillColor, stroke: color, lineWidth: lineWidth, provenance: provenance)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = ShapeLayoutHelper.basePatch(
      overlay: overlayPatch,
      explicitWidth: nil,
      explicitHeight: nil,
      depth: session.containerDepth
    )
    base.role = .generic
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let resolved = ShapeLayoutHelper.resolveSize(
      merged: merged,
      nodeID: nodePath.nodeID,
      session: session
    )
    if overlayPatch?.assigned.contains(.canvasPrimitives) != true {
      merged.visual.canvasPrimitives = shape.canvasPrimitives(
        in: resolved.size,
        fill: fillColor,
        stroke: strokeColor,
        lineWidth: lineWidth
      )
    }
    var node = session.makeLeafNode(
      path: nodePath, patch: merged, text: nil, provenance: provenance)
    if let reported = resolved.reportedRect {
      node.geometryReaderReport = GeometryReaderReport(
        reportedRect: reported,
        coordinateSpaces: []
      )
    }
    return [node]
  }
}

// MARK: - Concrete Shapes

/// Axis-aligned rectangle shape with square corners.
@frozen
public struct Rectangle: Shape, BitwiseCopyable, Sendable, Equatable, Hashable {
  @inlinable
  public init() {}

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    guard ShapeLayoutHelper.isValidSize(size) else { return [] }
    return [
      .rect(
        origin: .zero,
        size: size,
        fill: fill,
        borderColor: stroke,
        borderWidth: ShapeLayoutHelper.positive(lineWidth),
        cornerRadii: .zero
      )
    ]
  }
}

/// Rectangle shape with uniform or per-corner circular radii `[tl, tr, br, bl]`.
@frozen
public struct RoundedRectangle: Shape, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let cornerRadii: SIMD4<Float>
  public var cornerRadius: Float { cornerRadii.x }

  public init(cornerRadius: Float) {
    self.cornerRadii = SIMD4(repeating: ShapeLayoutHelper.positive(cornerRadius))
  }

  public init(cornerRadii: SIMD4<Float>) {
    self.cornerRadii = ShapeLayoutHelper.positiveRadii(cornerRadii)
  }

  public init(
    topLeading: Float = 0,
    topTrailing: Float = 0,
    bottomTrailing: Float = 0,
    bottomLeading: Float = 0
  ) {
    self.init(cornerRadii: SIMD4(topLeading, topTrailing, bottomTrailing, bottomLeading))
  }

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    guard ShapeLayoutHelper.isValidSize(size) else { return [] }
    return [
      .rect(
        origin: .zero,
        size: size,
        fill: fill,
        borderColor: stroke,
        borderWidth: ShapeLayoutHelper.positive(lineWidth),
        cornerRadii: cornerRadii
      )
    ]
  }
}

/// Rectangle shape rendered using Serena's analytic GPU continuous squircle curve (negative radii).
@frozen
public struct ContinuousRoundedRectangle: Shape, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let cornerRadii: SIMD4<Float>
  public var cornerRadius: Float { cornerRadii.x }

  public init(cornerRadius: Float) {
    self.cornerRadii = SIMD4(repeating: ShapeLayoutHelper.positive(cornerRadius))
  }

  public init(cornerRadii: SIMD4<Float>) {
    self.cornerRadii = ShapeLayoutHelper.positiveRadii(cornerRadii)
  }

  public init(
    topLeading: Float = 0,
    topTrailing: Float = 0,
    bottomTrailing: Float = 0,
    bottomLeading: Float = 0
  ) {
    self.init(cornerRadii: SIMD4(topLeading, topTrailing, bottomTrailing, bottomLeading))
  }

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    guard ShapeLayoutHelper.isValidSize(size) else { return [] }
    let neg = SIMD4<Float>(-cornerRadii.x, -cornerRadii.y, -cornerRadii.z, -cornerRadii.w)
    return [
      .rect(
        origin: .zero,
        size: size,
        fill: fill,
        borderColor: stroke,
        borderWidth: ShapeLayoutHelper.positive(lineWidth),
        cornerRadii: neg
      )
    ]
  }
}

/// Centered circle inscribed inside the smaller axis of the shape's bounds.
@frozen
public struct Circle: Shape, BitwiseCopyable, Sendable, Equatable, Hashable {
  @inlinable
  public init() {}

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    let radius = min(size.x, size.y) * 0.5
    guard ShapeLayoutHelper.isValidSize(size), radius.isFinite, radius > 0 else { return [] }
    return [
      .circle(
        center: SIMD2(size.x * 0.5, size.y * 0.5),
        radius: radius,
        fill: fill,
        borderColor: stroke,
        borderWidth: ShapeLayoutHelper.positive(lineWidth)
      )
    ]
  }
}

/// Full-pill capsule shape rounded along the shorter axis of its bounds.
@frozen
public struct Capsule: Shape, BitwiseCopyable, Sendable, Equatable, Hashable {
  @inlinable
  public init() {}

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    guard ShapeLayoutHelper.isValidSize(size) else { return [] }
    return [
      .capsule(
        origin: .zero,
        size: size,
        fill: fill,
        borderColor: stroke,
        borderWidth: ShapeLayoutHelper.positive(lineWidth)
      )
    ]
  }
}

// MARK: - GraphicsContext & Canvas

/// Immediate-mode 2D drawing accumulator emitting zero-texture GPU `CanvasPrimitive`s.
public struct GraphicsContext: Sendable, Equatable {
  public var primitives: [CanvasPrimitive]

  public init(primitives: [CanvasPrimitive] = []) {
    self.primitives = primitives
  }

  public mutating func append(_ primitive: CanvasPrimitive) {
    primitives.append(primitive)
  }

  public mutating func fillRect(
    _ origin: SIMD2<Float>,
    size: SIMD2<Float>,
    color: Color,
    cornerRadius: Float = 0
  ) {
    guard ShapeLayoutHelper.isFinitePoint(origin), ShapeLayoutHelper.isValidSize(size) else {
      return
    }
    let r = cornerRadius.isFinite ? cornerRadius : 0
    primitives.append(
      .rect(origin: origin, size: size, fill: color, cornerRadii: SIMD4(repeating: r))
    )
  }

  public mutating func strokeRect(
    _ origin: SIMD2<Float>,
    size: SIMD2<Float>,
    color: Color,
    lineWidth: Float = 1,
    cornerRadius: Float = 0
  ) {
    guard ShapeLayoutHelper.isFinitePoint(origin), ShapeLayoutHelper.isValidSize(size),
      lineWidth.isFinite, lineWidth > 0
    else { return }
    let r = cornerRadius.isFinite ? cornerRadius : 0
    primitives.append(
      .rect(
        origin: origin,
        size: size,
        fill: .clear,
        borderColor: color,
        borderWidth: lineWidth,
        cornerRadii: SIMD4(repeating: r)
      )
    )
  }

  public mutating func fillCircle(center: SIMD2<Float>, radius: Float, color: Color) {
    guard ShapeLayoutHelper.isFinitePoint(center), radius.isFinite, radius > 0 else { return }
    primitives.append(.circle(center: center, radius: radius, fill: color))
  }

  public mutating func strokeCircle(
    center: SIMD2<Float>,
    radius: Float,
    color: Color,
    lineWidth: Float = 1
  ) {
    guard ShapeLayoutHelper.isFinitePoint(center), radius.isFinite, radius > 0,
      lineWidth.isFinite, lineWidth > 0
    else { return }
    primitives.append(
      .circle(
        center: center, radius: radius, fill: .clear, borderColor: color, borderWidth: lineWidth)
    )
  }

  public mutating func fillCapsule(origin: SIMD2<Float>, size: SIMD2<Float>, color: Color) {
    guard ShapeLayoutHelper.isFinitePoint(origin), ShapeLayoutHelper.isValidSize(size) else {
      return
    }
    primitives.append(.capsule(origin: origin, size: size, fill: color))
  }

  public mutating func strokeLine(
    from start: SIMD2<Float>,
    to end: SIMD2<Float>,
    width: Float = 1,
    color: Color
  ) {
    guard ShapeLayoutHelper.isFinitePoint(start), ShapeLayoutHelper.isFinitePoint(end),
      width.isFinite, width > 0
    else { return }
    primitives.append(.line(from: start, to: end, width: width, color: color))
  }

  public mutating func fillTriangle(
    _ p0: SIMD2<Float>,
    _ p1: SIMD2<Float>,
    _ p2: SIMD2<Float>,
    color: Color
  ) {
    guard ShapeLayoutHelper.isFinitePoint(p0), ShapeLayoutHelper.isFinitePoint(p1),
      ShapeLayoutHelper.isFinitePoint(p2)
    else { return }
    primitives.append(.triangle(p0: p0, p1: p1, p2: p2, fill: color))
  }
}

/// Immediate-mode GPU 2D drawing view lowering directly to a single retained node with
/// `NodeVisual.canvasPrimitives` and zero child layout nodes.
public struct Canvas: PrimitiveView, ViewLowerable {
  public let explicitWidth: Float?
  public let explicitHeight: Float?
  public let provenance: SourceProvenance
  internal let draw: @AppActor (inout GraphicsContext, SIMD2<Float>) -> Void

  public init(
    width: Float? = nil,
    height: Float? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    draw: @escaping @AppActor (inout GraphicsContext, SIMD2<Float>) -> Void
  ) {
    self.explicitWidth = width.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
    self.explicitHeight = height.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.draw = draw
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = ShapeLayoutHelper.basePatch(
      overlay: overlayPatch,
      explicitWidth: explicitWidth,
      explicitHeight: explicitHeight,
      depth: session.containerDepth
    )
    base.role = .generic
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let resolved = ShapeLayoutHelper.resolveSize(
      merged: merged,
      nodeID: nodePath.nodeID,
      session: session
    )
    if overlayPatch?.assigned.contains(.canvasPrimitives) != true {
      var ctx = GraphicsContext()
      if resolved.size.x > 0 && resolved.size.y > 0 { draw(&ctx, resolved.size) }
      merged.visual.canvasPrimitives = ctx.primitives
    }
    var node = session.makeLeafNode(
      path: nodePath, patch: merged, text: nil, provenance: provenance)
    if let reported = resolved.reportedRect {
      node.geometryReaderReport = GeometryReaderReport(
        reportedRect: reported,
        coordinateSpaces: []
      )
    }
    return [node]
  }
}

// MARK: - Internal Sizing & Sanitization Helper

private enum ShapeLayoutHelper {
  static func positive(_ value: Float) -> Float {
    (value.isFinite && value > 0) ? value : 0
  }

  static func positiveRadii(_ raw: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(Self.positive(raw.x), Self.positive(raw.y), Self.positive(raw.z), Self.positive(raw.w))
  }

  static func isFinitePoint(_ p: SIMD2<Float>) -> Bool {
    p.x.isFinite && p.y.isFinite
  }

  static func isValidSize(_ s: SIMD2<Float>) -> Bool {
    s.x.isFinite && s.y.isFinite && s.x > 0 && s.y > 0
  }

  static func basePatch(
    overlay: StylePatch?,
    explicitWidth: Float?,
    explicitHeight: Float?,
    depth: Int
  ) -> StylePatch {
    var base = StylePatch()
    if let explicitWidth { base.layout.width = .points(explicitWidth) }
    if let explicitHeight { base.layout.height = .points(explicitHeight) }
    let hasW = explicitWidth != nil || (overlay?.assigned.contains(.width) == true)
    let hasH = explicitHeight != nil || (overlay?.assigned.contains(.height) == true)
    if depth == 0 {
      if !hasW { base.layout.width = .percent(1.0) }
      if !hasH { base.layout.height = .percent(1.0) }
    } else if !hasW && !hasH {
      base.layout.flexGrow = 1
      base.layout.alignSelf = .stretch
    }
    return base
  }

  @AppActor
  static func resolveSize(
    merged: StylePatch,
    nodeID: NodeID,
    session: LoweringSession
  ) -> (size: SIMD2<Float>, reportedRect: LayoutRect?) {
    let prev = session.previousLayoutRect(for: nodeID)
    let (w, exactW) = Self.resolveAxis(
      dim: merged.layout.width,
      minDim: merged.layout.minWidth,
      prev: prev?.width,
      viewport: session.environment.viewportSize.x,
      isRoot: session.containerDepth == 0
    )
    let (h, exactH) = Self.resolveAxis(
      dim: merged.layout.height,
      minDim: merged.layout.minHeight,
      prev: prev?.height,
      viewport: session.environment.viewportSize.y,
      isRoot: session.containerDepth == 0
    )
    let size = SIMD2<Float>(max(w, 0), max(h, 0))
    let reported =
      (exactW && exactH)
      ? nil
      : LayoutRect(x: prev?.x ?? 0, y: prev?.y ?? 0, width: size.x, height: size.y)
    return (size, reported)
  }

  private static func resolveAxis(
    dim: Dimension,
    minDim: Dimension,
    prev: Float?,
    viewport: Float,
    isRoot: Bool
  ) -> (Float, Bool) {
    if case .points(let v) = dim, v.isFinite, v >= 0 { return (v, true) }
    if let prev, prev.isFinite, prev >= 0 { return (prev, false) }
    if case .points(let mv) = minDim, mv.isFinite, mv >= 0 { return (mv, false) }
    return (isRoot ? viewport : 0, false)
  }
}
