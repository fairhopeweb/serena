/// Dimensions, joins, caps and optional dashing of a vector stroke. Lengths use local points.
public struct StrokeStyle: Sendable, Equatable, Hashable {
  public enum LineCap: UInt8, Sendable, Hashable {
    case butt, round, square
  }

  public enum LineJoin: UInt8, Sendable, Hashable {
    case miter, round, bevel
  }

  public var lineWidth: Float
  public var lineCap: LineCap
  public var lineJoin: LineJoin
  public var miterLimit: Float
  public var dash: [Float]
  public var dashPhase: Float

  public init(
    lineWidth: Float = 1, lineCap: LineCap = .butt, lineJoin: LineJoin = .miter,
    miterLimit: Float = 10, dash: [Float] = [], dashPhase: Float = 0
  ) {
    self.lineWidth = lineWidth
    self.lineCap = lineCap
    self.lineJoin = lineJoin
    self.miterLimit = miterLimit
    self.dash = dash
    self.dashPhase = dashPhase
  }

  internal var cycle: Double {
    guard !dash.isEmpty, dash.count <= 4_096, dash.allSatisfy({ $0.isFinite && $0 >= 0 })
    else { return 0 }
    return dash.reduce(0.0) { $0 + Double($1) } * (dash.count.isMultiple(of: 2) ? 1 : 2)
  }
}

extension PathTessellator.FlattenedSubpath {
  typealias Point = SIMD2<Float>

  var vertices: [Point] {
    guard isClosed, let first = points.first, points.last != first else { return points }
    return points + [first]
  }

  static func distance(_ p: Point, _ q: Point) -> Double {
    let v = SIMD2<Double>(p) - SIMD2<Double>(q)
    return (v.x * v.x + v.y * v.y).squareRoot()
  }

  static func interpolate(_ a: Point, _ b: Point, _ t: Double) -> Point {
    if t <= 0 { return a }
    if t >= 1 { return b }
    return Point(SIMD2<Double>(a) * (1 - t) + SIMD2<Double>(b) * t)
  }

  /// Alternate painted segments and gaps by arc length. Odd patterns repeat twice so the
  /// parity of a segment remains well-defined across the end of the array.
  func dashed(_ style: StrokeStyle, cycle: Double, budget: inout Int) -> [Self] {
    let line = vertices
    guard cycle > 0, line.count > 1 else { return [self] }
    let pattern = style.dash
    var phase = Double(style.dashPhase.isFinite ? style.dashPhase : 0)
      .truncatingRemainder(dividingBy: cycle)
    if phase < 0 { phase += cycle }
    var index = 0
    var remaining = Double(pattern[0])
    while phase > 0, phase >= remaining, index < pattern.count * 2 {
      phase -= remaining
      index += 1
      remaining = Double(pattern[index % pattern.count])
    }
    remaining = max(0, remaining - phase)
    var runs: [Self] = []
    var current: [Point] = []
    for (p, q) in zip(line, line.dropFirst()) {
      let length = Self.distance(p, q)
      var distance = 0.0
      while distance < length {
        budget -= 1
        guard budget >= 0 else { return [] }
        let step = min(length - distance, remaining)
        if index.isMultiple(of: 2) {
          if current.isEmpty { current.append(Self.interpolate(p, q, distance / length)) }
          let point = Self.interpolate(p, q, (distance + step) / length)
          if current.last != point { current.append(point) }
        }
        distance += step
        remaining -= step
        if remaining <= 0 {
          index += 1
          remaining = Double(pattern[index % pattern.count])
          if !current.isEmpty && remaining > 0 && !index.isMultiple(of: 2) {
            runs.append(Self(points: current, isClosed: false))
            current = []
          }
        }
      }
    }
    if !current.isEmpty { runs.append(Self(points: current, isClosed: false)) }
    if isClosed, runs.first?.points.first == line.first, runs.last?.points.last == line.last {
      if runs.count == 1 {
        runs[0].isClosed = true
      } else if let tail = runs.popLast() {
        runs[0].points = tail.points + runs[0].points.dropFirst()
      }
    }
    return runs
  }
}
