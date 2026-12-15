public import SerenaCore
public import SerenaLayout
public import SerenaText

/// Custom 2D GPU canvas primitive emitted directly into Serena's instanced uber-quad buffer.
public enum CanvasPrimitive: Sendable, Equatable {
  /// Scoped graphics state, gradient paint or a render-clock stroke.
  case drawing(CanvasDrawing)
  case rect(
    origin: SIMD2<Float>,
    size: SIMD2<Float>,
    fill: Color,
    borderColor: Color = .clear,
    borderWidth: Float = 0,
    cornerRadii: SIMD4<Float> = .zero
  )
  case circle(
    center: SIMD2<Float>,
    radius: Float,
    fill: Color,
    borderColor: Color = .clear,
    borderWidth: Float = 0
  )
  case capsule(
    origin: SIMD2<Float>,
    size: SIMD2<Float>,
    fill: Color,
    borderColor: Color = .clear,
    borderWidth: Float = 0,
    continuous: Bool = false
  )
  case line(
    from: SIMD2<Float>,
    to: SIMD2<Float>,
    width: Float,
    color: Color
  )
  /// Bit i softens the edge from vertex i to its successor. For a trapezoid split
  /// into triangles, `fourth` completes the base through vertex 2. Both
  /// triangles then evaluate the same four boundaries and share a hard diagonal.
  case triangle(
    p0: SIMD2<Float>,
    p1: SIMD2<Float>,
    p2: SIMD2<Float>,
    fill: Color,
    aaEdgeMask: UInt32 = 7,
    fourth: SIMD2<Float>? = nil
  )
  case text(
    String,
    style: TextStyle,
    origin: SIMD2<Float>,
    maxWidth: Float? = nil
  )
  case image(
    NodeImage,
    rect: LayoutRect
  )
}
