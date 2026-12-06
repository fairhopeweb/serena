import SerenaRef

extension SVGRasterizer {
  internal static func buildFillEdges(from subpaths: [([SIMD2<Float>], Bool)]) -> [Edge] {
    var edges: [Edge] = []
    for (points, _) in subpaths {
      guard points.count >= 2 else { continue }
      for i in 0..<points.count {
        appendEdge(from: points[i], to: points[(i + 1) % points.count], into: &edges)
      }
    }
    return edges
  }

  internal static func buildStrokeEdges(
    from subpaths: [([SIMD2<Float>], Bool)],
    halfWidth: Float
  ) -> [Edge] {
    var edges: [Edge] = []
    for (points, closed) in subpaths {
      guard points.count >= 2 else { continue }
      let segCount = closed ? points.count : (points.count - 1)
      for i in 0..<segCount {
        let a = points[i]
        let b = points[(i + 1) % points.count]
        let delta = b - a
        let lenSq = delta.x * delta.x + delta.y * delta.y
        if lenSq <= 1e-8 { continue }
        let invLen = 1.0 / lenSq.squareRoot()
        let normal = SIMD2<Float>(-delta.y * invLen * halfWidth, delta.x * invLen * halfWidth)
        let q0 = a + normal
        let q1 = b + normal
        let q2 = b - normal
        let q3 = a - normal
        appendEdge(from: q0, to: q1, into: &edges)
        appendEdge(from: q1, to: q2, into: &edges)
        appendEdge(from: q2, to: q3, into: &edges)
        appendEdge(from: q3, to: q0, into: &edges)
      }
    }
    return edges
  }

  /// 4×4 supersampled scanline rasterizer compositing into premultiplied linear `target`.
  internal static func rasterizeEdges(
    _ edges: [Edge],
    color: SVGColor,
    effectiveAlpha: Float,
    fillRule: FillRule,
    into target: inout LinearFramebuffer
  ) {
    guard !edges.isEmpty && target.width > 0 && target.height > 0 else { return }
    var minX = Float.infinity
    var maxX = -Float.infinity
    var minY = Float.infinity
    var maxY = -Float.infinity
    for edge in edges {
      minX = min(minX, min(edge.x0, edge.x1))
      maxX = max(maxX, max(edge.x0, edge.x1))
      minY = min(minY, min(edge.y0, edge.y1))
      maxY = max(maxY, max(edge.y0, edge.y1))
    }
    guard minX.isFinite && maxX.isFinite && minY.isFinite && maxY.isFinite else { return }
    let clampedMinX = min(max(minX.rounded(.down), 0.0), Float(target.width))
    let clampedMaxX = min(max(maxX.rounded(.up), -1.0), Float(target.width - 1))
    let clampedMinY = min(max(minY.rounded(.down), 0.0), Float(target.height))
    let clampedMaxY = min(max(maxY.rounded(.up), -1.0), Float(target.height - 1))
    let x0 = Int(clampedMinX)
    let x1 = Int(clampedMaxX)
    let y0 = Int(clampedMinY)
    let y1 = Int(clampedMaxY)
    guard x0 <= x1 && y0 <= y1 else { return }

    let linR = RGBA8Framebuffer.srgbToLinear(color.r)
    let linG = RGBA8Framebuffer.srgbToLinear(color.g)
    let linB = RGBA8Framebuffer.srgbToLinear(color.b)
    let spanWidth = x1 - x0 + 1
    var hits = [Int](repeating: 0, count: spanWidth)
    var crossings: [(x: Double, dir: Int)] = []
    crossings.reserveCapacity(32)

    for py in y0...y1 {
      for i in 0..<spanWidth {
        hits[i] = 0
      }
      for subY in 0..<4 {
        let sy = Float(py) + (Float(subY) + 0.5) * 0.25
        let syD = Double(sy)
        crossings.removeAll(keepingCapacity: true)
        for edge in edges {
          if (sy >= edge.y0 && sy < edge.y1) || (sy >= edge.y1 && sy < edge.y0) {
            let dy = Double(edge.y1) - Double(edge.y0)
            guard dy != 0.0 else { continue }
            let t = (syD - Double(edge.y0)) / dy
            let x = Double(edge.x0) + t * (Double(edge.x1) - Double(edge.x0))
            if x.isFinite {
              crossings.append((x: x, dir: edge.dir))
            }
          }
        }
        if crossings.isEmpty { continue }
        crossings.sort { $0.x < $1.x }
        accumulateSubScanline(
          crossings: crossings,
          x0: x0,
          spanWidth: spanWidth,
          fillRule: fillRule,
          hits: &hits
        )
      }
      for dx in 0..<spanWidth {
        let h = hits[dx]
        if h == 0 { continue }
        let alpha = effectiveAlpha * (Float(h) * 0.0625)
        let src = SIMD4<Float>(linR * alpha, linG * alpha, linB * alpha, alpha)
        target.blendOver(x: x0 + dx, y: py, source: src)
      }
    }
  }

  /// Converts premultiplied linear `LinearFramebuffer` into straight sRGB `RGBA8Framebuffer`,
  /// matching the PNG/JPEG/WebP convention so downstream `MipmapChain` never double-premultiplies.
  internal static func encodeStraightSRGB(_ linear: LinearFramebuffer) -> RGBA8Framebuffer {
    var out = [UInt8](repeating: 0, count: linear.width * linear.height * 4)
    for i in 0..<linear.pixels.count {
      let c = linear.pixels[i]
      let straight: SIMD4<Float>
      if c.w > 1e-6 {
        let invA = 1.0 / c.w
        straight = SIMD4(c.x * invA, c.y * invA, c.z * invA, c.w)
      } else {
        straight = .zero
      }
      let px = RGBA8Framebuffer.encodeSRGB(straight)
      let o = i * 4
      out[o] = px.r
      out[o + 1] = px.g
      out[o + 2] = px.b
      out[o + 3] = px.a
    }
    return RGBA8Framebuffer(width: linear.width, height: linear.height, bytes: out)
  }

  private static func accumulateSubScanline(
    crossings: [(x: Double, dir: Int)],
    x0: Int,
    spanWidth: Int,
    fillRule: FillRule,
    hits: inout [Int]
  ) {
    var crossIdx = 0
    var winding = 0
    let count = crossings.count
    for dx in 0..<spanWidth {
      let baseX = Double(x0 + dx)
      for subX in 0..<4 {
        let sx = baseX + (Double(subX) + 0.5) * 0.25
        while crossIdx < count && crossings[crossIdx].x <= sx {
          winding += crossings[crossIdx].dir
          crossIdx += 1
        }
        let inside = fillRule == .nonZero ? (winding != 0) : ((winding & 1) != 0)
        if inside {
          hits[dx] += 1
        }
      }
    }
  }

  private static func appendEdge(from a: SIMD2<Float>, to b: SIMD2<Float>, into edges: inout [Edge])
  {
    guard a.x.isFinite && a.y.isFinite && b.x.isFinite && b.y.isFinite else { return }
    if a.y == b.y { return }
    let dir = b.y > a.y ? 1 : -1
    edges.append(Edge(x0: a.x, y0: a.y, x1: b.x, y1: b.y, dir: dir))
  }
}
