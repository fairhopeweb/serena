public import SerenaCore
public import SerenaLayout
public import SerenaRuntime

/// Winding and antialiasing policy used when filling or clipping vector shapes.
@frozen
public struct FillStyle: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var isEOFilled: Bool
  public var antialiased: Bool

  @inlinable
  public init(eoFill: Bool = false, antialiased: Bool = true) {
    self.isEOFilled = eoFill
    self.antialiased = antialiased
  }
}

/// Declarative 2D vector path supporting line segments, quadratic/cubic Bézier curves, arcs,
/// rectangles, rounded rectangles, and ellipses, tessellated directly into GPU `CanvasPrimitive`s.
public struct Path: Shape, Sendable, Equatable {
  public enum Element: Sendable, Equatable {
    case move(to: SIMD2<Float>)
    case line(to: SIMD2<Float>)
    case quadCurve(to: SIMD2<Float>, control: SIMD2<Float>)
    case curve(to: SIMD2<Float>, control1: SIMD2<Float>, control2: SIMD2<Float>)
    case closeSubpath
  }

  public private(set) var elements: [Element] = []
  private var lastPoint: SIMD2<Float>?
  private var subpathStart: SIMD2<Float>?

  public init() {}

  public init(_ callback: (inout Path) -> Void) {
    callback(&self)
  }

  public init(_ rect: LayoutRect) {
    addRect(rect)
  }

  public init(
    roundedRect rect: LayoutRect,
    cornerRadius: Float,
    style: RoundedCornerStyle = .circular
  ) {
    let limit = min(rect.width, rect.height) * 0.5
    let r = cornerRadius.isFinite ? min(max(cornerRadius, 0), limit) : 0
    addRoundedRect(in: rect, cornerSize: SIMD2(r, r), style: style)
  }

  public init(
    roundedRect rect: LayoutRect,
    cornerSize: SIMD2<Float>,
    style: RoundedCornerStyle = .circular
  ) {
    addRoundedRect(in: rect, cornerSize: cornerSize, style: style)
  }

  public init(ellipseIn rect: LayoutRect) {
    addEllipse(in: rect)
  }

  public var isEmpty: Bool { elements.isEmpty }
  public var currentPoint: SIMD2<Float>? { lastPoint }

  public var boundingRect: LayoutRect {
    let subpaths = PathTessellator.flatten(elements)
    var minX = Float.greatestFiniteMagnitude
    var minY = Float.greatestFiniteMagnitude
    var maxX = -Float.greatestFiniteMagnitude
    var maxY = -Float.greatestFiniteMagnitude
    var found = false
    for sub in subpaths {
      for p in sub.points {
        minX = min(minX, p.x)
        minY = min(minY, p.y)
        maxX = max(maxX, p.x)
        maxY = max(maxY, p.y)
        found = true
      }
    }
    guard found, minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return .zero }
    return LayoutRect(x: minX, y: minY, width: max(maxX - minX, 0), height: max(maxY - minY, 0))
  }

  public mutating func move(to point: SIMD2<Float>) {
    guard Self.isFinite(point) else { return }
    elements.append(.move(to: point))
    lastPoint = point
    subpathStart = point
  }

  public mutating func addLine(to point: SIMD2<Float>) {
    guard Self.isFinite(point) else { return }
    if lastPoint == nil {
      move(to: point)
      return
    }
    elements.append(.line(to: point))
    lastPoint = point
  }

  public mutating func addLines(_ lines: [SIMD2<Float>]) {
    guard let first = lines.first else { return }
    move(to: first)
    for point in lines.dropFirst() {
      addLine(to: point)
    }
  }

  public mutating func addQuadCurve(to end: SIMD2<Float>, control: SIMD2<Float>) {
    guard Self.isFinite(end), Self.isFinite(control) else { return }
    if lastPoint == nil { move(to: .zero) }
    elements.append(.quadCurve(to: end, control: control))
    lastPoint = end
  }

  public mutating func addCurve(
    to end: SIMD2<Float>,
    control1: SIMD2<Float>,
    control2: SIMD2<Float>
  ) {
    guard Self.isFinite(end), Self.isFinite(control1), Self.isFinite(control2) else { return }
    if lastPoint == nil { move(to: .zero) }
    elements.append(.curve(to: end, control1: control1, control2: control2))
    lastPoint = end
  }

  public mutating func addRect(_ rect: LayoutRect) {
    guard Self.isValidRect(rect) else { return }
    let x0 = rect.x
    let y0 = rect.y
    let x1 = rect.x + rect.width
    let y1 = rect.y + rect.height
    move(to: SIMD2(x0, y0))
    addLine(to: SIMD2(x1, y0))
    addLine(to: SIMD2(x1, y1))
    addLine(to: SIMD2(x0, y1))
    closeSubpath()
  }

  public mutating func addRoundedRect(
    in rect: LayoutRect,
    cornerSize: SIMD2<Float>,
    style: RoundedCornerStyle = .circular
  ) {
    guard Self.isValidRect(rect) else { return }
    let rx = min(cornerSize.x.isFinite ? max(cornerSize.x, 0) : 0, rect.width * 0.5)
    let ry = min(cornerSize.y.isFinite ? max(cornerSize.y, 0) : 0, rect.height * 0.5)
    if rx <= 1e-4 || ry <= 1e-4 {
      addRect(rect)
      return
    }
    if style == .continuous {
      let radius = min(rx, ry)
      addPath(
        Path(
          bounds: rect, signedRadii: SIMD4(repeating: -radius), axisScale: SIMD2(rx, ry) / radius))
      return
    }
    let kappa: Float = 0.55228475
    let kx = rx * kappa
    let ky = ry * kappa
    let x0 = rect.x
    let y0 = rect.y
    let x1 = rect.x + rect.width
    let y1 = rect.y + rect.height

    move(to: SIMD2(x0 + rx, y0))
    addLine(to: SIMD2(x1 - rx, y0))
    addCurve(
      to: SIMD2(x1, y0 + ry),
      control1: SIMD2(x1 - rx + kx, y0),
      control2: SIMD2(x1, y0 + ry - ky)
    )
    addLine(to: SIMD2(x1, y1 - ry))
    addCurve(
      to: SIMD2(x1 - rx, y1),
      control1: SIMD2(x1, y1 - ry + ky),
      control2: SIMD2(x1 - rx + kx, y1)
    )
    addLine(to: SIMD2(x0 + rx, y1))
    addCurve(
      to: SIMD2(x0, y1 - ry),
      control1: SIMD2(x0 + rx - kx, y1),
      control2: SIMD2(x0, y1 - ry + ky)
    )
    addLine(to: SIMD2(x0, y0 + ry))
    addCurve(
      to: SIMD2(x0 + rx, y0),
      control1: SIMD2(x0, y0 + ry - ky),
      control2: SIMD2(x0 + rx - kx, y0)
    )
    closeSubpath()
  }

  public mutating func addEllipse(in rect: LayoutRect) {
    guard Self.isValidRect(rect) else { return }
    let rx = rect.width * 0.5
    let ry = rect.height * 0.5
    let cx = rect.x + rx
    let cy = rect.y + ry
    let kappa: Float = 0.55228475
    let kx = rx * kappa
    let ky = ry * kappa
    move(to: SIMD2(cx + rx, cy))
    addCurve(
      to: SIMD2(cx, cy + ry),
      control1: SIMD2(cx + rx, cy + ky),
      control2: SIMD2(cx + kx, cy + ry)
    )
    addCurve(
      to: SIMD2(cx - rx, cy),
      control1: SIMD2(cx - kx, cy + ry),
      control2: SIMD2(cx - rx, cy + ky)
    )
    addCurve(
      to: SIMD2(cx, cy - ry),
      control1: SIMD2(cx - rx, cy - ky),
      control2: SIMD2(cx - kx, cy - ry)
    )
    addCurve(
      to: SIMD2(cx + rx, cy),
      control1: SIMD2(cx + kx, cy - ry),
      control2: SIMD2(cx + rx, cy - ky)
    )
    closeSubpath()
  }

  public mutating func addArc(
    center: SIMD2<Float>,
    radius: Float,
    startAngle: Angle,
    endAngle: Angle,
    clockwise: Bool
  ) {
    guard Self.isFinite(center), radius.isFinite, radius > 0 else { return }
    let twoPi = Double.pi * 2.0
    var sweep = endAngle.radians - startAngle.radians
    guard sweep.isFinite else { return }
    if clockwise {
      if sweep >= 0.0 {
        sweep = sweep.truncatingRemainder(dividingBy: twoPi) - twoPi
      } else if sweep < -twoPi {
        sweep = -twoPi
      }
    } else {
      if sweep <= 0.0 {
        sweep = sweep.truncatingRemainder(dividingBy: twoPi) + twoPi
      } else if sweep > twoPi {
        sweep = twoPi
      }
    }
    // Circular cubic arcs split at quarter turns. Bézier flattening then adapts to
    // the destination scale, including paths enlarged after construction.
    let segmentAngle = min(Double.pi / 2, 1.4 / max(1, Double(radius) / 200).squareRoot())
    let steps = Int(min(1_024, max(1, (abs(sweep) / segmentAngle).rounded(.up))))
    let startPt = SIMD2<Float>(
      center.x + radius * Float(SerenaMath.cos(startAngle.radians)),
      center.y + radius * Float(SerenaMath.sin(startAngle.radians))
    )
    if lastPoint == nil {
      move(to: startPt)
    } else {
      addLine(to: startPt)
    }
    let delta = sweep / Double(steps)
    let factor = Float(4.0 / 3 * SerenaMath.tan(delta / 4))
    var from = startPt
    for i in 1...steps {
      let theta = startAngle.radians + Double(i) * delta
      let to = center + SIMD2(Float(SerenaMath.cos(theta)), Float(SerenaMath.sin(theta))) * radius
      let u = from - center
      let v = to - center
      addCurve(
        to: to, control1: from + SIMD2(-u.y, u.x) * factor,
        control2: to - SIMD2(-v.y, v.x) * factor)
      from = to
    }
  }

  public mutating func closeSubpath() {
    guard subpathStart != nil else { return }
    elements.append(.closeSubpath)
    lastPoint = subpathStart
  }

  public mutating func addPath(_ path: Path) {
    for element in path.elements {
      switch element {
      case .move(let p): move(to: p)
      case .line(let p): addLine(to: p)
      case .quadCurve(let end, let ctrl): addQuadCurve(to: end, control: ctrl)
      case .curve(let end, let c1, let c2): addCurve(to: end, control1: c1, control2: c2)
      case .closeSubpath: closeSubpath()
      }
    }
  }

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    _ = size
    return PathTessellator.tessellate(
      elements: elements,
      fill: fill,
      stroke: stroke,
      lineWidth: lineWidth
    )
  }

  private static func isFinite(_ p: SIMD2<Float>) -> Bool {
    p.x.isFinite && p.y.isFinite
  }

  private static func isValidRect(_ rect: LayoutRect) -> Bool {
    rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite
      && rect.width > 0 && rect.height > 0
  }
}
