internal import SerenaCore
internal import SerenaRuntime

/// Adaptive Bézier flattening and robust ear-clipping polygon tessellator emitting GPU
/// `CanvasPrimitive.triangle` and `CanvasPrimitive.line` records.
internal enum PathTessellator {
  internal struct FlattenedSubpath {
    var points: [SIMD2<Float>]
    var isClosed: Bool
  }

  private static let flatnessTolerance: Float = 0.35
  private static let maxCurveDepth = 8
  private static let maxPointsPerSubpath = 4_096

  internal static func tessellate(
    elements: [Path.Element],
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    guard !elements.isEmpty else { return [] }
    let subpaths = flatten(elements)
    var out: [CanvasPrimitive] = []
    if fill.alpha > 0 {
      for subpath in subpaths {
        triangulateFill(subpath.points, color: fill, into: &out)
      }
    }
    let safeWidth = (lineWidth.isFinite && lineWidth > 0) ? lineWidth : 0
    if stroke.alpha > 0 && safeWidth > 0 {
      for subpath in subpaths {
        emitStroke(subpath, color: stroke, width: safeWidth, into: &out)
      }
    }
    return out
  }

  internal static func flatten(_ elements: [Path.Element]) -> [FlattenedSubpath] {
    var result: [FlattenedSubpath] = []
    var current: [SIMD2<Float>] = []
    var closed = false

    func commitCurrent() {
      if !current.isEmpty {
        result.append(FlattenedSubpath(points: current, isClosed: closed))
        current = []
        closed = false
      }
    }

    for element in elements {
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
        if !current.isEmpty {
          closed = true
          commitCurrent()
        }
      }
    }
    commitCurrent()
    return result
  }

  private static func appendPoint(_ p: SIMD2<Float>, into pts: inout [SIMD2<Float>]) {
    guard pts.count < maxPointsPerSubpath else { return }
    if let last = pts.last {
      let d = p - last
      if (d.x * d.x + d.y * d.y) < 1e-8 { return }
    }
    pts.append(p)
  }

  private static func flattenQuad(
    p0: SIMD2<Float>,
    c: SIMD2<Float>,
    p1: SIMD2<Float>,
    depth: Int,
    into pts: inout [SIMD2<Float>]
  ) {
    guard pts.count < maxPointsPerSubpath else { return }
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
    guard pts.count < maxPointsPerSubpath else { return }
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

  private static func triangulateFill(
    _ rawPoints: [SIMD2<Float>],
    color: Color,
    into out: inout [CanvasPrimitive]
  ) {
    var poly = cleanPolygon(rawPoints)
    guard poly.count >= 3 else { return }
    let area = signedArea2(poly)
    guard area.isFinite && abs(area) > 1e-4 else { return }
    if area < 0 { poly.reverse() }

    var indices = Array(poly.indices)
    let maxGuard = min(indices.count * indices.count + indices.count, 50_000)
    var iterations = 0

    while indices.count > 3 && iterations < maxGuard {
      iterations += 1
      var clipped = false
      let count = indices.count
      for i in 0..<count {
        let prev = poly[indices[(i + count - 1) % count]]
        let curr = poly[indices[i]]
        let next = poly[indices[(i + 1) % count]]
        if isEar(prev: prev, curr: curr, next: next, indices: indices, skip: i, poly: poly) {
          out.append(.triangle(p0: prev, p1: curr, p2: next, fill: color))
          indices.remove(at: i)
          clipped = true
          break
        }
      }
      if !clipped {
        guard clipFallbackVertex(indices: &indices, poly: poly, color: color, into: &out) else {
          break
        }
      }
    }
    if indices.count == 3 {
      let a = poly[indices[0]]
      let b = poly[indices[1]]
      let c = poly[indices[2]]
      if abs(cross(b - a, c - a)) > 1e-5 {
        out.append(.triangle(p0: a, p1: b, p2: c, fill: color))
      }
    }
  }

  private static func cleanPolygon(_ raw: [SIMD2<Float>]) -> [SIMD2<Float>] {
    var deduped: [SIMD2<Float>] = []
    deduped.reserveCapacity(raw.count)
    for p in raw where p.x.isFinite && p.y.isFinite {
      if let last = deduped.last {
        let d = p - last
        if (d.x * d.x + d.y * d.y) < 1e-8 { continue }
      }
      deduped.append(p)
    }
    while deduped.count > 1, let first = deduped.first, let last = deduped.last {
      let d = first - last
      if (d.x * d.x + d.y * d.y) < 1e-8 {
        deduped.removeLast()
      } else {
        break
      }
    }
    guard deduped.count >= 3 else { return deduped }
    var simplified: [SIMD2<Float>] = []
    simplified.reserveCapacity(deduped.count)
    let n = deduped.count
    for i in 0..<n {
      let prev = deduped[(i + n - 1) % n]
      let curr = deduped[i]
      let next = deduped[(i + 1) % n]
      if abs(cross(curr - prev, next - curr)) > 1e-6 {
        simplified.append(curr)
      }
    }
    return simplified
  }

  private static func isEar(
    prev: SIMD2<Float>,
    curr: SIMD2<Float>,
    next: SIMD2<Float>,
    indices: [Int],
    skip: Int,
    poly: [SIMD2<Float>]
  ) -> Bool {
    guard cross(curr - prev, next - curr) > 1e-6 else { return false }
    let count = indices.count
    let prevIdx = (skip + count - 1) % count
    let nextIdx = (skip + 1) % count
    for j in 0..<count where j != skip && j != prevIdx && j != nextIdx {
      let p = poly[indices[j]]
      if pointInTriangle(p, a: prev, b: curr, c: next) {
        return false
      }
    }
    return true
  }

  private static func clipFallbackVertex(
    indices: inout [Int],
    poly: [SIMD2<Float>],
    color: Color,
    into out: inout [CanvasPrimitive]
  ) -> Bool {
    let count = indices.count
    for i in 0..<count {
      let prev = poly[indices[(i + count - 1) % count]]
      let curr = poly[indices[i]]
      let next = poly[indices[(i + 1) % count]]
      if cross(curr - prev, next - curr) > 1e-5 {
        out.append(.triangle(p0: prev, p1: curr, p2: next, fill: color))
        indices.remove(at: i)
        return true
      }
    }
    return false
  }

  private static func signedArea2(_ poly: [SIMD2<Float>]) -> Float {
    var sum: Float = 0
    for i in poly.indices {
      let a = poly[i]
      let b = poly[(i + 1) % poly.count]
      sum += (a.x * b.y - b.x * a.y)
    }
    return sum
  }

  private static func cross(_ u: SIMD2<Float>, _ v: SIMD2<Float>) -> Float {
    u.x * v.y - u.y * v.x
  }

  private static func pointInTriangle(
    _ p: SIMD2<Float>,
    a: SIMD2<Float>,
    b: SIMD2<Float>,
    c: SIMD2<Float>
  ) -> Bool {
    let eps: Float = -1e-5
    let c1 = cross(b - a, p - a)
    let c2 = cross(c - b, p - b)
    let c3 = cross(a - c, p - c)
    return c1 >= eps && c2 >= eps && c3 >= eps
  }
}
