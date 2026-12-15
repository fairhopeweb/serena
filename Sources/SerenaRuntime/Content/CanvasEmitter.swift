package import SerenaCore
import SerenaLayout
import SerenaMotion
package import SerenaRender

extension GPUInstance {
  /// Convenience factory for an anti-aliased line segment primitive (`PrimitiveKind.segment`).
  ///
  /// `width` is total stroke thickness in device pixels (stored internally as half-width in
  /// `params.x` per Serena's uber-shader ABI). Non-finite endpoints, overflowed bounds, or
  /// non-positive widths return a degenerate zero-draw instance.
  package static func line(
    from start: SIMD2<Float>,
    to end: SIMD2<Float>,
    width: Float,
    color: Color,
    roundCap: Bool = true,
    clip: SIMD4<Float> = Self.noClip,
    fade: SIMD4<UInt32> = .zero
  ) -> Self {
    let halfWidth = width.isFinite ? min(max(width * 0.5, 0.0), 4_096.0) : 0.0
    let pad = max(halfWidth, 0.5) + 1.5
    let minX = min(start.x, end.x) - pad
    let minY = min(start.y, end.y) - pad
    let maxX = max(start.x, end.x) + pad
    let maxY = max(start.y, end.y) + pad
    let rectW = maxX - minX
    let rectH = maxY - minY
    guard start.x.isFinite && start.y.isFinite && end.x.isFinite && end.y.isFinite,
      halfWidth > 0.0,
      minX.isFinite && minY.isFinite && rectW.isFinite && rectH.isFinite
    else {
      return Self(
        rect: .zero, radii: .zero, fill: .zero, border: .zero,
        params: SIMD4(0.0, PrimitiveKind.segment.shaderValue, 0.0, 1.0),
        uv: .zero, clip: clip, fade: fade
      )
    }
    return Self(
      rect: SIMD4(minX, minY, max(rectW, 0.0), max(rectH, 0.0)),
      radii: SIMD4(start.x, start.y, end.x, end.y),
      fill: color.simd,
      border: .zero,
      params: SIMD4(halfWidth, PrimitiveKind.segment.shaderValue, roundCap ? 1.0 : 0.0, 1.0),
      uv: .zero,
      clip: clip,
      fade: fade
    )
  }

  /// Convenience factory for a filled anti-aliased triangle primitive (`PrimitiveKind.triangle`).
  ///
  /// Non-finite vertices or overflowed bounds return a degenerate zero-draw instance.
  package static func triangle(
    p0: SIMD2<Float>,
    p1: SIMD2<Float>,
    p2: SIMD2<Float>,
    fill: Color,
    aaEdgeMask: UInt32 = 7,
    fourth: SIMD2<Float>? = nil,
    clip: SIMD4<Float> = Self.noClip,
    fade: SIMD4<UInt32> = .zero
  ) -> Self {
    let minX = min(min(p0.x, p1.x), p2.x)
    let minY = min(min(p0.y, p1.y), p2.y)
    let maxX = max(max(p0.x, p1.x), p2.x)
    let maxY = max(max(p0.y, p1.y), p2.y)
    let rectW = maxX - minX
    let rectH = maxY - minY
    guard p0.x.isFinite && p0.y.isFinite,
      p1.x.isFinite && p1.y.isFinite,
      p2.x.isFinite && p2.y.isFinite,
      minX.isFinite && minY.isFinite && rectW.isFinite && rectH.isFinite
    else {
      return Self(
        rect: .zero, radii: .zero, fill: .zero, border: .zero,
        params: SIMD4(0.0, PrimitiveKind.triangle.shaderValue, 0.0, 1.0),
        uv: .zero, clip: clip, fade: fade
      )
    }
    // Bit 4 selects trapezoid coverage; uv.zw stores the fourth vertex.
    let mask = fourth == nil ? aaEdgeMask & 7 : (aaEdgeMask & 15) | 16
    return Self(
      rect: SIMD4(minX, minY, max(rectW, 0.0), max(rectH, 0.0)),
      radii: SIMD4(p0.x, p0.y, p1.x, p1.y),
      fill: fill.simd,
      border: .zero,
      params: SIMD4(Float(mask), PrimitiveKind.triangle.shaderValue, 0.0, 1.0),
      uv: SIMD4(p2.x, p2.y, fourth?.x ?? 0, fourth?.y ?? 0),
      clip: clip,
      fade: fade
    )
  }
}

/// Stateless leaf encoder translating `CanvasPrimitive` arrays into `GPUInstance` primitives.
internal enum CanvasEmitter {
  struct Context {
    let originPx: SIMD2<Float>
    let scale: Float
    let clipPx: SIMD4<Float>
    let clipFade: SIMD4<UInt32>
    let opacity: Float
    let textInstances: [Int: [GPUInstance]]
    let resolvedImages: [Int: ResolvedNodeImage]
  }

  internal static func hasMultipleSelfVisualLayers(
    payload: PresentedNodePayload,
    presented: PresentedNode
  ) -> Bool {
    let visual = payload.visual
    if visual.canvasPrimitives.count > 1 { return true }
    let hasCanvas = !visual.canvasPrimitives.isEmpty
    let hasImage = payload.resolvedImage != nil
    if hasCanvas && hasImage { return true }
    guard hasCanvas || hasImage else { return false }
    let fill = visual.liveBackground?.value ?? presented.fill
    let hasBackground = visual.gradient != nil || fill.alpha > 0.0
    let hasBorder = presented.borderWidth > 0.0 && presented.borderColor.alpha > 0.0
    let hasText = !payload.sharedTextInstances.isEmpty
    return hasBackground || hasBorder || hasText
  }

  @RenderActor
  internal static func emitPrimitives(
    _ primitives: [CanvasPrimitive],
    textInstances: [Int: [GPUInstance]],
    resolvedImages: [Int: ResolvedNodeImage],
    rect: LayoutRect,
    scale: Float,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    dashPhase: Double = 0,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard !primitives.isEmpty, rect.x.isFinite && rect.y.isFinite else { return }
    let originPx = SIMD2<Float>(rect.x * scale, rect.y * scale)
    guard originPx.x.isFinite, originPx.y.isFinite, scale.isFinite, scale > 0,
      opacity.isFinite, opacity >= 0, opacity <= 1
    else { return }
    let ctx = Context(
      originPx: originPx, scale: scale, clipPx: clipPx, clipFade: clipFade,
      opacity: opacity, textInstances: textInstances, resolvedImages: resolvedImages
    )
    var depth = 0
    var idx = primitives.startIndex
    while idx < primitives.endIndex {
      defer { idx += 1 }
      if case .drawing(let op) = primitives[idx] {
        switch op.command {
        case .begin(let opacity, let mask, let pivot, let scale, let rotation):
          let anchor = originPx + pivot * ctx.scale
          let valid =
            anchor.x.isFinite && anchor.y.isFinite && scale.x.isFinite
            && scale.y.isFinite && rotation.isFinite
          let safeAnchor = valid ? anchor : .zero
          instances.append(
            GPUInstance.layerBegin(
              opacity: valid ? opacity : 0, blendMode: mask ? .destinationIn : .normal,
              rotation: valid ? rotation : 0,
              pivot: safeAnchor, scale: valid ? scale : SIMD2(1, 1), scalePivot: safeAnchor))
          depth += 1
        case .end:
          guard depth > 0 else { continue }
          instances.append(GPUInstance.layerEnd())
          depth -= 1
        case .gradient(let gradient, let edges):
          gradient.emit(edges: edges, in: ctx, into: &instances)
        case .dash(let animation):
          animation.emit(phase: dashPhase, in: ctx, into: &instances)
        }
      } else {
        emitPrimitive(primitives[idx], index: idx, in: ctx, into: &instances)
      }
    }
    // A caller can remove entries from the public primitives array. Never let an
    // incomplete graphics context close or capture layers belonging to another node.
    while depth > 0 {
      instances.append(GPUInstance.layerEnd())
      depth -= 1
    }
  }

  private static func emitPrimitive(
    _ primitive: CanvasPrimitive,
    index: Int,
    in ctx: Context,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    switch primitive {
    case .drawing: break
    case .rect(let origin, let size, let fill, let borderColor, let borderWidth, let cornerRadii):
      emitRect(
        origin: origin, size: size, fill: fill, borderColor: borderColor,
        borderWidth: borderWidth, cornerRadii: cornerRadii, in: ctx, into: &instances
      )
    case .circle(let center, let radius, let fill, let borderColor, let borderWidth):
      guard center.x.isFinite && center.y.isFinite && radius.isFinite && radius > 0.0 else {
        return
      }
      let d = radius * 2.0
      emitRect(
        origin: SIMD2(center.x - radius, center.y - radius), size: SIMD2(d, d),
        fill: fill, borderColor: borderColor, borderWidth: borderWidth,
        cornerRadii: SIMD4(repeating: radius), in: ctx, into: &instances
      )
    case .capsule(let origin, let size, let fill, let borderColor, let borderWidth, let continuous):
      guard size.x.isFinite && size.y.isFinite && size.x > 0.0 && size.y > 0.0 else { return }
      emitRect(
        origin: origin, size: size, fill: fill, borderColor: borderColor,
        borderWidth: borderWidth,
        cornerRadii: SIMD4(repeating: min(size.x, size.y) * (continuous ? -0.5 : 0.5)),
        in: ctx, into: &instances
      )
    case .line(let from, let to, let width, let color):
      emitLine(from: from, to: to, width: width, color: color, in: ctx, into: &instances)
    case .triangle(let p0, let p1, let p2, let fill, let aaEdgeMask, let fourth):
      emitTriangle(
        p0: p0, p1: p1, p2: p2, fill: fill, aaEdgeMask: aaEdgeMask, fourth: fourth,
        in: ctx, into: &instances
      )
    case .text(_, _, let origin, _):
      emitText(index: index, origin: origin, in: ctx, into: &instances)
    case .image(_, let imgRect):
      emitImage(index: index, rect: imgRect, in: ctx, into: &instances)
    }
  }

}

extension CanvasEmitter {
  private static func emitText(
    index: Int,
    origin: SIMD2<Float>,
    in ctx: Context,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard origin.x.isFinite && origin.y.isFinite,
      let templates = ctx.textInstances[index], !templates.isEmpty
    else {
      return
    }
    let dx = ctx.originPx.x + origin.x * ctx.scale
    let dy = ctx.originPx.y + origin.y * ctx.scale
    guard dx.isFinite && dy.isFinite else { return }
    let glyphKind = PrimitiveKind.glyph.shaderValue
    for template in templates {
      var inst = template
      inst.rect.x += dx
      inst.rect.y += dy
      if inst.params.y == glyphKind && inst.radii.w > 0.0 {
        inst.radii.x += dx
        inst.radii.y += dy
      }
      if ctx.opacity < 1.0 { inst.fill *= ctx.opacity }
      inst.clip = ctx.clipPx
      inst.fade = ctx.clipFade
      instances.append(inst)
    }
  }

  private static func emitImage(
    index: Int,
    rect: LayoutRect,
    in ctx: Context,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard let resolved = ctx.resolvedImages[index],
      rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite,
      rect.width > 0.0 && rect.height > 0.0
    else {
      return
    }
    let rectPx = SIMD4<Float>(
      ctx.originPx.x + rect.x * ctx.scale,
      ctx.originPx.y + rect.y * ctx.scale,
      rect.width * ctx.scale,
      rect.height * ctx.scale
    )
    resolved.emit(
      rectPx: rectPx, radiiPx: .zero,
      clipPx: ctx.clipPx, clipFade: ctx.clipFade, opacity: ctx.opacity, into: &instances
    )
  }

  private static func emitRect(
    origin: SIMD2<Float>,
    size: SIMD2<Float>,
    fill: Color,
    borderColor: Color,
    borderWidth: Float,
    cornerRadii: SIMD4<Float>,
    in ctx: Context,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard origin.x.isFinite && origin.y.isFinite,
      size.x.isFinite && size.y.isFinite && size.x > 0.0 && size.y > 0.0
    else {
      return
    }
    let x = ctx.originPx.x + origin.x * ctx.scale
    let y = ctx.originPx.y + origin.y * ctx.scale
    let w = size.x * ctx.scale
    let h = size.y * ctx.scale
    guard x.isFinite && y.isFinite && w.isFinite && h.isFinite && w > 0.0 && h > 0.0 else {
      return
    }
    let rawBorderPx =
      (borderWidth.isFinite && borderWidth > 0.0) ? (borderWidth * ctx.scale) : 0.0
    let borderPx = rawBorderPx.isFinite ? rawBorderPx : 0.0
    let fillColor = sanitizeColor(fill).scaledOpacity(by: ctx.opacity)
    let strokeColor = sanitizeColor(borderColor).scaledOpacity(by: ctx.opacity)
    let effectiveBorderPx = strokeColor.alpha > 0.0 ? borderPx : 0.0
    guard fillColor.alpha > 0.0 || effectiveBorderPx > 0.0 else { return }

    let radiiPx = SIMD4<Float>(
      sanitizeRadius(cornerRadii.x, scale: ctx.scale),
      sanitizeRadius(cornerRadii.y, scale: ctx.scale),
      sanitizeRadius(cornerRadii.z, scale: ctx.scale),
      sanitizeRadius(cornerRadii.w, scale: ctx.scale)
    )
    var inst = GPUInstance.roundedRect(
      rect: SIMD4(x, y, w, h), radius: 0.0, fill: fillColor,
      border: strokeColor, borderWidth: effectiveBorderPx, clip: ctx.clipPx
    )
    inst.radii = radiiPx
    inst.params.z = 0.5
    inst.params.w = ctx.opacity
    inst.fade = ctx.clipFade
    instances.append(inst)
  }

  private static func emitLine(
    from start: SIMD2<Float>,
    to end: SIMD2<Float>,
    width: Float,
    color: Color,
    in ctx: Context,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard start.x.isFinite && start.y.isFinite,
      end.x.isFinite && end.y.isFinite,
      width.isFinite && width > 0.0
    else {
      return
    }
    let p0 = SIMD2(ctx.originPx.x + start.x * ctx.scale, ctx.originPx.y + start.y * ctx.scale)
    let p1 = SIMD2(ctx.originPx.x + end.x * ctx.scale, ctx.originPx.y + end.y * ctx.scale)
    let widthPx = width * ctx.scale
    guard p0.x.isFinite && p0.y.isFinite && p1.x.isFinite && p1.y.isFinite,
      widthPx.isFinite && widthPx > 0.0
    else {
      return
    }
    let strokeColor = sanitizeColor(color).scaledOpacity(by: ctx.opacity)
    guard strokeColor.alpha > 0.0 else { return }
    instances.append(
      GPUInstance.line(
        from: p0, to: p1, width: widthPx, color: strokeColor,
        roundCap: true, clip: ctx.clipPx, fade: ctx.clipFade
      )
    )
  }

  static func emitTriangle(
    p0: SIMD2<Float>,
    p1: SIMD2<Float>,
    p2: SIMD2<Float>,
    fill: Color,
    aaEdgeMask: UInt32,
    fourth: SIMD2<Float>?,
    in ctx: Context,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard p0.x.isFinite && p0.y.isFinite,
      p1.x.isFinite && p1.y.isFinite,
      p2.x.isFinite && p2.y.isFinite
    else {
      return
    }
    let a = SIMD2(ctx.originPx.x + p0.x * ctx.scale, ctx.originPx.y + p0.y * ctx.scale)
    let b = SIMD2(ctx.originPx.x + p1.x * ctx.scale, ctx.originPx.y + p1.y * ctx.scale)
    let c = SIMD2(ctx.originPx.x + p2.x * ctx.scale, ctx.originPx.y + p2.y * ctx.scale)
    let d = fourth.map { ctx.originPx + $0 * ctx.scale }
    guard d?.x.isFinite != false, d?.y.isFinite != false,
      a.x.isFinite && a.y.isFinite,
      b.x.isFinite && b.y.isFinite,
      c.x.isFinite && c.y.isFinite
    else {
      return
    }
    let area2 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    guard area2.isFinite && abs(area2) > 1e-6 else { return }
    let fillColor = sanitizeColor(fill).scaledOpacity(by: ctx.opacity)
    guard fillColor.alpha > 0.0 else { return }
    instances.append(
      GPUInstance.triangle(
        p0: a, p1: b, p2: c, fill: fillColor, aaEdgeMask: aaEdgeMask, fourth: d,
        clip: ctx.clipPx, fade: ctx.clipFade
      )
    )
  }

  private static func sanitizeRadius(_ value: Float, scale: Float) -> Float {
    guard value.isFinite else { return 0.0 }
    let scaled = value * scale
    return scaled.isFinite ? scaled : 0.0
  }

  static func sanitizeColor(_ color: Color) -> Color {
    Color(
      red: color.red.isFinite ? min(max(color.red, 0.0), 65_504) : 0.0,
      green: color.green.isFinite ? min(max(color.green, 0.0), 65_504) : 0.0,
      blue: color.blue.isFinite ? min(max(color.blue, 0.0), 65_504) : 0.0,
      alpha: color.alpha.isFinite ? min(max(color.alpha, 0.0), 1.0) : 0.0
    )
  }
}
