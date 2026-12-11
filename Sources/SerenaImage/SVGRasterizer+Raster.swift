import SerenaRender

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
    halfWidth: Float,
    lineCap: LineCap = .butt,
    lineJoin: LineJoin = .miter,
    miterLimit: Float = 4.0
  ) -> [Edge] {
    guard halfWidth.isFinite && halfWidth > 0 else { return [] }
    let safeMiter = (miterLimit.isFinite && miterLimit >= 1.0) ? miterLimit : 4.0
    var edges: [Edge] = []
    for (points, closed) in subpaths {
      appendSubpathStrokeEdges(
        points: points,
        closed: closed,
        halfWidth: halfWidth,
        lineCap: lineCap,
        lineJoin: lineJoin,
        miterLimit: safeMiter,
        into: &edges
      )
    }
    return edges
  }

  private static func appendSubpathStrokeEdges(
    points rawPoints: [SIMD2<Float>],
    closed: Bool,
    halfWidth: Float,
    lineCap: LineCap,
    lineJoin: LineJoin,
    miterLimit: Float,
    into edges: inout [Edge]
  ) {
    guard let first = rawPoints.first, first.x.isFinite && first.y.isFinite else { return }
    let pts = cleanSubpathPoints(rawPoints, closed: closed)
    if pts.count < 2 {
      guard let center = pts.first else { return }
      if lineCap == .round {
        appendDisk(center: center, radius: halfWidth, into: &edges)
      } else if lineCap == .square {
        appendPositiveSquare(center: center, halfSide: halfWidth, into: &edges)
      }
      return
    }

    let segCount = closed ? pts.count : (pts.count - 1)
    var tangents: [SIMD2<Float>] = []
    tangents.reserveCapacity(segCount)
    for i in 0..<segCount {
      let a = pts[i]
      let b = pts[(i + 1) % pts.count]
      let delta = b - a
      let len = (delta.x * delta.x + delta.y * delta.y).squareRoot()
      let tangent = len > 1e-6 ? (delta * (1.0 / len)) : SIMD2<Float>(1, 0)
      tangents.append(tangent)
      let extendStart = !closed && lineCap == .square && i == 0
      let extendEnd = !closed && lineCap == .square && i == segCount - 1
      appendSegmentQuad(
        from: a,
        to: b,
        tangent: tangent,
        halfWidth: halfWidth,
        extendStart: extendStart,
        extendEnd: extendEnd,
        into: &edges
      )
    }

    if !closed && lineCap == .round {
      appendDisk(center: pts[0], radius: halfWidth, into: &edges)
      appendDisk(center: pts[pts.count - 1], radius: halfWidth, into: &edges)
    }

    let joinStart = closed ? 0 : 1
    let joinEnd = closed ? pts.count : (pts.count - 1)
    if joinStart < joinEnd {
      for idx in joinStart..<joinEnd {
        let prevSeg = (idx + segCount - 1) % segCount
        let nextSeg = idx % segCount
        appendJoinEdges(
          at: pts[idx],
          tIn: tangents[prevSeg],
          tOut: tangents[nextSeg],
          halfWidth: halfWidth,
          lineJoin: lineJoin,
          miterLimit: miterLimit,
          into: &edges
        )
      }
    }
  }

  private static func cleanSubpathPoints(
    _ rawPoints: [SIMD2<Float>],
    closed: Bool
  ) -> [SIMD2<Float>] {
    var pts: [SIMD2<Float>] = []
    pts.reserveCapacity(rawPoints.count)
    for p in rawPoints where p.x.isFinite && p.y.isFinite {
      if let last = pts.last {
        let d = p - last
        if (d.x * d.x + d.y * d.y) <= 1e-8 { continue }
      }
      pts.append(p)
    }
    if closed && pts.count >= 2 {
      let d = pts[pts.count - 1] - pts[0]
      if (d.x * d.x + d.y * d.y) <= 1e-8 {
        pts.removeLast()
      }
    }
    return pts
  }

  private static func appendSegmentQuad(
    from a: SIMD2<Float>,
    to b: SIMD2<Float>,
    tangent t: SIMD2<Float>,
    halfWidth: Float,
    extendStart: Bool,
    extendEnd: Bool,
    into edges: inout [Edge]
  ) {
    let aExt = extendStart ? (a - t * halfWidth) : a
    let bExt = extendEnd ? (b + t * halfWidth) : b
    let normal = SIMD2<Float>(-t.y * halfWidth, t.x * halfWidth)
    let q0 = aExt + normal
    let q1 = bExt + normal
    let q2 = bExt - normal
    let q3 = aExt - normal
    appendEdge(from: q0, to: q1, into: &edges)
    appendEdge(from: q1, to: q2, into: &edges)
    appendEdge(from: q2, to: q3, into: &edges)
    appendEdge(from: q3, to: q0, into: &edges)
  }

  private static func appendJoinEdges(
    at vertex: SIMD2<Float>,
    tIn: SIMD2<Float>,
    tOut: SIMD2<Float>,
    halfWidth: Float,
    lineJoin: LineJoin,
    miterLimit: Float,
    into edges: inout [Edge]
  ) {
    let cross = tIn.x * tOut.y - tIn.y * tOut.x
    let dot = tIn.x * tOut.x + tIn.y * tOut.y
    if abs(cross) < 1e-4 && dot > 0 { return }

    if lineJoin == .round {
      appendDisk(center: vertex, radius: halfWidth, into: &edges)
      return
    }
    guard abs(cross) >= 1e-5 else { return }

    let nIn = SIMD2<Float>(-tIn.y * halfWidth, tIn.x * halfWidth)
    let nOut = SIMD2<Float>(-tOut.y * halfWidth, tOut.x * halfWidth)
    let p1 = cross > 0 ? (vertex - nIn) : (vertex + nIn)
    let p2 = cross > 0 ? (vertex - nOut) : (vertex + nOut)
    appendPositiveTriangle(vertex, p1, p2, into: &edges)

    if lineJoin == .miter {
      let sinHalf = max((1.0 + dot) * 0.5, 0.0).squareRoot()
      if sinHalf > 1e-4 && (1.0 / sinHalf) <= miterLimit {
        let diff = p2 - p1
        let s = (diff.x * tOut.y - diff.y * tOut.x) / cross
        if s.isFinite {
          let miterPt = p1 + tIn * s
          appendPositiveTriangle(p1, miterPt, p2, into: &edges)
        }
      }
    }
  }

  /// Emits a positive-winding (`+1` under `appendEdge`) circular disk matching segment quads.
  private static func appendDisk(
    center: SIMD2<Float>,
    radius: Float,
    into edges: inout [Edge]
  ) {
    guard center.x.isFinite && center.y.isFinite && radius.isFinite && radius > 0 else { return }
    let rawSteps = (Double(radius) * 2.5).rounded(.up)
    let steps = rawSteps.isFinite ? Int(min(max(rawSteps, 12.0), 48.0)) : 48
    let stepAngle = -2.0 * Double.pi / Double(steps)
    var prev = SIMD2<Float>(center.x + radius, center.y)
    for i in 1...steps {
      let next: SIMD2<Float>
      if i == steps {
        next = SIMD2<Float>(center.x + radius, center.y)
      } else {
        let (s, c) = sinCos(stepAngle * Double(i))
        next = SIMD2<Float>(center.x + radius * Float(c), center.y + radius * Float(s))
      }
      appendEdge(from: prev, to: next, into: &edges)
      prev = next
    }
  }

  private static func appendPositiveSquare(
    center: SIMD2<Float>,
    halfSide h: Float,
    into edges: inout [Edge]
  ) {
    let p0 = SIMD2<Float>(center.x - h, center.y + h)
    let p1 = SIMD2<Float>(center.x + h, center.y + h)
    let p2 = SIMD2<Float>(center.x + h, center.y - h)
    let p3 = SIMD2<Float>(center.x - h, center.y - h)
    appendEdge(from: p0, to: p1, into: &edges)
    appendEdge(from: p1, to: p2, into: &edges)
    appendEdge(from: p2, to: p3, into: &edges)
    appendEdge(from: p3, to: p0, into: &edges)
  }

  private static func appendPositiveTriangle(
    _ a: SIMD2<Float>,
    _ b: SIMD2<Float>,
    _ c: SIMD2<Float>,
    into edges: inout [Edge]
  ) {
    let cross = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    guard cross.isFinite && abs(cross) > 1e-8 else { return }
    if cross < 0 {
      appendEdge(from: a, to: b, into: &edges)
      appendEdge(from: b, to: c, into: &edges)
      appendEdge(from: c, to: a, into: &edges)
    } else {
      appendEdge(from: a, to: c, into: &edges)
      appendEdge(from: c, to: b, into: &edges)
      appendEdge(from: b, to: a, into: &edges)
    }
  }
}

extension SVGRasterizer {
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
    var crossings: [(x: Double, dir: Int)] = []
    crossings.reserveCapacity(32)

    if spanWidth <= 256 {
      var inlineHits = InlineArray<256, Int>(repeating: 0)
      var hitsSpan = inlineHits.mutableSpan
      rasterizeScanlineRange(
        edges: edges.span,
        y0: y0,
        y1: y1,
        x0: x0,
        spanWidth: spanWidth,
        linColor: SIMD3(linR, linG, linB),
        effectiveAlpha: effectiveAlpha,
        fillRule: fillRule,
        crossings: &crossings,
        hits: &hitsSpan,
        into: &target
      )
    } else {
      var heapHits = [Int](repeating: 0, count: spanWidth)
      var hitsSpan = heapHits.mutableSpan
      rasterizeScanlineRange(
        edges: edges.span,
        y0: y0,
        y1: y1,
        x0: x0,
        spanWidth: spanWidth,
        linColor: SIMD3(linR, linG, linB),
        effectiveAlpha: effectiveAlpha,
        fillRule: fillRule,
        crossings: &crossings,
        hits: &hitsSpan,
        into: &target
      )
    }
  }

  private static func rasterizeScanlineRange(
    edges: Span<Edge>,
    y0: Int,
    y1: Int,
    x0: Int,
    spanWidth: Int,
    linColor: SIMD3<Float>,
    effectiveAlpha: Float,
    fillRule: FillRule,
    crossings: inout [(x: Double, dir: Int)],
    hits: inout MutableSpan<Int>,
    into target: inout LinearFramebuffer
  ) {
    for py in y0...y1 {
      for i in 0..<spanWidth {
        hits[i] = 0
      }
      for subY in 0..<4 {
        let sy = Float(py) + (Float(subY) + 0.5) * 0.25
        let syD = Double(sy)
        crossings.removeAll(keepingCapacity: true)
        for idx in edges.indices {
          let edge = edges[idx]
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
          crossings: crossings.span,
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
        let src = SIMD4<Float>(linColor.x * alpha, linColor.y * alpha, linColor.z * alpha, alpha)
        target.blendOver(x: x0 + dx, y: py, source: src)
      }
    }
  }

  /// Converts premultiplied linear `LinearFramebuffer` into straight sRGB `RGBA8Framebuffer`,
  /// matching the PNG/JPEG/WebP convention so downstream consumers never double-premultiply.
  internal static func encodeStraightSRGB(_ linear: LinearFramebuffer) -> RGBA8Framebuffer {
    var out = [UInt8](repeating: 0, count: linear.width * linear.height * 4)
    let pixels = linear.pixels.span
    for i in pixels.indices {
      let c = pixels[i]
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
    crossings: Span<(x: Double, dir: Int)>,
    x0: Int,
    spanWidth: Int,
    fillRule: FillRule,
    hits: inout MutableSpan<Int>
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
