internal import SerenaCore
internal import SerenaRuntime

/// Sweep the arrangement of all contours, not their signed areas. Between two consecutive
/// vertex/crossing heights the edges have a fixed order, so one winding walk classifies
/// that entire band. Only changes between filled and empty produce mesh boundaries.
internal enum PathFill {
  // Bound both the arrangement and the work of walking it. A dense path may have
  // quadratic crossings and many more edge visits, even when very little is painted.
  private static let maxPairChecks = 2_097_152
  private static let maxCrossings = 32_768
  private static let maxVisits = 1_048_576
  private static let maxTriangles = 32_768

  /// Shared only while lowering one periodic stroke. A complete mesh bank costs at
  /// most twice the single-stroke limits, even for repeated overdraw with little output.
  final class DashBudget {
    var steps = 2 * PathStroke.maxDashSteps
    var points = 2 * PathStroke.maxOutlinePoints
    var checks = 2 * maxPairChecks
    var visits = 2 * maxVisits
    var failed = false
  }

  enum Operation {
    case fill, union, subtract, intersect

    func contains(_ winding: SIMD2<Int32>, evenOdd: Bool) -> Bool {
      let a = evenOdd ? winding.x & 1 != 0 : winding.x != 0
      let b = evenOdd ? winding.y & 1 != 0 : winding.y != 0
      switch self {
      case .fill: return a
      case .union: return a || b
      case .subtract: return a && !b
      case .intersect: return a && b
      }
    }
  }

  // One grid point is smaller than a Float ULP at 256 pt. Keep the input of ordinary
  // fills unquantized, including triangles only a single ULP wide.
  private static func snapped(_ x: Double) -> Double {
    (x * 65_536).rounded() / 65_536
  }

  private struct Edge {
    let a: SIMD2<Double>
    let b: SIMD2<Double>
    var winding: SIMD2<Int32>

    init(_ p: SIMD2<Float>, _ q: SIMD2<Float>, operand: Int) {
      a = SIMD2<Double>(p.y < q.y ? p : q)
      b = SIMD2<Double>(p.y < q.y ? q : p)
      var delta = SIMD2<Int32>.zero
      delta[operand] = p.y < q.y ? 1 : -1
      winding = delta
    }

    func x(_ y: Double) -> Double {
      if y == a.y { return a.x }
      if y == b.y { return b.x }
      return a.x + (b.x - a.x) * ((y - a.y) / (b.y - a.y))
    }

    /// Both edges are linear on their shared y interval. Endpoint contacts are
    /// already events; coincident edges have no unique crossing to insert.
    func crossing(with other: Edge) -> Double? {
      let start = max(a.y, other.a.y)
      let end = min(b.y, other.b.y)
      guard end > start else { return nil }
      let d0 = x(start) - other.x(start)
      let d1 = x(end) - other.x(end)
      guard (d0 < 0 && d1 > 0) || (d0 > 0 && d1 < 0) else { return nil }
      return start + (end - start) * (d0 / (d0 - d1))
    }
  }

  private struct Boundary {
    let id: Int
    let top: Float
    let bottom: Float
    var order: Double { Double(top) + Double(bottom) }
  }

  struct Base {
    let left: Float
    let right: Float
    let y: Float
  }

  struct Trapezoid {
    let top: Base
    var bottom: Base
    let leftID: Int
    let rightID: Int
  }

  static func triangles(
    _ contours: [PathTessellator.FlattenedSubpath], style: FillStyle, color: Color,
    clippingTo edges: SIMD4<Float>? = nil, budget: DashBudget? = nil
  ) -> [CanvasPrimitive] {
    let cells: [Trapezoid]
    if let e = edges {
      let box = [SIMD2(e.x, e.y), SIMD2(e.z, e.y), SIMD2(e.z, e.w), SIMD2(e.x, e.w)]
      cells = arrangement(
        contours, [.init(points: box, isClosed: true)], operation: .intersect,
        evenOdd: style.isEOFilled)
    } else {
      cells = arrangement(contours, [], operation: .fill, evenOdd: style.isEOFilled, budget: budget)
    }
    let result = triangulate(cells, color: color, antialiased: style.antialiased)
    if !cells.isEmpty && result.isEmpty { budget?.failed = true }
    return result
  }

  static func arrangement(
    _ first: [PathTessellator.FlattenedSubpath],
    _ second: [PathTessellator.FlattenedSubpath], operation: Operation, evenOdd: Bool,
    budget: DashBudget? = nil
  ) -> [Trapezoid] {
    var edges: [Edge] = []
    func vertex(_ p: SIMD2<Float>) -> SIMD2<Float> {
      guard operation != .fill else { return p }
      return SIMD2(Float(snapped(Double(p.x))), Float(snapped(Double(p.y))))
    }
    for (index, contours) in [first, second].enumerated() {
      for contour in contours where contour.points.count >= 3 {
        // Horizontal segments never cross a scanline. Closing is implicit.
        guard let last = contour.points.last else { continue }
        var previous = vertex(last)
        for point in contour.points {
          let current = vertex(point)
          if current.y != previous.y { edges.append(Edge(previous, current, operand: index)) }
          previous = current
        }
      }
    }
    if operation != .fill {
      coalesce(&edges)
    }
    edges.sort { $0.a.y < $1.a.y }
    guard !edges.isEmpty else { return [] }
    guard let events = heights(edges, budget: budget),
      let cells = sweep(edges, events, operation: operation, evenOdd: evenOdd, budget: budget)
    else {
      budget?.failed = true
      return []
    }
    return cells
  }

  /// Combine identical directed geometry before scheduling crossings. The winding
  /// remains separate for each operand, including exact reversals and repeated outlines.
  private static func coalesce(_ edges: inout [Edge]) {
    var canonical: [SIMD4<Double>: Int] = [:]
    var output: [Edge] = []
    for edge in edges {
      let key = SIMD4(edge.a.x, edge.a.y, edge.b.x, edge.b.y)
      if let id = canonical[key] {
        output[id].winding &+= edge.winding
      } else {
        canonical[key] = output.count
        output.append(edge)
      }
    }
    output.removeAll { $0.winding == .zero }
    edges = output
  }

  private static func heights(_ edges: [Edge], budget: DashBudget?) -> [Double]? {
    var events: [Double] = []
    // Sweep x for candidate pairs so thousands of side-by-side rectangles with
    // identical y extents do not consume a quadratic intersection budget.
    let candidates = edges.sorted { min($0.a.x, $0.b.x) < min($1.a.x, $1.b.x) }
    let limit = min(maxPairChecks, budget?.checks ?? maxPairChecks)
    var checks = 0
    var crossings = 0
    for i in candidates.indices {
      let edge = candidates[i]
      events.append(edge.a.y)
      events.append(edge.b.y)
      var j = i + 1
      while j < candidates.count {
        let other = candidates[j]
        guard min(other.a.x, other.b.x) < max(edge.a.x, edge.b.x) else { break }
        checks += 1
        guard checks <= limit else { return nil }
        if let y = edge.crossing(with: other) {
          crossings += 1
          guard crossings <= maxCrossings else { return nil }
          events.append(y)
        }
        j += 1
      }
    }
    budget?.checks -= checks
    events.sort()
    return events
  }

  private static func sweep(
    _ edges: [Edge], _ heights: [Double], operation: Operation, evenOdd: Bool, budget: DashBudget?
  ) -> [Trapezoid]? {
    func coordinate(_ x: Double) -> Float {
      Float(operation == .fill ? x : snapped(x))
    }
    var active: [Int] = []
    var sorted: [Boundary] = []
    var cursor = 0
    let limit = min(maxVisits, budget?.visits ?? maxVisits)
    var visits = 0
    var cells: [Trapezoid] = []
    var lastCell = [Int](repeating: -1, count: edges.count)
    var y0 = heights[0]
    for y1 in heights.dropFirst() where y1 > y0 {
      defer { y0 = y1 }
      active.removeAll { edges[$0].b.y <= y0 }
      while cursor < edges.count && edges[cursor].a.y <= y0 {
        active.append(cursor)
        cursor += 1
      }
      visits += active.count
      guard visits <= limit else { return nil }
      guard coordinate(y1) > coordinate(y0) else { continue }
      sorted.removeAll(keepingCapacity: true)
      for id in active {
        let edge = edges[id]
        sorted.append(Boundary(id: id, top: coordinate(edge.x(y0)), bottom: coordinate(edge.x(y1))))
      }
      sorted.sort { $0.order < $1.order }
      var winding = SIMD2<Int32>.zero
      var left: Boundary?
      var i = 0
      while i < sorted.count {
        let side = sorted[i]
        // Count coincident segments together, including reversed and retraced edges.
        repeat {
          winding &+= edges[sorted[i].id].winding
          i += 1
        } while i < sorted.count && sorted[i].top == side.top && sorted[i].bottom == side.bottom
        let inside = operation.contains(winding, evenOdd: evenOdd)
        if !inside, let start = left {
          let bottom = Base(left: start.bottom, right: side.bottom, y: coordinate(y1))
          let index = lastCell[start.id]
          // Do not slice an unrelated region at every crossing elsewhere in the path.
          if operation == .fill, index >= 0, cells[index].rightID == side.id,
            cells[index].bottom.y == Float(y0)
          {
            cells[index].bottom = bottom
          } else {
            guard cells.count < maxTriangles else { return nil }
            let top = Base(left: start.top, right: side.top, y: coordinate(y0))
            lastCell[start.id] = cells.count
            cells.append(Trapezoid(top: top, bottom: bottom, leftID: start.id, rightID: side.id))
          }
          left = nil
        } else if inside && left == nil {
          left = side
        }
      }
    }
    budget?.visits -= visits
    return cells
  }
}

extension PathFill {
  /// A horizontal side can be both internal and exterior, as at the top of a hole.
  /// Store the x interval of each exposure change, measured along that side.
  private struct Segment {
    let end: Float
    let exposed: Bool
  }

  private static func triangulate(
    _ cells: [Trapezoid], color: Color, antialiased: Bool
  ) -> [CanvasPrimitive] {
    func precedes(_ lhs: Base, _ rhs: Base) -> Bool {
      lhs.y == rhs.y ? lhs.left < rhs.left : lhs.y < rhs.y
    }
    let tops = cells.map(\.top).filter { $0.left < $0.right }.sorted(by: precedes)
    let bottoms = cells.map(\.bottom).filter { $0.left < $0.right }.sorted(by: precedes)
    var result: [CanvasPrimitive] = []
    var upper: [Segment] = []
    var lower: [Segment] = []
    var cuts: [Float] = []
    for cell in cells {
      split(cell.top, facing: bottoms, into: &upper)
      split(cell.bottom, facing: tops, into: &lower)
      if !antialiased || (upper.count == 1 && lower.count == 1) {
        var mask: UInt32 = 2 | 8
        if upper[0].exposed { mask |= 1 }
        if lower[0].exposed { mask |= 4 }
        guard
          emit(
            SIMD2(cell.top.left, cell.top.y), SIMD2(cell.top.right, cell.top.y),
            SIMD2(cell.bottom.right, cell.bottom.y), SIMD2(cell.bottom.left, cell.bottom.y),
            mask: antialiased ? mask : 0, color: color, into: &result
          )
        else { return [] }
      } else {
        guard emitSlabs(cell, upper, lower, cuts: &cuts, color: color, into: &result) else {
          return []
        }
      }
    }
    return result
  }

  /// Facing bases at each height are disjoint and sorted by x. Only walk the
  /// neighbors overlapping this base; disjoint cells do not inflate the mesh.
  private static func split(_ base: Base, facing: [Base], into segments: inout [Segment]) {
    segments.removeAll(keepingCapacity: true)
    guard base.left < base.right else {
      segments.append(Segment(end: base.right, exposed: false))
      return
    }
    var i = 0
    var high = facing.count
    while i < high {
      let mid = (i + high) / 2
      let other = facing[mid]
      if other.y < base.y || (other.y == base.y && other.right <= base.left) {
        i = mid + 1
      } else {
        high = mid
      }
    }
    var x = base.left
    while x < base.right {
      var end = base.right
      var exposed = true
      if i < facing.count && facing[i].y == base.y {
        let other = facing[i]
        exposed = other.left > x
        end = min(end, exposed ? other.left : other.right)
        if end >= other.right { i += 1 }
      }
      if segments.last?.exposed == exposed { segments.removeLast() }
      segments.append(Segment(end: end, exposed: exposed))
      x = end
    }
  }

  /// Project exposure boundaries vertically, not along a sloping edge: AA is a
  /// distance from a horizontal segment at the sample's x. Include all corner x
  /// coordinates so the top and bottom of each slab are single straight segments.
  private static func emitSlabs(
    _ cell: Trapezoid, _ upper: [Segment], _ lower: [Segment], cuts: inout [Float],
    color: Color, into result: inout [CanvasPrimitive]
  ) -> Bool {
    let top = cell.top
    let bottom = cell.bottom
    cuts.removeAll(keepingCapacity: true)
    cuts.append(top.left)
    cuts.append(bottom.left)
    for segment in upper { cuts.append(segment.end) }
    for segment in lower { cuts.append(segment.end) }
    cuts.sort()
    var x = cuts[0]
    var i = 0
    var j = 0
    for end in cuts where end > x {
      while i + 1 < upper.count && x >= upper[i].end { i += 1 }
      while j + 1 < lower.count && x >= lower[j].end { j += 1 }
      let left = heights(at: x, in: cell)
      let right = heights(at: end, in: cell)
      var mask: UInt32 = 0
      if x == cuts[0] { mask |= 1 }
      if x < top.left || x >= top.right || upper[i].exposed { mask |= 2 }
      if end == cuts.last { mask |= 4 }
      if x < bottom.left || x >= bottom.right || lower[j].exposed { mask |= 8 }
      guard
        emit(
          SIMD2(x, left.y), SIMD2(x, left.x), SIMD2(end, right.x), SIMD2(end, right.y),
          mask: mask, color: color, into: &result
        )
      else { return false }
      x = end
    }
    return true
  }

  private static func heights(at x: Float, in cell: Trapezoid) -> SIMD2<Float> {
    let top = cell.top
    let bottom = cell.bottom
    func side(_ start: Float, _ end: Float) -> Float {
      if x == start { return top.y }
      if x == end { return bottom.y }
      let t = (Double(x) - Double(start)) / (Double(end) - Double(start))
      return Float(Double(top.y) + (Double(bottom.y) - Double(top.y)) * t)
    }
    func height(_ base: Base) -> Float {
      if x < base.left { return side(top.left, bottom.left) }
      if x > base.right { return side(top.right, bottom.right) }
      return base.y
    }
    return SIMD2(height(top), height(bottom))
  }

  /// A pair of triangles shares a hard diagonal and the same four edge equations.
  /// If a base collapses to a vertex, the other triangle covers the entire cell.
  private static func emit(
    _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>,
    mask: UInt32, color: Color, into result: inout [CanvasPrimitive]
  ) -> Bool {
    func half(
      _ p: SIMD2<Float>, _ q: SIMD2<Float>, _ r: SIMD2<Float>, _ s: SIMD2<Float>, _ bits: UInt32
    ) -> Bool {
      guard p != q else { return true }
      let u = q - p
      let v = r - p
      guard result.count < maxTriangles, (u.x * v.y - u.y * v.x).isFinite else { return false }
      result.append(
        .triangle(p0: p, p1: q, p2: r, fill: color, aaEdgeMask: bits, fourth: bits == 0 ? nil : s)
      )
      return true
    }
    let reversed = (mask >> 2) | ((mask & 3) << 2)
    return half(a, b, c, d, mask) && half(c, d, a, b, reversed)
  }
}
