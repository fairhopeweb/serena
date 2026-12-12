import SerenaCore
import SerenaRender

extension SFNTColorRasterizer {
  static func resolveFillShader(
    paintOffset: Int,
    pixelTransform: Affine2D,
    ctx: inout RenderContext
  ) -> FillShader? {
    let rawBytes = ctx.colr.rawBytes
    let span = rawBytes.span
    guard paintOffset >= 0 && paintOffset < span.count,
      let format = try? span.readUInt8(at: paintOffset)
    else {
      return nil
    }
    switch format {
    case 2, 3:
      guard paintOffset + 5 <= span.count,
        let palIdx = try? span.readUInt16(at: paintOffset + 1),
        let alpha = try? span.readF2Dot14(at: paintOffset + 3)
      else {
        return nil
      }
      let s = ctx.colr.cpal.linearColor(
        paletteIndex: palIdx, alphaScale: alpha,
        foreground: ctx.foreground, usedForeground: &ctx.usedForeground
      )
      return .solid(SIMD4(s.x * s.w, s.y * s.w, s.z * s.w, s.w))
    case 4, 5:
      guard paintOffset + 16 <= span.count,
        let clRel = try? span.readUInt24(at: paintOffset + 1),
        let x0 = try? span.readInt16(at: paintOffset + 4),
        let y0 = try? span.readInt16(at: paintOffset + 6),
        let x1 = try? span.readInt16(at: paintOffset + 8),
        let y1 = try? span.readInt16(at: paintOffset + 10),
        let x2 = try? span.readInt16(at: paintOffset + 12),
        let y2 = try? span.readInt16(at: paintOffset + 14),
        let inv = pixelTransform.inverted(),
        let (extend, stops) = parseColorLine(
          span, offset: paintOffset + Int(clRel), isVar: format == 5, ctx: &ctx
        )
      else {
        return nil
      }
      let p0 = SIMD2(Float(x0), Float(y0))
      let u = SIMD2(Float(x1) - Float(x0), Float(y1) - Float(y0))
      let v = SIMD2(Float(x2) - Float(x0), Float(y2) - Float(y0))
      let n = SIMD2(-v.y, v.x)
      let nLen2 = n.x * n.x + n.y * n.y
      let d: SIMD2<Float> = nLen2 > 1e-8 ? (n * ((u.x * n.x + u.y * n.y) / nLen2)) : u
      return .linear(p0: p0, d: d, extend: extend, stops: stops, inv: inv)
    case 6, 7:
      guard paintOffset + 16 <= span.count,
        let clRel = try? span.readUInt24(at: paintOffset + 1),
        let x0 = try? span.readInt16(at: paintOffset + 4),
        let y0 = try? span.readInt16(at: paintOffset + 6),
        let r0 = try? span.readUInt16(at: paintOffset + 8),
        let x1 = try? span.readInt16(at: paintOffset + 10),
        let y1 = try? span.readInt16(at: paintOffset + 12),
        let r1 = try? span.readUInt16(at: paintOffset + 14),
        let inv = pixelTransform.inverted(),
        let (extend, stops) = parseColorLine(
          span, offset: paintOffset + Int(clRel), isVar: format == 7, ctx: &ctx
        )
      else {
        return nil
      }
      return .radial(
        c0: SIMD2(Float(x0), Float(y0)), r0: Float(r0),
        c1: SIMD2(Float(x1), Float(y1)), r1: Float(r1),
        extend: extend, stops: stops, inv: inv
      )
    default:
      return nil
    }
  }

  private static func parseColorLine(
    _ span: Span<UInt8>,
    offset: Int,
    isVar: Bool,
    ctx: inout RenderContext
  ) -> (extend: UInt8, stops: [ColorStop])? {
    guard offset >= 0 && offset + 3 <= span.count,
      let extend = try? span.readUInt8(at: offset),
      let numStopsRaw = try? span.readUInt16(at: offset + 1),
      numStopsRaw > 0 && numStopsRaw <= 256
    else {
      return nil
    }
    let n = Int(numStopsRaw)
    let stopStride = isVar ? 10 : 6
    let (stopsBytes, ov1) = n.multipliedReportingOverflow(by: stopStride)
    let (lineEnd, ov2) = (offset + 3).addingReportingOverflow(stopsBytes)
    guard !ov1 && !ov2 && lineEnd <= span.count else { return nil }
    var stops: [ColorStop] = []
    stops.reserveCapacity(n)
    for i in 0..<n {
      let p = offset + 3 + i * stopStride
      guard let stopOff = try? span.readF2Dot14(at: p),
        let palIdx = try? span.readUInt16(at: p + 2),
        let alpha = try? span.readF2Dot14(at: p + 4)
      else {
        return nil
      }
      let c = ctx.colr.cpal.linearColor(
        paletteIndex: palIdx, alphaScale: alpha,
        foreground: ctx.foreground, usedForeground: &ctx.usedForeground
      )
      stops.append(ColorStop(offset: stopOff, color: c))
    }
    stops.sort { $0.offset < $1.offset }
    return (extend, stops)
  }

  static func evaluateColorLine(t rawT: Float, extend: UInt8, stops: [ColorStop]) -> SIMD4<Float> {
    guard let first = stops.first, let last = stops.last, rawT.isFinite else { return .zero }
    let tMin = first.offset
    let tMax = last.offset
    let spanT = tMax - tMin
    var t = tMin
    if spanT > 1e-6 {
      let norm = (rawT - tMin) / spanT
      switch extend {
      case 1:
        t = tMin + (norm - norm.rounded(.down)) * spanT
      case 2:
        let period = norm - (norm * 0.5).rounded(.down) * 2.0
        t = tMin + (period <= 1.0 ? period : (2.0 - period)) * spanT
      default:
        t = min(max(rawT, tMin), tMax)
      }
    }
    var c = last.color
    if t <= first.offset {
      c = first.color
    } else if t < last.offset {
      for i in 0..<(stops.count - 1) {
        let a = stops[i]
        let b = stops[i + 1]
        if t >= a.offset && t <= b.offset {
          let denom = b.offset - a.offset
          let f: Float = denom > 1e-6 ? ((t - a.offset) / denom) : 0.0
          let pa = SIMD4(
            a.color.x * a.color.w, a.color.y * a.color.w, a.color.z * a.color.w, a.color.w
          )
          let pb = SIMD4(
            b.color.x * b.color.w, b.color.y * b.color.w, b.color.z * b.color.w, b.color.w
          )
          return pa * (1.0 - f) + pb * f
        }
      }
    }
    return SIMD4(c.x * c.w, c.y * c.w, c.z * c.w, c.w)
  }

  static func solveRadialT(
    p: SIMD2<Float>, c0: SIMD2<Float>, r0: Float, c1: SIMD2<Float>, r1: Float
  ) -> Float? {
    let cd = c1 - c0
    let dr = r1 - r0
    let dp = p - c0
    let a = cd.x * cd.x + cd.y * cd.y - dr * dr
    let hb = dp.x * cd.x + dp.y * cd.y + r0 * dr
    let c = dp.x * dp.x + dp.y * dp.y - r0 * r0
    if abs(a) <= 1e-6 {
      guard abs(hb) > 1e-6 else { return nil }
      let t = c / (2.0 * hb)
      return (r0 + t * dr >= 0.0) ? t : nil
    }
    let disc = hb * hb - a * c
    guard disc >= 0.0 else { return nil }
    let sq = disc.squareRoot()
    let t1 = (hb + sq) / a
    let t2 = (hb - sq) / a
    let hi = max(t1, t2)
    let lo = min(t1, t2)
    if r0 + hi * dr >= 0.0 { return hi }
    if r0 + lo * dr >= 0.0 { return lo }
    return nil
  }

  static func collectPaintBounds(
    colr: SFNTCOLRTable,
    paintOffset: Int,
    transform: Affine2D,
    depth: Int,
    traversal: inout PaintTraversalState,
    outlineProvider: (UInt32) -> GlyphOutline?,
    bounds: inout OutlineBounds
  ) {
    guard depth < maxPaintDepth && traversal.remainingPaints > 0 else { return }
    guard traversal.visiting.insert(paintOffset).inserted else { return }
    traversal.remainingPaints -= 1
    defer { traversal.visiting.remove(paintOffset) }

    let span = colr.rawBytes.span
    guard paintOffset >= 0 && paintOffset < span.count,
      let format = try? span.readUInt8(at: paintOffset)
    else {
      return
    }
    switch format {
    case 1:
      collectLayerBounds(
        colr: colr, span: span, paintOffset: paintOffset, transform: transform,
        depth: depth, traversal: &traversal, outlineProvider: outlineProvider, bounds: &bounds
      )
    case 10:
      guard paintOffset + 6 <= span.count, let gid = try? span.readUInt16(at: paintOffset + 4),
        let outline = outlineProvider(UInt32(gid)), !outline.isEmpty
      else {
        return
      }
      unionBounds(&bounds, outline.bounds, transform: transform)
    case 11:
      guard paintOffset + 3 <= span.count, let gid = try? span.readUInt16(at: paintOffset + 1),
        let next = colr.findV1PaintOffset(for: UInt32(gid))
      else {
        return
      }
      collectPaintBounds(
        colr: colr, paintOffset: next, transform: transform,
        depth: depth + 1, traversal: &traversal, outlineProvider: outlineProvider, bounds: &bounds
      )
    case 32:
      guard paintOffset + 8 <= span.count,
        let srcRel = try? span.readUInt24(at: paintOffset + 1),
        let dstRel = try? span.readUInt24(at: paintOffset + 5)
      else {
        return
      }
      collectPaintBounds(
        colr: colr, paintOffset: paintOffset + Int(dstRel), transform: transform,
        depth: depth + 1, traversal: &traversal, outlineProvider: outlineProvider, bounds: &bounds
      )
      collectPaintBounds(
        colr: colr, paintOffset: paintOffset + Int(srcRel), transform: transform,
        depth: depth + 1, traversal: &traversal, outlineProvider: outlineProvider, bounds: &bounds
      )
    default:
      if let (childOff, childXform) = decodeTransformPaint(
        span, format: format, offset: paintOffset, current: transform
      ) {
        collectPaintBounds(
          colr: colr, paintOffset: childOff, transform: childXform,
          depth: depth + 1, traversal: &traversal, outlineProvider: outlineProvider, bounds: &bounds
        )
      }
    }
  }

  private static func collectLayerBounds(
    colr: SFNTCOLRTable,
    span: Span<UInt8>,
    paintOffset: Int,
    transform: Affine2D,
    depth: Int,
    traversal: inout PaintTraversalState,
    outlineProvider: (UInt32) -> GlyphOutline?,
    bounds: inout OutlineBounds
  ) {
    guard paintOffset + 6 <= span.count,
      let n = try? span.readUInt8(at: paintOffset + 1),
      let firstRaw = try? span.readUInt32(at: paintOffset + 2), firstRaw <= 131_072
    else {
      return
    }
    let first = Int(firstRaw)
    let end = min(first + Int(n), colr.v1LayerOffsets.count)
    guard first < end else { return }
    for idx in first..<end {
      guard traversal.remainingPaints > 0 else { break }
      collectPaintBounds(
        colr: colr, paintOffset: colr.v1LayerOffsets[idx], transform: transform,
        depth: depth + 1, traversal: &traversal, outlineProvider: outlineProvider, bounds: &bounds
      )
    }
  }

  static func unionBounds(
    _ acc: inout OutlineBounds, _ b: OutlineBounds, transform: Affine2D
  ) {
    let corners = [
      transform.apply(SIMD2(b.minX, b.minY)),
      transform.apply(SIMD2(b.maxX, b.minY)),
      transform.apply(SIMD2(b.minX, b.maxY)),
      transform.apply(SIMD2(b.maxX, b.maxY)),
    ]
    for p in corners where p.x.isFinite && p.y.isFinite {
      acc.minX = min(acc.minX, p.x)
      acc.minY = min(acc.minY, p.y)
      acc.maxX = max(acc.maxX, p.x)
      acc.maxY = max(acc.maxY, p.y)
    }
  }
}

extension SFNTColorRasterizer {
  static func fillTarget(shader: FillShader, into target: inout LinearFramebuffer) {
    for y in 0..<target.height {
      for x in 0..<target.width {
        let src = shader.samplePremultiplied(px: Float(x) + 0.5, py: Float(y) + 0.5)
        if src.w > 0.0 || src.x > 0.0 || src.y > 0.0 || src.z > 0.0 {
          target.blendOver(x: x, y: y, source: src)
        }
      }
    }
  }

  static func buildEdges(from contours: [[QuadraticSegment]], transform: Affine2D) -> [Edge] {
    var edges: [Edge] = []
    for contour in contours {
      for seg in contour {
        let p0 = transform.apply(seg.p0)
        let p1 = transform.apply(seg.p1)
        let p2 = transform.apply(seg.p2)
        flattenQuad(p0: p0, p1: p1, p2: p2, depth: 0, into: &edges)
      }
    }
    return edges
  }

  private static func flattenQuad(
    p0: SIMD2<Float>, p1: SIMD2<Float>, p2: SIMD2<Float>, depth: Int, into edges: inout [Edge]
  ) {
    let midChord = (p0 + p2) * 0.5
    let errV = (p1 - midChord) * 0.5
    if errV.x * errV.x + errV.y * errV.y <= 0.0225 || depth >= 6 {
      appendEdge(from: p0, to: p2, into: &edges)
      return
    }
    let m01 = (p0 + p1) * 0.5
    let m12 = (p1 + p2) * 0.5
    let m = (m01 + m12) * 0.5
    flattenQuad(p0: p0, p1: m01, p2: m, depth: depth + 1, into: &edges)
    flattenQuad(p0: m, p1: m12, p2: p2, depth: depth + 1, into: &edges)
  }

  private static func appendEdge(
    from a: SIMD2<Float>, to b: SIMD2<Float>, into edges: inout [Edge]
  ) {
    guard a.x.isFinite && a.y.isFinite && b.x.isFinite && b.y.isFinite, a.y != b.y else { return }
    edges.append(Edge(x0: a.x, y0: a.y, x1: b.x, y1: b.y, dir: b.y > a.y ? 1 : -1))
  }

  static func rasterizeEdges(
    _ edges: [Edge], shader: FillShader, into target: inout LinearFramebuffer
  ) {
    guard !edges.isEmpty else { return }
    var mask = [Float](repeating: 0.0, count: target.width * target.height)
    rasterizeMask(edges, width: target.width, height: target.height, into: &mask)
    for y in 0..<target.height {
      for x in 0..<target.width {
        let cov = mask[y * target.width + x]
        if cov > 0.0 {
          let src = shader.samplePremultiplied(px: Float(x) + 0.5, py: Float(y) + 0.5) * cov
          target.blendOver(x: x, y: y, source: src)
        }
      }
    }
  }

  static func rasterizeMask(_ edges: [Edge], width: Int, height: Int, into mask: inout [Float]) {
    guard width > 0 && height > 0 else { return }
    var minY = Float.infinity
    var maxY = -Float.infinity
    for e in edges {
      minY = min(minY, min(e.y0, e.y1))
      maxY = max(maxY, max(e.y0, e.y1))
    }
    guard minY.isFinite && maxY.isFinite else { return }
    let loF = min(max(minY.rounded(.down), 0.0), Float(height))
    let hiF = min(max(maxY.rounded(.up), -1.0), Float(height - 1))
    guard loF.isFinite && hiF.isFinite && loF <= hiF else { return }
    let y0 = Int(loF)
    let y1 = Int(hiF)

    var hits = [Int](repeating: 0, count: width)
    var crossings: [(x: Double, dir: Int)] = []
    crossings.reserveCapacity(32)
    for py in y0...y1 {
      for i in 0..<width { hits[i] = 0 }
      for subY in 0..<4 {
        let sy = Float(py) + (Float(subY) + 0.5) * 0.25
        let syD = Double(sy)
        crossings.removeAll(keepingCapacity: true)
        for e in edges {
          if (sy >= e.y0 && sy < e.y1) || (sy >= e.y1 && sy < e.y0) {
            let dy = Double(e.y1) - Double(e.y0)
            guard dy != 0.0 else { continue }
            let x = Double(e.x0) + ((syD - Double(e.y0)) / dy) * (Double(e.x1) - Double(e.x0))
            if x.isFinite { crossings.append((x, e.dir)) }
          }
        }
        if crossings.isEmpty { continue }
        crossings.sort { $0.x < $1.x }
        accumulateSubScanline(crossings: crossings, width: width, hits: &hits)
      }
      let rowBase = py * width
      for x in 0..<width where hits[x] > 0 {
        mask[rowBase + x] = Float(hits[x]) * 0.0625
      }
    }
  }

  private static func accumulateSubScanline(
    crossings: [(x: Double, dir: Int)], width: Int, hits: inout [Int]
  ) {
    var winding = 0
    for idx in 0..<(crossings.count - 1) {
      winding += crossings[idx].dir
      guard winding != 0 else { continue }
      let spanStart = crossings[idx].x
      let spanEnd = crossings[idx + 1].x
      guard spanStart.isFinite && spanEnd.isFinite,
        spanEnd > 0.0 && spanStart < Double(width)
      else {
        continue
      }
      let loD = min(max(spanStart.rounded(.down), 0.0), Double(width - 1))
      let hiD = min(max(spanEnd.rounded(.up), 0.0), Double(width - 1))
      guard loD.isFinite && hiD.isFinite && loD <= hiD else { continue }
      let sx0 = Int(loD)
      let sx1 = Int(hiD)
      for px in sx0...sx1 {
        let base = Double(px)
        for subX in 0..<4 {
          let sx = base + (Double(subX) + 0.5) * 0.25
          if sx >= spanStart && sx < spanEnd { hits[px] += 1 }
        }
      }
    }
  }

  static func convertLinearPremulToStraightSRGB(_ fb: LinearFramebuffer) -> RGBA8Framebuffer {
    var out = RGBA8Framebuffer(width: fb.width, height: fb.height, clear: .clear)
    for y in 0..<fb.height {
      for x in 0..<fb.width {
        let px = fb.pixels[y * fb.width + x]
        let a = px.w.isFinite ? min(max(px.w, 0.0), 1.0) : 0.0
        if a <= 1e-6 { continue }
        let straight = SIMD4(px.x / a, px.y / a, px.z / a, a)
        out.setPixel(x: x, y: y, RGBA8Framebuffer.encodeSRGB(straight))
      }
    }
    return out
  }

  static func hashForegroundColor(_ c: Color) -> UInt64 {
    func normBits(_ v: Float) -> UInt32 {
      guard v.isFinite && v != 0.0 else { return 0 }
      return v.bitPattern
    }
    let lo = (UInt64(normBits(c.red)) << 32) | UInt64(normBits(c.green))
    let hi = (UInt64(normBits(c.blue)) << 32) | UInt64(normBits(c.alpha))
    var h: UInt64 = 0xCBF2_9CE4_8422_2325
    h ^= lo
    h &*= 0x0000_0100_0000_01B3
    h ^= hi
    h &*= 0x0000_0100_0000_01B3
    return h
  }
}
