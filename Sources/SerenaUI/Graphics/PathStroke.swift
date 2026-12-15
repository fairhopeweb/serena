internal import SerenaCore

extension Path {
  /// Outlines the stroke as a nonzero-winding path, suitable for clipping and Boolean operations.
  public func strokedPath(_ style: StrokeStyle, scale: Float = 1) -> Self {
    let lines = PathTessellator.flatten(elements, forFill: true, scale: scale)
    let contours = PathStroke.outline(lines, style: style, scale: scale)
    return PathBoundary(PathFill.arrangement(contours, [], operation: .union, evenOdd: false))
      .contours()
  }

  /// Tests the same joined outlines and dashed intervals used for rendering.
  public func containsStroked(_ point: SIMD2<Float>, style: StrokeStyle, scale: Float = 1) -> Bool {
    let lines = PathTessellator.flatten(elements, forFill: true, scale: scale)
    let contours = PathStroke.outline(lines, style: style, scale: scale)
    return Self.contains(point, in: contours)
  }
}

/// All strips, joins and caps have positive winding. A single sweep resolves their union
/// before triangulation, so even retraced paths paint each covered sample just once.
internal struct PathStroke {
  private typealias Point = SIMD2<Double>
  typealias Line = PathTessellator.FlattenedSubpath
  private let style: StrokeStyle
  private let radius: Double
  private let arcStep: Double
  private var contours: [Line] = []
  static let maxOutlinePoints = 131_072
  static let maxDashSteps = 32_768
  private var remaining = maxOutlinePoints

  static func outline(
    _ paths: [Line], style: StrokeStyle, scale: Float, budget work: PathFill.DashBudget? = nil
  ) -> [Line] {
    guard style.lineWidth.isFinite, style.lineWidth > 0 else { return [] }
    let radius = Double(style.lineWidth) / 2
    let tolerance = Double(PathTessellator.tolerance(at: scale))
    let step = min(Double.pi / 4, (8 * tolerance / radius).squareRoot())
    var builder = Self(style: style, radius: radius, arcStep: step)
    let points = min(maxOutlinePoints, work?.points ?? maxOutlinePoints)
    let steps = min(maxDashSteps, work?.steps ?? maxDashSteps)
    builder.remaining = points
    var budget = steps
    defer {
      work?.steps -= steps - budget
      work?.points -= points - builder.remaining
      if budget < 0 || builder.remaining < 0 { work?.failed = true }
    }
    let cycle = style.cycle
    for path in paths where path.points.count >= 2 {
      let runs = path.mergingStraightRuns().dashed(style, cycle: cycle, budget: &budget)
      guard budget >= 0 else { return [] }
      for line in runs {
        builder.add(line)
        if builder.remaining < 0 { return [] }
      }
    }
    return builder.contours
  }

  private mutating func add(_ line: Line) {
    let points = line.vertices
    guard let first = points.first, let last = points.last else { return }
    var initial: Point?
    var previous: Point?
    for (p, q) in zip(points, points.dropFirst()) where p != q {
      let a = Point(p)
      let b = Point(q)
      let tangent = (b - a) / Line.distance(p, q)
      if let previous { join(at: a, incoming: previous, outgoing: tangent) }
      if initial == nil { initial = tangent }
      previous = tangent
      let n = Point(-tangent.y, tangent.x) * radius
      polygon([a - n, b - n, b + n, a + n])
      if remaining < 0 { return }
    }
    if line.isClosed, let previous, let initial {
      join(at: Point(first), incoming: previous, outgoing: initial)
    } else {
      cap(at: Point(first), direction: -(initial ?? Point(1, 0)))
      cap(at: Point(last), direction: previous ?? Point(1, 0))
    }
  }

  private mutating func cap(at p: Point, direction: Point) {
    let normal = Point(-direction.y, direction.x) * radius
    switch style.lineCap {
    case .butt: break
    case .square:
      let q = p + direction * radius
      polygon([p - normal, q - normal, q + normal, p + normal])
    case .round:
      arc(at: p, from: -normal, to: normal, sweep: .pi)
    }
  }

  private mutating func join(at p: Point, incoming u: Point, outgoing v: Point) {
    let cross = u.x * v.y - u.y * v.x
    let dot = u.x * v.x + u.y * v.y
    if cross == 0 && dot > 0 { return }
    // Order the two outer normals counterclockwise for either turn direction.
    let first = cross >= 0 ? u : -v
    let last = cross >= 0 ? v : -u
    let a = Point(first.y, -first.x) * radius
    let b = Point(last.y, -last.x) * radius
    if style.lineJoin == .round {
      arc(at: p, from: a, to: b, sweep: SerenaMath.atan2(abs(cross), dot))
    } else if style.lineJoin == .miter, 1 + dot > 1e-12,
      style.miterLimit.isFinite, Double(style.miterLimit) >= (2 / (1 + dot)).squareRoot()
    {
      polygon([p, p + a, p + (a + b) / (1 + dot), p + b])
    } else {
      polygon([p, p + a, p + b])
    }
  }

  private mutating func arc(at p: Point, from: Point, to: Point, sweep: Double) {
    let steps = Int(min(1_024, max(1, (sweep / arcStep).rounded(.up))))
    var points = [p, p + from]
    for i in 1..<steps {
      let angle = sweep * Double(i) / Double(steps)
      let offset = from * SerenaMath.cos(angle) + Point(-from.y, from.x) * SerenaMath.sin(angle)
      points.append(p + offset)
    }
    points.append(p + to)
    polygon(points)
  }

  private mutating func polygon(_ vertices: [Point]) {
    remaining -= vertices.count
    guard remaining >= 0 else { return }
    let points = vertices.map { SIMD2<Float>($0) }
    guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
      remaining = -1
      return
    }
    contours.append(Line(points: points, isClosed: true))
  }
}

extension PathTessellator.FlattenedSubpath {
  /// Keep reversals and corners. A collinear midpoint must not terminate either
  /// softened side of a strip, including diagonals whose ends land inside a pixel.
  func mergingStraightRuns() -> Self {
    guard points.count > 2 else { return self }
    var result: [Point] = []
    result.reserveCapacity(points.count)
    for p in points {
      if result.count >= 2 {
        let a = SIMD2<Double>(result[result.count - 2])
        let b = SIMD2<Double>(result[result.count - 1])
        let u = b - a
        let v = SIMD2<Double>(p) - b
        if u.x * v.y == u.y * v.x && u.x * v.x + u.y * v.y > 0 {
          result.removeLast()
        }
      }
      result.append(p)
    }
    return Self(points: result, isClosed: isClosed)
  }
}
