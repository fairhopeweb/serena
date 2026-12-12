internal import SerenaCore
internal import SerenaRuntime

/// Adaptive Bézier flattening shared by filling, stroking and path bounds.
internal enum PathTessellator {
  internal struct FlattenedSubpath {
    var points: [SIMD2<Float>]
    var isClosed: Bool
  }

  private static let flatnessTolerance: Float = 0.35
  private static let maxCurveDepth = 8
  private static let maxPointsPerSubpath = 4_096
  private static let maxFillPoints = 16_384

  internal static func tessellate(
    elements: [Path.Element],
    fill: Color,
    stroke: Color,
    lineWidth: Float,
    style: FillStyle = FillStyle()
  ) -> [CanvasPrimitive] {
    guard !elements.isEmpty else { return [] }
    let subpaths = flatten(elements, forFill: fill.alpha > 0)
    var out: [CanvasPrimitive] = []
    if fill.alpha > 0 {
      out = PathFill.triangles(subpaths, style: style, color: fill)
    }
    let safeWidth = (lineWidth.isFinite && lineWidth > 0) ? lineWidth : 0
    if stroke.alpha > 0 && safeWidth > 0 {
      // A fill budget failure must not discard a separately requested stroke.
      let strokes = fill.alpha > 0 && subpaths.isEmpty ? flatten(elements) : subpaths
      for subpath in strokes {
        emitStroke(subpath, color: stroke, width: safeWidth, into: &out)
      }
    }
    return out
  }

  internal static func flatten(
    _ elements: [Path.Element], forFill: Bool = false
  ) -> [FlattenedSubpath] {
    if forFill && elements.count > 2 * maxFillPoints { return [] }
    var committedCount = 0
    var result: [FlattenedSubpath] = []
    var current: [SIMD2<Float>] = []
    var restart: SIMD2<Float>?

    func commitCurrent(closed: Bool = false) {
      if !current.isEmpty {
        result.append(FlattenedSubpath(points: current, isClosed: closed))
        committedCount += current.count
        current = []
      }
    }

    for element in elements {
      if case .move = element { restart = nil }
      if let start = restart {
        current.append(start)
        restart = nil
      }
      switch element {
      case .move(let p):
        commitCurrent()
        if p.x.isFinite && p.y.isFinite {
          current.append(p)
        }
      case .line(let p):
        guard p.x.isFinite && p.y.isFinite else { continue }
        appendPoint(p, into: &current)
      case .quadCurve(let end, let control):
        guard let start = current.last,
          end.x.isFinite && end.y.isFinite && control.x.isFinite && control.y.isFinite
        else { continue }
        flattenQuad(p0: start, c: control, p1: end, depth: 0, into: &current)
      case .curve(let end, let c1, let c2):
        guard let start = current.last,
          end.x.isFinite && end.y.isFinite,
          c1.x.isFinite && c1.y.isFinite,
          c2.x.isFinite && c2.y.isFinite
        else { continue }
        flattenCubic(p0: start, c1: c1, c2: c2, p1: end, depth: 0, into: &current)
      case .closeSubpath:
        restart = current.first
        commitCurrent(closed: true)
      }
      // Preserve one extra point as an overflow sentinel, never close a truncated fill.
      if forFill && committedCount + current.count > maxFillPoints { return [] }
      if current.count > maxPointsPerSubpath {
        if forFill { return [] }
        current.removeLast()
      }
    }
    commitCurrent()
    return result
  }

  private static func appendPoint(_ p: SIMD2<Float>, into pts: inout [SIMD2<Float>]) {
    guard pts.count <= maxPointsPerSubpath else { return }
    if let last = pts.last {
      let d = p - last
      if (d.x * d.x + d.y * d.y) < 1e-8 { return }
    }
    guard p.x.isFinite && p.y.isFinite else { return }
    pts.append(p)
  }

  private static func flattenQuad(
    p0: SIMD2<Float>,
    c: SIMD2<Float>,
    p1: SIMD2<Float>,
    depth: Int,
    into pts: inout [SIMD2<Float>]
  ) {
    guard pts.count <= maxPointsPerSubpath else { return }
    let midChord = (p0 + p1) * 0.5
    let dev = c - midChord
    let distSq = dev.x * dev.x + dev.y * dev.y
    let limit = flatnessTolerance * 2.0
    if depth >= maxCurveDepth || distSq <= limit * limit {
      appendPoint(p1, into: &pts)
      return
    }
    let q0 = (p0 + c) * 0.5
    let q1 = (c + p1) * 0.5
    let mid = (q0 + q1) * 0.5
    flattenQuad(p0: p0, c: q0, p1: mid, depth: depth + 1, into: &pts)
    flattenQuad(p0: mid, c: q1, p1: p1, depth: depth + 1, into: &pts)
  }

  private static func flattenCubic(
    p0: SIMD2<Float>,
    c1: SIMD2<Float>,
    c2: SIMD2<Float>,
    p1: SIMD2<Float>,
    depth: Int,
    into pts: inout [SIMD2<Float>]
  ) {
    guard pts.count <= maxPointsPerSubpath else { return }
    let d1 = 3.0 * c1 - 2.0 * p0 - p1
    let d2 = 3.0 * c2 - p0 - 2.0 * p1
    let maxDevSq = max(d1.x * d1.x + d1.y * d1.y, d2.x * d2.x + d2.y * d2.y)
    let limit = 6.0 * flatnessTolerance
    if depth >= maxCurveDepth || maxDevSq <= limit * limit {
      appendPoint(p1, into: &pts)
      return
    }
    let m01 = (p0 + c1) * 0.5
    let m12 = (c1 + c2) * 0.5
    let m23 = (c2 + p1) * 0.5
    let q0 = (m01 + m12) * 0.5
    let q1 = (m12 + m23) * 0.5
    let mid = (q0 + q1) * 0.5
    flattenCubic(p0: p0, c1: m01, c2: q0, p1: mid, depth: depth + 1, into: &pts)
    flattenCubic(p0: mid, c1: q1, c2: m23, p1: p1, depth: depth + 1, into: &pts)
  }

  private static func emitStroke(
    _ subpath: FlattenedSubpath,
    color: Color,
    width: Float,
    into out: inout [CanvasPrimitive]
  ) {
    let pts = subpath.points
    guard pts.count >= 2 else { return }
    for i in 0..<(pts.count - 1) {
      out.append(.line(from: pts[i], to: pts[i + 1], width: width, color: color))
    }
    if subpath.isClosed, let first = pts.first, let last = pts.last {
      let d = first - last
      if (d.x * d.x + d.y * d.y) > 1e-8 {
        out.append(.line(from: last, to: first, width: width, color: color))
      }
    }
  }
}
