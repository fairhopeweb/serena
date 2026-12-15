internal import SerenaCore
internal import SerenaRender

/// A retained drawing command produced by a graphics context.
public struct CanvasDrawing: Sendable, Equatable {
  package enum Command: Sendable, Equatable {
    case begin(
      opacity: Float = 1, mask: Bool = false, pivot: SIMD2<Float> = .zero,
      scale: SIMD2<Float> = SIMD2(1, 1), rotation: Float = 0)
    case end
    case gradient(CanvasGradient, SIMD4<Float>)
    case dash(Dash)
  }

  package let command: Command

  package init(_ command: Command) {
    self.command = command
  }

  package static func bounds(of primitives: [CanvasPrimitive]) -> SIMD4<Float> {
    var result = SIMD4<Float>.zero
    for primitive in primitives {
      guard let edges = bounds(of: primitive) else { continue }
      result = LayerPlanner.unionEdges(result, edges)
    }
    return result
  }

  package static func bounds(of primitive: CanvasPrimitive) -> SIMD4<Float>? {
    switch primitive {
    case .rect(let p, let size, _, _, _, _), .capsule(let p, let size, _, _, _, _):
      return SIMD4(p.x, p.y, p.x + size.x, p.y + size.y)
    case .circle(let p, let r, _, _, _):
      return SIMD4(p.x - r, p.y - r, p.x + r, p.y + r)
    case .line(let p, let q, let w, _):
      let r = w * 0.5
      return SIMD4(min(p.x, q.x) - r, min(p.y, q.y) - r, max(p.x, q.x) + r, max(p.y, q.y) + r)
    case .triangle(let p, let q, let r, _, _, _): return edges(p, q, r)
    case .drawing(let op):
      if case .dash(let mesh) = op.command { return mesh.edges }
      return nil
    case .text, .image: return nil
    }
  }
  static func edges(
    _ p: SIMD2<Float>, _ q: SIMD2<Float>, _ r: SIMD2<Float>
  ) -> SIMD4<Float> {
    SIMD4(
      min(p.x, q.x, r.x), min(p.y, q.y, r.y),
      max(p.x, q.x, r.x), max(p.y, q.y, r.y))
  }

}

/// A canvas ramp evaluates in gradient-local coordinates. The enclosing layer supplies
/// coverage via its path mask, leaving the four corner-radius lanes for the inverse matrix.
package struct CanvasGradient: Sendable, Equatable {
  package enum Kind: Float, Sendable, Equatable {
    case linear = -1
    case radial = -2
    case conic = -3
  }

  let stops: [GradientStop]
  let kind: Kind
  let mapping: HitTransform
  let parameters: SIMD2<Float>

  package init(
    stops: [GradientStop], kind: Kind, mapping: HitTransform, parameters: SIMD2<Float> = .zero
  ) {
    self.stops = stops.sorted { $0.location < $1.location }
    self.kind = kind
    self.mapping = mapping
    self.parameters = parameters
  }

  @RenderActor
  func emit(
    edges: SIMD4<Float>, in ctx: CanvasEmitter.Context,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard !stops.isEmpty, ctx.scale.isFinite, ctx.scale > 0 else { return }
    let matrix = SIMD4(mapping.a, mapping.c, mapping.b, mapping.d) / ctx.scale
    let offset = SIMD2(edges.x, edges.y) * ctx.scale
    let low = offset + ctx.originPx
    let extent = SIMD2(edges.z - edges.x, edges.w - edges.y) * ctx.scale
    let rect = SIMD4(low.x, low.y, extent.x, extent.y)
    guard low.x.isFinite, low.y.isFinite, extent.x > 0, extent.y > 0,
      (low.x + extent.x).isFinite, (low.y + extent.y).isFinite
    else { return }
    let origin = SIMD4(
      mapping.tx + offset.x * matrix.x + offset.y * matrix.y,
      mapping.ty + offset.x * matrix.z + offset.y * matrix.w,
      parameters.x, parameters.y)
    // Bound both dot products over the full tile, including the rasterizer's AA fringe.
    // A radial ramp also squares the resulting coordinates to obtain their length.
    let span = extent + 4
    let x = abs(matrix.x) * span.x + abs(matrix.y) * span.y + abs(origin.x)
    let y = abs(matrix.z) * span.x + abs(matrix.w) * span.y + abs(origin.y)
    guard x < 1e18, y < 1e18, abs(parameters.x) < 1e18, abs(parameters.y) < 1e18
    else { return }
    let last = max(stops.count - 1, 1)
    for i in 0..<last {
      let start = stops[i]
      let end = stops[min(i + 1, stops.count - 1)]
      let lower = start.location + (i > 0 ? 2 : 0)
      let upper = end.location + (i + 1 < last ? 2 : 0)
      instances.append(
        GPUInstance(
          rect: rect, radii: matrix,
          fill: CanvasEmitter.sanitizeColor(start.color).scaledOpacity(by: ctx.opacity).simd,
          border: CanvasEmitter.sanitizeColor(end.color).scaledOpacity(by: ctx.opacity).simd,
          params: SIMD4(lower, PrimitiveKind.radialGradient.shaderValue, kind.rawValue, upper),
          uv: origin, clip: ctx.clipPx, fade: ctx.clipFade))
    }
  }
}
