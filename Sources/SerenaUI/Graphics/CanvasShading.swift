public import SerenaCore
internal import SerenaRuntime

extension GraphicsContext {
  /// Paint in the local coordinate system of the operation.
  public struct Shading: Sendable, Equatable, Hashable {
    private let resolved: ResolvedShapeStyle
    private let relative: Bool

    public var color: Color { resolved.primaryColor }

    internal init(_ style: ResolvedShapeStyle, relative: Bool = true) {
      self.resolved = style
      self.relative = relative
    }

    public init(color: Color) {
      self.init(.color(color))
    }

    public static func color(_ color: Color) -> Self {
      Self(color: color)
    }

    @AppActor
    public static func style<S: ShapeStyle>(_ style: S) -> Self {
      Self(style.resolve(in: EnvironmentValues.current))
    }

    public static func linearGradient(
      _ gradient: Gradient, startPoint: SIMD2<Float>, endPoint: SIMD2<Float>
    ) -> Self {
      Self(
        .gradient(.linear(stops: gradient.runtimeStops, start: startPoint, end: endPoint)),
        relative: false)
    }

    public static func radialGradient(
      _ gradient: Gradient, center: SIMD2<Float>, startRadius: Float, endRadius: Float
    ) -> Self {
      Self(
        .gradient(
          .radialStops(
            stops: gradient.runtimeStops, center: center,
            startRadius: startRadius, endRadius: endRadius)),
        relative: false)
    }

    public static func conicGradient(
      _ gradient: Gradient, center: SIMD2<Float>, angle: Angle = .zero
    ) -> Self {
      let start = Float(angle.radians.truncatingRemainder(dividingBy: 2 * .pi))
      return Self(
        .gradient(
          .angular(
            stops: gradient.runtimeStops, center: center, startAngle: start,
            endAngle: start + 2 * .pi)),
        relative: false)
    }
  }
}

extension GraphicsContext.Shading {
  internal func gradient(
    transform: GraphicsContext.Transform, bounds: [PathTessellator.FlattenedSubpath]
  ) -> CanvasGradient? {
    guard case .gradient(let paint) = resolved, let inverse = transform.matrix.inverse else {
      return nil
    }
    var origin = SIMD2<Float>.zero
    var size = SIMD2<Float>(1, 1)
    if relative, let first = bounds.first?.points.first {
      origin = first
      var maximum = first
      for line in bounds {
        for p in line.points {
          origin = SIMD2(min(origin.x, p.x), min(origin.y, p.y))
          maximum = SIMD2(max(maximum.x, p.x), max(maximum.y, p.y))
        }
      }
      size = maximum - origin
    }
    func centered(_ p: SIMD2<Float>) -> HitTransform {
      var result = inverse
      let fallback: Float = relative ? 0.5 : 0
      result.tx -= origin.x + (p.x.isFinite ? p.x : fallback) * size.x
      result.ty -= origin.y + (p.y.isFinite ? p.y : fallback) * size.y
      return result
    }
    switch paint {
    case .linear(let stops, let start, let end):
      let direction = (end - start) * size
      let length2 = (direction * direction).sum()
      guard length2.isFinite && length2 > 0 else { return nil }
      return CanvasGradient(
        stops: stops, kind: .linear, mapping: centered(start), parameters: direction / length2)
    case .radialStops(let stops, let center, let start, let end):
      let span = end - start
      guard span.isFinite, abs(span) > 1e-6 else { return nil }
      return CanvasGradient(
        stops: stops, kind: .radial, mapping: centered(center), parameters: SIMD2(start, 1 / span))
    case .angular(let stops, let center, let start, let end):
      let span = end - start
      guard span.isFinite, abs(span) > 1e-6 else { return nil }
      let ramp =
        span > 0
        ? stops
        : stops.reversed().map {
          GradientStop(color: $0.color, location: 1 - $0.location)
        }
      return CanvasGradient(
        stops: ramp, kind: .conic, mapping: centered(center),
        parameters: SIMD2(min(start, end), max(1, 2 * Float.pi / abs(span))))
    case .vertical(let top, let bottom):
      let stops = Gradient(colors: [top, bottom]).runtimeStops
      return CanvasGradient(
        stops: stops, kind: .linear, mapping: centered(.zero),
        parameters: SIMD2(0, 1 / max(size.y, 1e-6)))
    case .radial(let inner, let outer):
      let stops = Gradient(colors: [inner, outer]).runtimeStops
      var map = centered(SIMD2(0.5, 0.5))
      let x = 2 / max(size.x, 1e-6)
      let y = 2 / max(size.y, 1e-6)
      map.a *= x
      map.c *= x
      map.tx *= x
      map.b *= y
      map.d *= y
      map.ty *= y
      return CanvasGradient(stops: stops, kind: .radial, mapping: map, parameters: SIMD2(0, 1))
    }
  }
}
