public import SerenaCore

/// Custom 2D GPU canvas primitive emitted directly into Serena's instanced uber-quad buffer
/// without intermediate CPU path rasterization or texture uploads.
@frozen
public enum CanvasPrimitive: BitwiseCopyable, Sendable, Equatable {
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
}
