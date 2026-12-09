public import SerenaCore
public import SerenaLayout
public import SerenaText

/// Custom 2D GPU canvas primitive emitted directly into Serena's instanced uber-quad buffer.
public enum CanvasPrimitive: Sendable, Equatable {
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
    borderWidth: Float = 0
  )
  case line(
    from: SIMD2<Float>,
    to: SIMD2<Float>,
    width: Float,
    color: Color
  )
  case triangle(
    p0: SIMD2<Float>,
    p1: SIMD2<Float>,
    p2: SIMD2<Float>,
    fill: Color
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
