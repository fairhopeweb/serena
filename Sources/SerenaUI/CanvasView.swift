private import SerenaA11y
public import SerenaCore
public import SerenaLayout
private import SerenaRender
public import SerenaRuntime
internal import SerenaText

/// Immediate-mode 2D drawing accumulator emitting zero-texture GPU `CanvasPrimitive`s.
public struct GraphicsContext: Sendable, Equatable {
  /// Paint shading specification for `GraphicsContext.fill(_:with:)` and
  /// `stroke(_:with:lineWidth:)`.
  @frozen
  public struct Shading: BitwiseCopyable, Sendable, Equatable, Hashable {
    public let color: Color

    @inlinable
    public init(color: Color) {
      self.color = color
    }

    @inlinable
    public static func color(_ color: Color) -> Self {
      Self(color: color)
    }

    @AppActor
    public static func style<S: ShapeStyle>(_ style: S) -> Self {
      Self(color: style.resolve(in: EnvironmentValues.current).primaryColor)
    }
  }

  public var primitives: [CanvasPrimitive]
  internal let environment: EnvironmentValues
  internal let measureText: (@AppActor @Sendable (String, TextStyle) -> SIMD2<Float>)?

  public init(primitives: [CanvasPrimitive] = []) {
    self.primitives = primitives
    self.environment = EnvironmentValues()
    self.measureText = nil
  }

  internal init(
    primitives: [CanvasPrimitive] = [],
    environment: EnvironmentValues,
    measureText: (@AppActor @Sendable (String, TextStyle) -> SIMD2<Float>)? = nil
  ) {
    self.primitives = primitives
    self.environment = environment
    self.measureText = measureText
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.primitives == rhs.primitives
  }

  public mutating func append(_ primitive: CanvasPrimitive) {
    primitives.append(primitive)
  }

  // MARK: - SwiftUI-Idiomatic Path, Text, & Image Drawing

  /// Fills all contours of `path` together, implicitly closing open contours. The default
  /// rule paints nonzero winding; `FillStyle(eoFill: true)` paints odd winding instead.
  /// A fill exceeding the tessellation budget is omitted as a whole.
  public mutating func fill(
    _ path: Path,
    with shading: Shading,
    style: FillStyle = FillStyle()
  ) {
    guard shading.color.alpha > 0, !path.isEmpty else { return }
    let emitted = PathTessellator.tessellate(
      elements: path.elements,
      fill: shading.color,
      stroke: .clear,
      lineWidth: 0,
      style: style
    )
    primitives.append(contentsOf: emitted)
  }

  /// Strokes `path` using `shading` and `lineWidth`, emitting GPU `CanvasPrimitive.line` segments.
  public mutating func stroke(
    _ path: Path,
    with shading: Shading,
    lineWidth: Float = 1
  ) {
    let safeWidth = ShapeLayoutHelper.positive(lineWidth)
    guard shading.color.alpha > 0, safeWidth > 0, !path.isEmpty else { return }
    let emitted = PathTessellator.tessellate(
      elements: path.elements,
      fill: .clear,
      stroke: shading.color,
      lineWidth: safeWidth
    )
    primitives.append(contentsOf: emitted)
  }

  /// Draws `text` at `point` aligned by `anchor` directly via GPU `CanvasPrimitive.text`.
  @AppActor
  public mutating func draw(
    _ text: Text,
    at point: SIMD2<Float>,
    anchor: UnitPoint = .center
  ) {
    guard ShapeLayoutHelper.isFinitePoint(point), !text.content.isEmpty else { return }
    let style = text.resolveTextStyle(environment: environment, patch: StylePatch())
    var origin = point
    if anchor.x != 0 || anchor.y != 0 {
      let measured =
        measureText?(text.content, style)
        ?? Self.fallbackTextSize(text.content, style: style)
      origin.x -= anchor.x * measured.x
      origin.y -= anchor.y * measured.y
    }
    guard ShapeLayoutHelper.isFinitePoint(origin) else { return }
    primitives.append(.text(text.content, style: style, origin: origin, maxWidth: nil))
  }

  /// Draws `image` stretched/fitted into `rect` directly via GPU `CanvasPrimitive.image`.
  @AppActor
  public mutating func draw(_ image: Image, in rect: LayoutRect) {
    guard rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite,
      rect.width > 0 && rect.height > 0,
      let nodeImage = resolveNodeImage(image)
    else { return }
    primitives.append(.image(nodeImage, rect: rect))
  }

  /// Draws `image` at its intrinsic size anchored around `point` via GPU `CanvasPrimitive.image`.
  @AppActor
  public mutating func draw(
    _ image: Image,
    at point: SIMD2<Float>,
    anchor: UnitPoint = .center
  ) {
    guard ShapeLayoutHelper.isFinitePoint(point),
      let nodeImage = resolveNodeImage(image)
    else { return }
    let size =
      image.intrinsicDisplaySize
      ?? SIMD2(Float(image.framebuffer.width), Float(image.framebuffer.height))
    guard ShapeLayoutHelper.isValidSize(size) else { return }
    let origin = SIMD2<Float>(
      point.x - anchor.x * size.x,
      point.y - anchor.y * size.y
    )
    guard ShapeLayoutHelper.isFinitePoint(origin) else { return }
    primitives.append(
      .image(nodeImage, rect: LayoutRect(x: origin.x, y: origin.y, width: size.x, height: size.y))
    )
  }

  // MARK: - Direct Fast Primitive Helpers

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

  @AppActor
  private func resolveNodeImage(_ image: Image) -> NodeImage? {
    let fb = image.framebuffer
    guard fb.width > 0 && fb.height > 0 else { return nil }
    let resolvedTint: Color?
    if let tint = image.tint {
      resolvedTint = tint
    } else if image.renderingMode == .template {
      resolvedTint =
        environment.foregroundStyle?.resolve(in: environment).primaryColor
        ?? environment.theme.palette.foreground
    } else {
      resolvedTint = nil
    }
    return NodeImage(
      key: image.key,
      framebuffer: fb,
      contentMode: image.contentMode,
      tint: resolvedTint,
      nearest: image.nearest
    )
  }

  private static func fallbackTextSize(_ text: String, style: TextStyle) -> SIMD2<Float> {
    let lineHeight = style.fontSize * style.lineHeightMultiple
    let approxWidth = Float(text.count) * style.fontSize * 0.56
    return SIMD2(max(approxWidth, 0), max(lineHeight, 0))
  }
}

/// Immediate-mode GPU 2D drawing view sized via `.frame(...)` and lowering directly to a single
/// retained node with `NodeVisual.canvasPrimitives` and zero child layout nodes.
public struct Canvas: PrimitiveView, ViewLowerable, PaintedLeafView {
  internal let provenance: SourceProvenance
  internal let renderer: @AppActor (inout GraphicsContext, SIMD2<Float>) -> Void

  public init(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    renderer: @escaping @AppActor (inout GraphicsContext, SIMD2<Float>) -> Void
  ) {
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.renderer = renderer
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
      let cache = session.cache
      var ctx = GraphicsContext(
        environment: session.environment,
        measureText: { text, style in cache.measureCanvasText(text, style: style) }
      )
      if resolved.size.x > 0 && resolved.size.y > 0 {
        renderer(&ctx, resolved.size)
      }
      merged.visual.canvasPrimitives = ctx.primitives
    }
    var node = session.makeLeafNode(
      path: nodePath,
      patch: merged,
      text: nil,
      provenance: provenance
    )
    if let reported = resolved.reportedRect {
      node.geometryReaderReport = GeometryReaderReport(
        reportedRect: reported,
        coordinateSpaces: []
      )
    }
    return [node]
  }
}
