package import SerenaCore
internal import SerenaRender

extension CanvasDrawing {
  /// One immutable mesh bank shared by the committed node and all its render snapshots.
  /// Build increasingly fine powers of two so a budget limit always leaves a complete loop.
  package final class Dash: Sendable, Equatable {
    private struct Triangle: BitwiseCopyable, Sendable {
      let a: SIMD2<Float>
      let b: SIMD2<Float>
      let c: SIMD2<Float>
      let d: SIMD2<Float>?
      let mask: UInt32
    }

    private let color: Color
    private let cycle: Double
    private let triangles: [Triangle]
    private let frames: [Range<Int>]
    package let edges: SIMD4<Float>
    internal var frameCount: Int { frames.count }
    internal var triangleCount: Int { triangles.count }

    /// At most 65,536 compact triangles per loop and 128 tessellations, independent
    /// of the animation's duration or display refresh rate. Only lowering allocates.
    package init(
      color: Color, cycle: Double, scale: Float, pointCount: Int,
      mesh: (Double) -> [CanvasPrimitive]?
    ) {
      self.color = color
      self.cycle = cycle
      var data: [Triangle] = []
      var bounds = SIMD4<Float>.zero
      var offsets: [Range<Int>] = []
      let spacing = cycle * Double(scale.isFinite ? max(scale, 1) : 1)
      let target = min(128, max(2, Int(min(128, spacing / 0.15).rounded(.up))))
      let limit = min(128, max(2, 131_072 / max(pointCount, 1)))
      var count = 1
      while count <= limit {
        var refined: [Range<Int>] = []
        let mark = data.count
        let priorBounds = bounds
        for index in 0..<count {
          if count > 1, index.isMultiple(of: 2) {
            refined.append(offsets[index / 2])
            continue
          }
          guard let frame = mesh(Double(index) * cycle / Double(count)),
            frame.count <= 65_536 - data.count
          else { break }
          let start = data.count
          for case .triangle(let p, let q, let r, _, let mask, let d) in frame {
            data.append(Triangle(a: p, b: q, c: r, d: d, mask: mask))
            bounds = LayerPlanner.unionEdges(bounds, CanvasDrawing.edges(p, q, r))
          }
          refined.append(start..<data.count)
        }
        guard refined.count == count else {
          data.removeLast(data.count - mark)
          bounds = priorBounds
          break
        }
        offsets = refined
        if count >= target { break }
        count *= 2
      }
      self.edges = bounds
      self.triangles = data
      self.frames = offsets
    }

    @RenderActor
    internal func emit(
      phase: Double, in ctx: CanvasEmitter.Context, into instances: inout UniqueArray<GPUInstance>
    ) {
      guard !frames.isEmpty, cycle.isFinite, cycle > 0 else { return }
      let wrapped = phase.isFinite ? phase.truncatingRemainder(dividingBy: cycle) / cycle : 0
      let index = Int((wrapped * Double(frames.count)).rounded()) & (frames.count - 1)
      let frame = frames[index]
      var i = frame.lowerBound
      while i < frame.upperBound {
        let t = triangles[i]
        i += 1
        CanvasEmitter.emitTriangle(
          p0: t.a, p1: t.b, p2: t.c, fill: color, aaEdgeMask: t.mask, fourth: t.d,
          in: ctx, into: &instances)
      }
    }

    package static func == (lhs: Dash, rhs: Dash) -> Bool { lhs === rhs }
  }
}
