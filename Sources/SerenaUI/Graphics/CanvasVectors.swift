internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

extension GraphicsContext {
  /// Fills all contours together, implicitly closing open contours.
  public mutating func fill(_ path: Path, with shading: Shading, style: FillStyle = .winding) {
    guard visible, !path.isEmpty else { return }
    let lines = PathTessellator.flatten(path.elements, forFill: true, scale: drawingScale)
    paint(lines, shading: shading, fill: style, stroke: nil)
  }

  public mutating func stroke(_ path: Path, with shading: Shading, lineWidth: Float = 1) {
    stroke(path, with: shading, style: StrokeStyle(lineWidth: lineWidth))
  }

  public mutating func stroke(_ path: Path, with shading: Shading, style: StrokeStyle) {
    guard visible, !path.isEmpty, style.lineWidth.isFinite, style.lineWidth > 0 else { return }
    let lines = PathTessellator.flatten(path.elements, forFill: true, scale: drawingScale)
    paint(lines, shading: shading, fill: .winding, stroke: style)
  }

  internal static func triangles(
    _ lines: [PathTessellator.FlattenedSubpath], transform: Transform,
    color: Color, style: FillStyle
  ) -> [CanvasPrimitive] {
    PathFill.triangles(transformed(lines, by: transform), style: style, color: color)
  }

  internal static func transformed(
    _ lines: [PathTessellator.FlattenedSubpath], by transform: Transform
  ) -> [PathTessellator.FlattenedSubpath] {
    if transform == .identity { return lines }
    var transformed: [PathTessellator.FlattenedSubpath] = []
    for line in lines {
      let vertices = line.points.map(transform.applying)
      guard vertices.allSatisfy(ShapeLayoutHelper.isFinitePoint) else { return [] }
      transformed.append(.init(points: vertices, isClosed: line.isClosed))
    }
    return transformed
  }

  private mutating func paint(
    _ lines: [PathTessellator.FlattenedSubpath], shading: Shading, fill: FillStyle,
    stroke: StrokeStyle?
  ) {
    guard !lines.isEmpty else { return }
    let gradient = shading.gradient(transform: transform, bounds: lines)
    let group = gradient != nil || !clips.isEmpty
    let color = gradient == nil ? shading.color.scaledOpacity(by: group ? 1 : opacity) : .white
    guard color.alpha > 0 else { return }
    let scale = drawingScale
    let matrix = transform
    let geometry: [CanvasPrimitive]
    if let stroke, animatesDashes, stroke.cycle > 0 {
      let cycle = stroke.cycle
      let pointCount = lines.reduce(0) { $0 + $1.points.count }
      let budget = PathFill.DashBudget()
      let animation = CanvasDrawing.Dash(
        color: color, cycle: cycle, scale: scale, pointCount: pointCount
      ) { delta in
        var sample = stroke
        let phase = Double(stroke.dashPhase.isFinite ? stroke.dashPhase : 0)
        let offset =
          phase.truncatingRemainder(dividingBy: cycle)
          + delta.truncatingRemainder(dividingBy: cycle)
        sample.dashPhase = Float(offset.truncatingRemainder(dividingBy: cycle))
        let polygons = PathStroke.outline(lines, style: sample, scale: scale, budget: budget)
        let frame = PathFill.triangles(
          Self.transformed(polygons, by: matrix), style: fill, color: color, budget: budget)
        return budget.failed ? nil : frame
      }
      geometry = [.drawing(CanvasDrawing(.dash(animation)))]
    } else {
      let polygons = stroke.map { PathStroke.outline(lines, style: $0, scale: scale) } ?? lines
      geometry = Self.triangles(polygons, transform: matrix, color: color, style: fill)
    }
    guard !geometry.isEmpty else { return }
    let edges = group ? CanvasDrawing.bounds(of: geometry) : .zero
    let start = primitives.count
    if group { command(.begin(opacity: opacity)) }
    if let gradient {
      command(.gradient(gradient, edges))
      command(.begin(mask: true))
    }
    primitives.append(contentsOf: geometry)
    if gradient != nil { command(.end) }
    if group { finishLayer(from: start, edges: edges) }
  }
}
