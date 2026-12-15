internal import SerenaCore

extension FillStyle {
  /// Classify a point as inside when the signed winding number is nonzero.
  public static let winding = Self()
  /// Classify a point as inside when a ray crosses an odd number of boundaries.
  public static let evenOdd = Self(eoFill: true)
}

extension Path {
  /// Returns closed, oriented outlines of the union. Open subpaths close implicitly.
  /// Pass the destination scale to bound curve flattening error in device pixels.
  public func union(_ other: Self, using rule: FillStyle = .winding, scale: Float = 1) -> Self {
    combining(other, operation: .union, rule: rule, scale: scale)
  }

  /// Removes regions filled by the second path.
  public func subtracting(_ other: Self, using rule: FillStyle = .winding, scale: Float = 1) -> Self
  {
    combining(other, operation: .subtract, rule: rule, scale: scale)
  }

  /// Returns regions filled by both paths.
  public func intersection(_ other: Self, using rule: FillStyle = .winding, scale: Float = 1)
    -> Self
  {
    combining(other, operation: .intersect, rule: rule, scale: scale)
  }

  /// Resolves winding, crossings and retraced edges into explicit exterior and hole contours.
  public func normalized(using rule: FillStyle = .winding, scale: Float = 1) -> Self {
    combining(Path(), operation: .union, rule: rule, scale: scale)
  }

  private func combining(
    _ other: Path, operation: PathFill.Operation, rule: FillStyle, scale: Float
  ) -> Path {
    let a = PathTessellator.flatten(elements, forFill: true, scale: scale)
    let b = PathTessellator.flatten(other.elements, forFill: true, scale: scale)
    guard isEmpty || !a.isEmpty, other.isEmpty || !b.isEmpty else { return Path() }
    let cells = PathFill.arrangement(a, b, operation: operation, evenOdd: rule.isEOFilled)
    return PathBoundary(cells).contours()
  }

  /// Tests the implicit fill of all subpaths, including holes.
  public func contains(_ point: SIMD2<Float>, using rule: FillStyle = .winding) -> Bool {
    Self.contains(point, in: PathTessellator.flatten(elements, forFill: true), rule: rule)
  }

  internal static func contains(
    _ point: SIMD2<Float>, in contours: [PathTessellator.FlattenedSubpath],
    rule: FillStyle = .winding
  ) -> Bool {
    let p = SIMD2<Double>(point)
    var winding = 0
    for contour in contours where contour.points.count >= 3 {
      var a = SIMD2<Double>(contour.points[contour.points.count - 1])
      for vertex in contour.points {
        let b = SIMD2<Double>(vertex)
        defer { a = b }
        guard (a.y > p.y) != (b.y > p.y) else { continue }
        if p.x < a.x + (b.x - a.x) * ((p.y - a.y) / (b.y - a.y)) {
          winding += b.y > a.y ? 1 : -1
        }
      }
    }
    return rule.isEOFilled ? !winding.isMultiple(of: 2) : winding != 0
  }
}

/// The sweep splits side edges at every crossing and vertex. At a shared horizontal base
/// a second, one-dimensional winding walk cancels partial overlaps, including T junctions.
internal struct PathBoundary {
  typealias Point = SIMD2<Float>

  private struct HalfEdge {
    let from: Point
    let to: Point
    let angle: Double
    let source: Int?
  }

  private struct Event {
    let x: Float
    let change: Int
  }

  private var edges: [HalfEdge] = []
  private var outgoing: [Point: [Int]] = [:]

  init(_ cells: [PathFill.Trapezoid]) {
    var events: [Float: [Event]] = [:]
    for cell in cells {
      let t = cell.top
      let b = cell.bottom
      add(Point(t.right, t.y), Point(b.right, b.y), source: cell.rightID)
      add(Point(b.left, b.y), Point(t.left, t.y), source: cell.leftID)
      events[t.y, default: []].append(Event(x: t.left, change: 1))
      events[t.y, default: []].append(Event(x: t.right, change: -1))
      events[b.y, default: []].append(Event(x: b.left, change: -1))
      events[b.y, default: []].append(Event(x: b.right, change: 1))
    }
    for (y, row) in events {
      var winding = 0
      var x: Float = 0
      for event in row.sorted(by: { $0.x < $1.x }) {
        if winding > 0 { add(Point(x, y), Point(event.x, y)) }
        if winding < 0 { add(Point(event.x, y), Point(x, y)) }
        x = event.x
        winding += event.change
      }
    }
  }

  private mutating func add(_ a: Point, _ b: Point, source: Int? = nil) {
    guard a != b else { return }
    let d = SIMD2<Double>(b) - SIMD2<Double>(a)
    outgoing[a, default: []].append(edges.count)
    edges.append(HalfEdge(from: a, to: b, angle: SerenaMath.atan2(d.y, d.x), source: source))
  }

  /// Follow the face on the left of each directed edge. At a point contact, take the
  /// first clockwise edge from the incoming edge's twin to keep the loops separate.
  func contours() -> Path {
    var visited = [Bool](repeating: false, count: edges.count)
    var result = Path()
    var points = 0
    for start in edges.indices where !visited[start] {
      var loop: [Int] = []
      var index = start
      repeat {
        guard !visited[index] else { return Path() }
        visited[index] = true
        let edge = edges[index]
        loop.append(index)
        guard let options = outgoing[edge.to], options.count <= 512 else { return Path() }
        let twin = edge.angle + Double.pi
        func angle(_ i: Int) -> Double {
          let delta = twin - edges[i].angle
          return delta - (2 * Double.pi) * (delta / (2 * Double.pi)).rounded(.down)
        }
        guard let next = options.min(by: { angle($0) < angle($1) }) else { return Path() }
        index = next
      } while index != start
      let corners = corners(loop)
      guard corners.count >= 3 else { continue }
      points += corners.count
      guard corners.count <= PathTessellator.maxPointsPerSubpath,
        points <= PathTessellator.maxFillPoints
      else { return Path() }
      result.addLines(corners)
      result.closeSubpath()
    }
    return result
  }

  /// Crossing events elsewhere in the arrangement split a side into many pieces.
  /// Join them by source identity before snapped coordinates can introduce false kinks.
  private func corners(_ loop: [Int]) -> [Point] {
    var result: [Point] = []
    for i in loop.indices {
      let previous = edges[loop[(i + loop.count - 1) % loop.count]]
      let next = edges[loop[i]]
      if next.source != nil && next.source == previous.source { continue }
      let u = SIMD2<Double>(next.from) - SIMD2<Double>(previous.from)
      let v = SIMD2<Double>(next.to) - SIMD2<Double>(next.from)
      if u.x * v.y != u.y * v.x { result.append(next.from) }
    }
    return result
  }
}
