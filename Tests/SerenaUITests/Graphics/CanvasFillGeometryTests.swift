import SerenaCore
import SerenaLayout
import SerenaRuntime
import SerenaUI
import Testing

/// Each fixture makes one path and one fill. Expected coverage uses the independent
/// signed ray-crossing test on original segments, not the output triangles or their area.
struct CanvasFillFixture: Sendable, CustomTestStringConvertible {
  let testDescription: String
  let contours: [[SIMD2<Float>]]
  let nonzero: Float
  let evenOdd: Float

  init(_ name: String, _ contours: [[SIMD2<Float>]], _ nonzero: Float, _ evenOdd: Float) {
    testDescription = name
    self.contours = contours
    self.nonzero = nonzero
    self.evenOdd = evenOdd
  }

  static let fixtures: [Self] = {
    let outer = [SIMD2<Float>(0, 0), SIMD2(10, 0), SIMD2(10, 10), SIMD2(0, 10)]
    let inner = [SIMD2<Float>(3, 3), SIMD2(7, 3), SIMD2(7, 7), SIMD2(3, 7)]
    let overlap = outer.map { $0 + SIMD2(5, 5) }
    return [
      Self("square", [outer], 100, 100),
      Self("nested same direction", [outer, inner], 100, 84),
      Self("nested opposite direction", [outer, inner.reversed()], 84, 84),
      Self("overlap same direction", [outer, overlap], 175, 150),
      Self("bow tie", [[SIMD2(0, 0), SIMD2(10, 10), SIMD2(0, 10), SIMD2(10, 0)]], 50, 50),
      Self("overlap opposite direction", [outer, overlap.reversed()], 150, 150),
      Self("coincident", [outer, outer], 100, 0),
      Self("cancelled", [outer, outer.reversed()], 0, 0),
      Self("shared edge", [outer, inner.map { $0 + SIMD2(7, 0) }], 116, 116),
      Self("collinear overlap", [outer, outer.map { $0 + SIMD2(5, 0) }], 150, 100),
      Self("third winding", [outer, inner, outer], 100, 16),
    ]
  }()

  func path(origin: SIMD2<Float> = .zero, scale: Float = 1) -> Path {
    Path { path in
      for contour in contours {
        path.addLines(contour.map { origin + $0 * scale })
        path.closeSubpath()
      }
    }
  }

  func contains(_ point: SIMD2<Float>, eo: Bool) -> Bool {
    var winding = 0
    for contour in contours {
      guard var a = contour.last else { continue }
      for b in contour {
        defer { a = b }
        guard (a.y > point.y) != (b.y > point.y) else { continue }
        let x = a.x + (point.y - a.y) * (b.x - a.x) / (b.y - a.y)
        if x > point.x { winding += b.y > a.y ? 1 : -1 }
      }
    }
    return eo ? !winding.isMultiple(of: 2) : winding != 0
  }
}

@Suite("Canvas winding geometry")
struct CanvasFillGeometryTests {
  private struct Triangle {
    let a: SIMD2<Float>
    let b: SIMD2<Float>
    let c: SIMD2<Float>
    let mask: UInt32

    init?(_ primitive: CanvasPrimitive) {
      guard case .triangle(let a, let b, let c, _, let mask, _) = primitive else { return nil }
      self.a = a
      self.b = b
      self.c = c
      self.mask = mask
    }

    var area: Float { cross(b - a, c - a) / 2 }

    func contains(_ p: SIMD2<Float>) -> Bool {
      cross(b - a, p - a) >= 0 && cross(c - b, p - b) >= 0 && cross(a - c, p - c) >= 0
    }

    private func cross(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
      a.x * b.y - a.y * b.x
    }
  }

  private func mesh(_ path: Path, eo: Bool = false, aa: Bool = true) -> [Triangle] {
    var context = GraphicsContext()
    context.fill(path, with: .color(.black), style: FillStyle(eoFill: eo, antialiased: aa))
    let result = context.primitives.compactMap(Triangle.init)
    #expect(result.count == context.primitives.count)
    #expect(result.allSatisfy { $0.area.isFinite && $0.area > 0 })
    return result
  }

  @Test("Area and point coverage", arguments: CanvasFillFixture.fixtures, [false, true])
  func coverage(_ fixture: CanvasFillFixture, eo: Bool) {
    let triangles = mesh(fixture.path(), eo: eo)
    let area = triangles.reduce(Float.zero) { $0 + abs($1.area) }
    #expect(area == (eo ? fixture.evenOdd : fixture.nonzero))
    for y in -1...15 {
      for x in -1...15 {
        let p = SIMD2(Float(x) + 0.25, Float(y) + 0.375)
        let expected = fixture.contains(p, eo: eo)
        let actual = triangles.contains { $0.contains(p) }
        if actual != expected { Issue.record("Incorrect coverage at \(p)") }
      }
    }
  }

  @Test("Crossings between distinct sloped contours split at a fractional height")
  func slopedIntersections() {
    let fixture = CanvasFillFixture(
      "interleaved triangles",
      [
        [SIMD2(0, 0), SIMD2(12, 0), SIMD2(6, 12)],
        [SIMD2(0, 9), SIMD2(6, -3), SIMD2(12, 9)],
      ],
      96.75, 49.5
    )
    coverage(fixture, eo: false)
    coverage(fixture, eo: true)
  }

  @Test("Open contours close only for fills; explicit closes reset the current point")
  func openAndClosedPaths() {
    var path = Path()
    path.addLines([SIMD2(0, 0), SIMD2(8, 0), SIMD2(8, 8)])
    #expect(mesh(path).map(\.area) == [32])
    var context = GraphicsContext()
    context.stroke(path, with: .color(.black))
    let stroke = context.primitives.compactMap(Triangle.init)
    #expect(stroke.reduce(0) { $0 + $1.area } == 16)
    #expect(!stroke.contains { $0.contains(SIMD2(4, 4)) })
    path.closeSubpath()
    path.addLine(to: SIMD2(0, 8))
    path.addLine(to: SIMD2(8, 8))
    #expect(mesh(path).reduce(0) { $0 + $1.area } == 64)
  }

  @Test("Curved contours use the same winding and antialiasing policies")
  func curves() {
    var path = Path(ellipseIn: LayoutRect(x: 0, y: 0, width: 20, height: 20))
    path.addEllipse(in: LayoutRect(x: 5, y: 5, width: 10, height: 10))
    let solid = mesh(path)
    let ring = mesh(path, eo: true, aa: false)
    #expect(solid.contains { $0.contains(SIMD2(10, 10)) })
    #expect(!ring.contains { $0.contains(SIMD2(10, 10)) })
    #expect(ring.contains { $0.contains(SIMD2(2, 10)) })
    #expect(ring.allSatisfy { $0.mask == 0 })
    #expect(solid.contains { $0.mask != 0 })
  }

  @Test("Disjoint rectangles share y extents without quadratic pair or triangle growth")
  func disjointRectangles() {
    var path = Path()
    for i in 0..<4_096 {
      path.addRect(LayoutRect(x: Float(2 * i), y: 0, width: 1, height: 5))
    }
    #expect(mesh(path).count == 8_192)
    path.addRect(LayoutRect(x: 8_192, y: 0, width: 1, height: 5))
    #expect(mesh(path).isEmpty)
  }

  @Test("Dense crossings have bounded output and budget failures discard the entire fill")
  func densePaths() {
    func star(_ count: Int) -> Path {
      Path { path in
        for i in 0..<count {
          let angle = 2 * Double.pi * Double(i * (count / 2) % count) / Double(count)
          let x = Float(SerenaMath.cos(angle)) * 100
          let y = Float(SerenaMath.sin(angle)) * 100
          path.addLine(to: SIMD2(x, y))
        }
        path.closeSubpath()
      }
    }
    let small = mesh(star(31), eo: true)
    let dense = mesh(star(61), eo: true)
    #expect(!small.isEmpty && dense.count > small.count)
    #expect(dense.count <= 5 * small.count)
    var excessive = Path(LayoutRect(x: 200, y: 0, width: 10, height: 10))
    excessive.addPath(star(301))
    #expect(mesh(excessive, eo: true).isEmpty)
    let combined = excessive.canvasPrimitives(in: .zero, fill: .red, stroke: .blue, lineWidth: 1)
    #expect(combined.isEmpty)
  }
}
