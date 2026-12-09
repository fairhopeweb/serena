import SerenaCore
import SerenaRef

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(ucrt)
  private import ucrt
#endif

extension SFNTColorRasterizer {
  static func rasterize(
    colr: SFNTCOLRTable,
    glyphID: UInt32,
    pixelSize: Float,
    foregroundColor: Color,
    faceID: UInt64,
    unitsPerEm: UInt16,
    outlineProvider: (UInt32) -> GlyphOutline?
  ) -> ColorGlyphBitmap? {
    let scale = pixelSize / Float(max(Int(unitsPerEm), 1))
    guard scale.isFinite && scale > 0.0 else { return nil }
    let v1Paint = colr.findV1PaintOffset(for: glyphID)
    let v0Base = v1Paint == nil ? colr.findV0BaseGlyph(for: glyphID) : nil
    guard v1Paint != nil || v0Base != nil else { return nil }

    guard
      let bounds = computeGlyphBounds(
        colr: colr, v1Paint: v1Paint, v0Base: v0Base, outlineProvider: outlineProvider
      )
    else {
      return nil
    }
    let origX = (bounds.minX * scale).rounded(.down) - 1.0
    let origY = (bounds.maxY * scale).rounded(.up) + 1.0
    let spanW = ((bounds.maxX * scale).rounded(.up) + 1.0 - origX).rounded(.up)
    let spanH = (origY - ((bounds.minY * scale).rounded(.down) - 1.0)).rounded(.up)
    guard origX.isFinite && origY.isFinite && spanW.isFinite && spanH.isFinite,
      spanW > 0.0 && spanH > 0.0
    else {
      return nil
    }
    let width = Int(min(spanW, Float(maxBitmapDimension)))
    let height = Int(min(spanH, Float(maxBitmapDimension)))
    guard width > 0 && height > 0 else { return nil }

    var linearFB = LinearFramebuffer(width: width, height: height, clear: .zero)
    var ctx = RenderContext(
      colr: colr, foreground: foregroundColor, scale: scale, originX: origX, originY: origY
    )
    if let paintOff = v1Paint {
      var traversal = PaintTraversalState()
      renderPaint(
        paintOffset: paintOff, transform: .identity, depth: 0,
        traversal: &traversal, outlineProvider: outlineProvider, ctx: &ctx, into: &linearFB
      )
    } else if let base = v0Base {
      renderV0(base: base, outlineProvider: outlineProvider, ctx: &ctx, into: &linearFB)
    }

    let rgba = convertLinearPremulToStraightSRGB(linearFB)
    let scaledPx = (pixelSize * 4.0).rounded()
    let sizeBucket = UInt32(scaledPx.isFinite ? min(max(scaledPx, 1.0), 65_535.0) : 65_535.0)
    let fgHash: UInt64 = ctx.usedForeground ? hashForegroundColor(foregroundColor) : 0
    let key = SFNTColorTables.cacheKey(
      faceID: faceID, glyphID: glyphID, sizeBucket: sizeBucket, paletteIndex: 0,
      usedForeground: ctx.usedForeground, foregroundHash: fgHash
    )
    return ColorGlyphBitmap(
      framebuffer: rgba, bearingX: origX, bearingY: origY,
      displayWidth: Float(width), displayHeight: Float(height), cacheKey: key
    )
  }

  private static func computeGlyphBounds(
    colr: SFNTCOLRTable,
    v1Paint: Int?,
    v0Base: SFNTCOLRTable.BaseGlyphV0?,
    outlineProvider: (UInt32) -> GlyphOutline?
  ) -> OutlineBounds? {
    var bounds = OutlineBounds(
      minX: Float.greatestFiniteMagnitude,
      minY: Float.greatestFiniteMagnitude,
      maxX: -Float.greatestFiniteMagnitude,
      maxY: -Float.greatestFiniteMagnitude
    )
    if let paintOff = v1Paint {
      var traversal = PaintTraversalState()
      collectPaintBounds(
        colr: colr, paintOffset: paintOff, transform: .identity, depth: 0,
        traversal: &traversal, outlineProvider: outlineProvider, bounds: &bounds
      )
    } else if let base = v0Base {
      let end = min(base.firstLayer + base.numLayers, colr.v0Layers.count)
      if base.firstLayer < end {
        for idx in base.firstLayer..<end {
          let layer = colr.v0Layers[idx]
          if let outline = outlineProvider(UInt32(layer.glyphID)), !outline.isEmpty {
            unionBounds(&bounds, outline.bounds, transform: .identity)
          }
        }
      }
    }
    guard bounds.minX <= bounds.maxX && bounds.minY <= bounds.maxY else { return nil }
    return bounds
  }

  private static func renderV0(
    base: SFNTCOLRTable.BaseGlyphV0,
    outlineProvider: (UInt32) -> GlyphOutline?,
    ctx: inout RenderContext,
    into target: inout LinearFramebuffer
  ) {
    let end = min(base.firstLayer + base.numLayers, ctx.colr.v0Layers.count)
    guard base.firstLayer < end else { return }
    let xform = ctx.fontToPixel(.identity)
    for idx in base.firstLayer..<end {
      let layer = ctx.colr.v0Layers[idx]
      guard let outline = outlineProvider(UInt32(layer.glyphID)), !outline.isEmpty else {
        continue
      }
      let straight = ctx.colr.cpal.linearColor(
        paletteIndex: layer.paletteIndex, alphaScale: 1.0,
        foreground: ctx.foreground, usedForeground: &ctx.usedForeground
      )
      guard straight.w > 0.0 else { continue }
      let premul = SIMD4(
        straight.x * straight.w, straight.y * straight.w, straight.z * straight.w, straight.w
      )
      let edges = buildEdges(from: outline.contours, transform: xform)
      rasterizeEdges(edges, shader: .solid(premul), into: &target)
    }
  }

  private static func renderPaint(
    paintOffset: Int,
    transform: Affine2D,
    depth: Int,
    traversal: inout PaintTraversalState,
    outlineProvider: (UInt32) -> GlyphOutline?,
    ctx: inout RenderContext,
    into target: inout LinearFramebuffer
  ) {
    guard depth < maxPaintDepth && traversal.remainingPaints > 0 else { return }
    guard traversal.visiting.insert(paintOffset).inserted else { return }
    traversal.remainingPaints -= 1
    defer { traversal.visiting.remove(paintOffset) }

    let rawBytes = ctx.colr.rawBytes
    let span = rawBytes.span
    guard paintOffset >= 0 && paintOffset < span.count,
      let format = try? span.readUInt8(at: paintOffset)
    else {
      return
    }
    switch format {
    case 1:
      renderPaintLayers(
        span: span, paintOffset: paintOffset, transform: transform, depth: depth,
        traversal: &traversal, outlineProvider: outlineProvider, ctx: &ctx, into: &target
      )
    case 2...7:
      let pixelXform = ctx.fontToPixel(transform)
      if let shader = resolveFillShader(
        paintOffset: paintOffset, pixelTransform: pixelXform, ctx: &ctx
      ) {
        fillTarget(shader: shader, into: &target)
      }
    case 10:
      guard paintOffset + 6 <= span.count,
        let childRel = try? span.readUInt24(at: paintOffset + 1),
        let gid = try? span.readUInt16(at: paintOffset + 4)
      else {
        return
      }
      renderPaintGlyph(
        childPaintOffset: paintOffset + Int(childRel), glyphID: UInt32(gid),
        transform: transform, depth: depth + 1, traversal: &traversal,
        outlineProvider: outlineProvider, ctx: &ctx, into: &target
      )
    case 11:
      guard paintOffset + 3 <= span.count, let gid = try? span.readUInt16(at: paintOffset + 1),
        let targetOff = ctx.colr.findV1PaintOffset(for: UInt32(gid))
      else {
        return
      }
      renderPaint(
        paintOffset: targetOff, transform: transform, depth: depth + 1,
        traversal: &traversal, outlineProvider: outlineProvider, ctx: &ctx, into: &target
      )
    case 32:
      renderPaintComposite(
        paintOffset: paintOffset, transform: transform, depth: depth,
        traversal: &traversal, outlineProvider: outlineProvider, ctx: &ctx, into: &target
      )
    default:
      if let (childOff, childXform) = decodeTransformPaint(
        span, format: format, offset: paintOffset, current: transform
      ) {
        renderPaint(
          paintOffset: childOff, transform: childXform, depth: depth + 1,
          traversal: &traversal, outlineProvider: outlineProvider, ctx: &ctx, into: &target
        )
      }
    }
  }

  private static func renderPaintLayers(
    span: Span<UInt8>,
    paintOffset: Int,
    transform: Affine2D,
    depth: Int,
    traversal: inout PaintTraversalState,
    outlineProvider: (UInt32) -> GlyphOutline?,
    ctx: inout RenderContext,
    into target: inout LinearFramebuffer
  ) {
    guard paintOffset + 6 <= span.count,
      let numLayers = try? span.readUInt8(at: paintOffset + 1),
      let firstIdxRaw = try? span.readUInt32(at: paintOffset + 2), firstIdxRaw <= 131_072
    else {
      return
    }
    let first = Int(firstIdxRaw)
    let end = min(first + Int(numLayers), ctx.colr.v1LayerOffsets.count)
    guard first < end else { return }
    for idx in first..<end {
      guard traversal.remainingPaints > 0 else { break }
      renderPaint(
        paintOffset: ctx.colr.v1LayerOffsets[idx], transform: transform, depth: depth + 1,
        traversal: &traversal, outlineProvider: outlineProvider, ctx: &ctx, into: &target
      )
    }
  }

  private static func renderPaintGlyph(
    childPaintOffset: Int,
    glyphID: UInt32,
    transform: Affine2D,
    depth: Int,
    traversal: inout PaintTraversalState,
    outlineProvider: (UInt32) -> GlyphOutline?,
    ctx: inout RenderContext,
    into target: inout LinearFramebuffer
  ) {
    guard depth < maxPaintDepth && traversal.remainingPaints > 0,
      let outline = outlineProvider(glyphID), !outline.isEmpty
    else {
      return
    }
    let pixelXform = ctx.fontToPixel(transform)
    let edges = buildEdges(from: outline.contours, transform: pixelXform)
    guard !edges.isEmpty else { return }

    if let shader = resolveFillShader(
      paintOffset: childPaintOffset, pixelTransform: pixelXform, ctx: &ctx
    ) {
      rasterizeEdges(edges, shader: shader, into: &target)
      return
    }
    var layerBuf = LinearFramebuffer(width: target.width, height: target.height, clear: .zero)
    renderPaint(
      paintOffset: childPaintOffset, transform: transform, depth: depth + 1,
      traversal: &traversal, outlineProvider: outlineProvider, ctx: &ctx, into: &layerBuf
    )
    var mask = [Float](repeating: 0.0, count: target.width * target.height)
    rasterizeMask(edges, width: target.width, height: target.height, into: &mask)
    for y in 0..<target.height {
      for x in 0..<target.width {
        let cov = mask[y * target.width + x]
        if cov > 0.0 {
          target.blendOver(x: x, y: y, source: layerBuf.pixels[y * target.width + x] * cov)
        }
      }
    }
  }

  private static func renderPaintComposite(
    paintOffset: Int,
    transform: Affine2D,
    depth: Int,
    traversal: inout PaintTraversalState,
    outlineProvider: (UInt32) -> GlyphOutline?,
    ctx: inout RenderContext,
    into target: inout LinearFramebuffer
  ) {
    guard traversal.remainingPaints > 0 else { return }
    let rawBytes = ctx.colr.rawBytes
    let span = rawBytes.span
    guard paintOffset + 8 <= span.count,
      let srcRel = try? span.readUInt24(at: paintOffset + 1),
      let mode = try? span.readUInt8(at: paintOffset + 4),
      let dstRel = try? span.readUInt24(at: paintOffset + 5)
    else {
      return
    }
    var dstBuf = LinearFramebuffer(width: target.width, height: target.height, clear: .zero)
    var srcBuf = LinearFramebuffer(width: target.width, height: target.height, clear: .zero)
    renderPaint(
      paintOffset: paintOffset + Int(dstRel), transform: transform, depth: depth + 1,
      traversal: &traversal, outlineProvider: outlineProvider, ctx: &ctx, into: &dstBuf
    )
    renderPaint(
      paintOffset: paintOffset + Int(srcRel), transform: transform, depth: depth + 1,
      traversal: &traversal, outlineProvider: outlineProvider, ctx: &ctx, into: &srcBuf
    )
    for y in 0..<target.height {
      for x in 0..<target.width {
        let i = y * target.width + x
        let blended = compositePixel(src: srcBuf.pixels[i], dst: dstBuf.pixels[i], mode: mode)
        if blended.w > 0.0 || blended.x > 0.0 || blended.y > 0.0 || blended.z > 0.0 {
          target.blendOver(x: x, y: y, source: blended)
        }
      }
    }
  }
}

extension SFNTColorRasterizer {
  private static func compositePixel(
    src s: SIMD4<Float>,
    dst d: SIMD4<Float>,
    mode: UInt8
  ) -> SIMD4<Float> {
    let sa = s.w
    let da = d.w
    switch mode {
    case 0: return .zero
    case 1: return s
    case 2: return d
    case 3: return s + d * (1.0 - sa)
    case 4: return d + s * (1.0 - da)
    case 5: return s * da
    case 6: return d * sa
    case 7: return s * (1.0 - da)
    case 8: return d * (1.0 - sa)
    case 9: return s * da + d * (1.0 - sa)
    case 10: return d * sa + s * (1.0 - da)
    case 11: return s * (1.0 - da) + d * (1.0 - sa)
    case 12:
      return SIMD4(
        min(s.x + d.x, 1.0), min(s.y + d.y, 1.0), min(s.z + d.z, 1.0), min(sa + da, 1.0)
      )
    case 13: return s + d - s * d
    case 19: return compositeHardLight(src: s, dst: d)
    case 23:
      let rgb =
        SIMD3(s.x, s.y, s.z) * SIMD3(d.x, d.y, d.z)
        + SIMD3(s.x, s.y, s.z) * (1.0 - da) + SIMD3(d.x, d.y, d.z) * (1.0 - sa)
      return SIMD4(rgb.x, rgb.y, rgb.z, sa + da - sa * da)
    default: return s + d * (1.0 - sa)
    }
  }

  private static func compositeHardLight(src s: SIMD4<Float>, dst d: SIMD4<Float>) -> SIMD4<Float> {
    let sa = s.w
    let da = d.w
    guard sa > 1e-6 && da > 1e-6 else { return s + d * (1.0 - sa) }
    func channel(_ cs: Float, _ cd: Float) -> Float {
      cs <= 0.5 ? (2.0 * cs * cd) : (1.0 - 2.0 * (1.0 - cs) * (1.0 - cd))
    }
    let br = channel(s.x / sa, d.x / da)
    let bg = channel(s.y / sa, d.y / da)
    let bb = channel(s.z / sa, d.z / da)
    let factor = sa * da
    return SIMD4(
      s.x * (1.0 - da) + d.x * (1.0 - sa) + factor * br,
      s.y * (1.0 - da) + d.y * (1.0 - sa) + factor * bg,
      s.z * (1.0 - da) + d.z * (1.0 - sa) + factor * bb,
      sa + da - factor
    )
  }
}

extension SFNTColorRasterizer {
  static func decodeTransformPaint(
    _ span: Span<UInt8>,
    format: UInt8,
    offset: Int,
    current: Affine2D
  ) -> (childOffset: Int, transform: Affine2D)? {
    guard offset + 4 <= span.count, let childRel = try? span.readUInt24(at: offset + 1) else {
      return nil
    }
    let childOff = offset + Int(childRel)
    guard let local = decodeLocalTransform(span, format: format, offset: offset) else {
      return nil
    }
    return (childOff, current.concatenating(local))
  }

  private static func decodeLocalTransform(
    _ span: Span<UInt8>, format: UInt8, offset: Int
  ) -> Affine2D? {
    switch format {
    case 12, 13:
      guard offset + 7 <= span.count, let tRel = try? span.readUInt24(at: offset + 4) else {
        return nil
      }
      let tOff = offset + Int(tRel)
      guard tOff + 24 <= span.count,
        let xx = try? span.readFixed(at: tOff), let yx = try? span.readFixed(at: tOff + 4),
        let xy = try? span.readFixed(at: tOff + 8), let yy = try? span.readFixed(at: tOff + 12),
        let dx = try? span.readFixed(at: tOff + 16), let dy = try? span.readFixed(at: tOff + 20)
      else {
        return nil
      }
      return Affine2D(a: xx, b: yx, c: xy, d: yy, tx: dx, ty: dy)
    case 14, 15:
      guard offset + 8 <= span.count,
        let dx = try? span.readInt16(at: offset + 4),
        let dy = try? span.readInt16(at: offset + 6)
      else {
        return nil
      }
      return Affine2D(a: 1, b: 0, c: 0, d: 1, tx: Float(dx), ty: Float(dy))
    case 16, 17, 18, 19, 20, 21, 22, 23:
      return decodeScaleTransform(span, format: format, offset: offset)
    case 24, 25, 26, 27, 28, 29, 30, 31:
      return decodeRotateSkewTransform(span, format: format, offset: offset)
    default:
      return nil
    }
  }

  private static func decodeScaleTransform(
    _ span: Span<UInt8>, format: UInt8, offset: Int
  ) -> Affine2D? {
    let uniform = format >= 20
    let around = (format == 18 || format == 19 || format == 22 || format == 23)
    guard offset + (uniform ? 6 : 8) <= span.count,
      let sx = try? span.readF2Dot14(at: offset + 4)
    else {
      return nil
    }
    let sy: Float
    let centerOff: Int
    if uniform {
      sy = sx
      centerOff = offset + 6
    } else {
      guard let rawSY = try? span.readF2Dot14(at: offset + 6) else { return nil }
      sy = rawSY
      centerOff = offset + 8
    }
    let m = Affine2D(a: sx, b: 0, c: 0, d: sy, tx: 0, ty: 0)
    guard around else { return m }
    guard centerOff + 4 <= span.count,
      let cx = try? span.readInt16(at: centerOff),
      let cy = try? span.readInt16(at: centerOff + 2)
    else {
      return nil
    }
    return aroundCenter(m, cx: Float(cx), cy: Float(cy))
  }

  private static func decodeRotateSkewTransform(
    _ span: Span<UInt8>, format: UInt8, offset: Int
  ) -> Affine2D? {
    if format <= 27 {
      let around = format >= 26
      guard offset + (around ? 10 : 6) <= span.count,
        let halfTurns = try? span.readF2Dot14(at: offset + 4)
      else {
        return nil
      }
      let rad = halfTurns * Float.pi
      let m = Affine2D(a: cosf(rad), b: sinf(rad), c: -sinf(rad), d: cosf(rad), tx: 0, ty: 0)
      guard around else { return m }
      guard let cx = try? span.readInt16(at: offset + 6),
        let cy = try? span.readInt16(at: offset + 8)
      else {
        return nil
      }
      return aroundCenter(m, cx: Float(cx), cy: Float(cy))
    }
    let around = format >= 30
    guard offset + (around ? 12 : 8) <= span.count,
      let ax = try? span.readF2Dot14(at: offset + 4),
      let ay = try? span.readF2Dot14(at: offset + 6)
    else {
      return nil
    }
    let b = tanf(ay * Float.pi)
    let c = tanf(-ax * Float.pi)
    guard b.isFinite && c.isFinite else { return nil }
    let m = Affine2D(a: 1, b: b, c: c, d: 1, tx: 0, ty: 0)
    guard around else { return m }
    guard let cx = try? span.readInt16(at: offset + 8),
      let cy = try? span.readInt16(at: offset + 10)
    else {
      return nil
    }
    return aroundCenter(m, cx: Float(cx), cy: Float(cy))
  }

  private static func aroundCenter(_ m: Affine2D, cx: Float, cy: Float) -> Affine2D {
    let toCenter = Affine2D(a: 1, b: 0, c: 0, d: 1, tx: cx, ty: cy)
    let fromCenter = Affine2D(a: 1, b: 0, c: 0, d: 1, tx: -cx, ty: -cy)
    return toCenter.concatenating(m).concatenating(fromCenter)
  }
}
