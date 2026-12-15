internal import SerenaCore
public import SerenaLayout

/// Shapes whose contours must be flattened in destination coordinates, including trims.
internal protocol PathBackedShape {}
extension Path: PathBackedShape {}
extension TrimmedShape: PathBackedShape {}

/// Trims by accumulated arc length in the final layout bounds.
public struct TrimmedShape<Content: Shape>: Shape {
  let content: Content
  let start: Double
  let end: Double

  public func path(in rect: LayoutRect) -> Path {
    content.path(in: rect).trimmedPath(from: start, to: end)
  }
}

extension Path {
  public func path(in rect: LayoutRect) -> Path { self }
}

private func insetRect(_ rect: LayoutRect, by amount: Float) -> LayoutRect {
  LayoutRect(
    x: rect.x + amount, y: rect.y + amount,
    width: rect.width - 2 * amount, height: rect.height - 2 * amount)
}

extension Rectangle {
  public func path(in rect: LayoutRect) -> Path {
    Path(insetRect(rect, by: insetAmount))
  }
}

extension Circle {
  public func path(in rect: LayoutRect) -> Path {
    let diameter = min(rect.width, rect.height)
    let square = LayoutRect(
      x: rect.x + (rect.width - diameter) / 2, y: rect.y + (rect.height - diameter) / 2,
      width: diameter, height: diameter)
    return Path(ellipseIn: insetRect(square, by: insetAmount))
  }
}

extension Ellipse {
  public func path(in rect: LayoutRect) -> Path {
    Path(ellipseIn: insetRect(rect, by: insetAmount))
  }
}

extension Capsule {
  public func path(in rect: LayoutRect) -> Path {
    let bounds = insetRect(rect, by: insetAmount)
    return Path(
      roundedRect: bounds, cornerRadius: min(bounds.width, bounds.height) / 2, style: style)
  }
}

extension ConcentricRectangle {
  public func path(in rect: LayoutRect) -> Path {
    Path(bounds: insetRect(rect, by: insetAmount), signedRadii: signedRadii)
  }
}

extension RoundedRectangle {
  public func path(in rect: LayoutRect) -> Path {
    Path(bounds: insetRect(rect, by: insetAmount), signedRadii: signedRadii)
  }
}

extension Path {
  internal init(
    bounds rect: LayoutRect, signedRadii: SIMD4<Float>, axisScale: SIMD2<Float> = SIMD2(1, 1)
  ) {
    self.init()
    let half = min(rect.width, rect.height) / 2
    guard half.isFinite, half > 0 else { return }
    let minX = rect.x
    let maxX = rect.x + rect.width
    let minY = rect.y
    let maxY = rect.y + rect.height
    let corners = [
      SIMD2(minX, minY), SIMD2(maxX, minY), SIMD2(maxX, maxY), SIMD2(minX, maxY),
    ]
    let axes: [SIMD2<Float>] = [SIMD2(0, -1), SIMD2(1, 0), SIMD2(0, 1), SIMD2(-1, 0)]
    for i in 0..<4 {
      let r = min(abs(signedRadii[i]), half)
      if signedRadii[i] < 0, r > 0 {
        let incoming = axes[i]
        let outgoing = axes[(i + 1) % 4]
        let extent = axisScale * (r * ContinuousCorner.extent)
        let size = SIMD2(rect.width, rect.height)
        let start = Self.startAngle(half: size * 0.5, extent: extent, axis: incoming)
        let end = Float.pi / 2 - Self.startAngle(half: size * 0.5, extent: extent, axis: outgoing)
        continuousArc(
          at: corners[i], incoming: incoming * extent, outgoing: outgoing * extent,
          start: start, end: end)
        continue
      }
      let k: Float = 0.55228475
      let a = axes[i] * r
      let b = axes[(i + 1) % 4] * r
      let corner = corners[i]
      addLine(to: corner - a)
      if r > 0 {
        addCurve(
          to: corner + b, control1: corner - a * (1 - k), control2: corner + b * (1 - k))
      }
    }
    closeSubpath()
  }

  /// A capsule's adjacent corner fields meet at a midline before the tangent is reached.
  /// Solve that intersection so no arc extends into a neighbouring corner's quadrant.
  private static func startAngle(
    half: SIMD2<Float>, extent: SIMD2<Float>, axis: SIMD2<Float>
  ) -> Float {
    let lane = axis.x != 0 ? 0 : 1
    let target = 1 - half[lane] / extent[lane]
    guard target > 0 else { return 0 }
    var a: Float = 0
    var b = Float.pi / 4
    for _ in 0..<24 {
      let theta = (a + b) * 0.5
      if ContinuousCorner.radius(at: theta) * SerenaMath.sin(theta) < target {
        a = theta
      } else {
        b = theta
      }
    }
    return (a + b) * 0.5
  }

  /// Interpolate the zero set of the analytic SDF with short cubic Hermite segments.
  private mutating func continuousArc(
    at corner: SIMD2<Float>, incoming a: SIMD2<Float>, outgoing b: SIMD2<Float>,
    start: Float, end: Float
  ) {
    func local(_ theta: Float) -> SIMD2<Float> {
      let r = ContinuousCorner.radius(at: theta)
      let x = max(0, 1 - r * SerenaMath.sin(theta))
      let y = max(0, 1 - r * SerenaMath.cos(theta))
      return b * y - a * x
    }
    let step = (end - start) / 12
    func tangent(_ theta: Float) -> SIMD2<Float> {
      let h = min(0.001, step / 8)
      return (local(theta + h) - local(theta - h)) * (step / (6 * h))
    }
    var p = local(start)
    var v = tangent(start)
    addLine(to: corner + p)
    for i in 1...12 {
      let t = start + Float(i) * step
      let q = local(t)
      let w = tangent(t)
      addCurve(to: corner + q, control1: corner + p + v, control2: corner + q - w)
      p = q
      v = w
    }
  }
}
