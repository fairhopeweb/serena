import SerenaRender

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

extension TilePlanner {
  static func decodeKind(_ inst: GPUInstance) -> PrimitiveKind {
    guard inst.params.y.isFinite else { return .effect }
    let raw = UberSDF.clampedInt(inst.params.y + 0.5, min: 0, max: 255)
    return PrimitiveKind(rawValue: UInt8(raw)) ?? .effect
  }

  static func isDstInLayer(_ inst: GPUInstance) -> Bool {
    inst.params.x == 2.0
  }

  static func decodeLayerScale(
    _ inst: GPUInstance
  ) -> (pivot: SIMD2<Float>, scale: SIMD2<Float>)? {
    guard inst.params.w == 0.0 else { return nil }
    guard inst.uv.z != 0.0 || inst.uv.w != 0.0 else { return nil }
    let sx: Float = (inst.uv.z.isFinite && inst.uv.z != 0.0) ? inst.uv.z : 1.0
    let sy: Float = (inst.uv.w.isFinite && inst.uv.w != 0.0) ? inst.uv.w : 1.0
    guard abs(sx - 1.0) > 1e-5 || abs(sy - 1.0) > 1e-5 else { return nil }
    let px = inst.uv.x.isFinite ? inst.uv.x : 0.0
    let py = inst.uv.y.isFinite ? inst.uv.y : 0.0
    return (SIMD2(px, py), SIMD2(sx, sy))
  }

  static func scaledLayerRect(
    src: SIMD4<Float>,
    pivot: SIMD2<Float>,
    scale: SIMD2<Float>
  ) -> (dst: SIMD4<Float>, flipX: Bool, flipY: Bool) {
    let x0 = pivot.x + scale.x * (src.x - pivot.x)
    let x1 = pivot.x + scale.x * (src.x + src.z - pivot.x)
    let y0 = pivot.y + scale.y * (src.y - pivot.y)
    let y1 = pivot.y + scale.y * (src.y + src.w - pivot.y)
    let loX = min(x0, x1)
    let loY = min(y0, y1)
    let dst = SIMD4<Float>(loX, loY, abs(x1 - x0), abs(y1 - y0))
    return (dst, scale.x < 0.0, scale.y < 0.0)
  }

  static func matchingLayerEnd(in instances: [GPUInstance], startingAt start: Int) -> Int {
    var depth = 1
    var cursor = start + 1
    while cursor < instances.count {
      let k = decodeKind(instances[cursor])
      if k == .layer {
        depth += 1
      } else if k == .layerEnd {
        depth -= 1
        if depth == 0 { return cursor }
      }
      cursor += 1
    }
    return instances.count
  }

  static func unionWorldBounds(begin: GPUInstance, children: [GPUInstance]) -> SIMD4<Float> {
    let hasValidRect =
      begin.rect.x.isFinite && begin.rect.y.isFinite
      && begin.rect.z.isFinite && begin.rect.w.isFinite
      && begin.rect.z > 0.0 && begin.rect.w > 0.0
    var minX = hasValidRect ? begin.rect.x : Float.greatestFiniteMagnitude
    var minY = hasValidRect ? begin.rect.y : Float.greatestFiniteMagnitude
    var maxX = hasValidRect ? (begin.rect.x + begin.rect.z) : -Float.greatestFiniteMagnitude
    var maxY = hasValidRect ? (begin.rect.y + begin.rect.w) : -Float.greatestFiniteMagnitude

    var idx = 0
    while idx < children.count {
      let child = children[idx]
      let kind = decodeKind(child)
      if kind == .layer {
        let endIdx = matchingLayerEnd(in: children, startingAt: idx)
        let nested = Array(children[(idx + 1)..<endIdx])
        if !isDstInLayer(child), child.fill.w.isFinite && child.fill.w > 0.0 && !nested.isEmpty,
          let wb = layerWorldBounds(begin: child, children: nested)
        {
          minX = min(minX, wb.x)
          minY = min(minY, wb.y)
          maxX = max(maxX, wb.z)
          maxY = max(maxY, wb.w)
        }
        idx = endIdx + 1
      } else if kind == .layerEnd {
        idx += 1
      } else {
        if let wb = worldBounds(for: child, kind: kind),
          let clipped = intersectClip(world: wb, clip: child.clip)
        {
          minX = min(minX, clipped.x)
          minY = min(minY, clipped.y)
          maxX = max(maxX, clipped.z)
          maxY = max(maxY, clipped.w)
        }
        idx += 1
      }
    }
    return SIMD4(minX, minY, maxX, maxY)
  }

  static func layerWorldBounds(begin: GPUInstance, children: [GPUInstance]) -> SIMD4<Float>? {
    let u = unionWorldBounds(begin: begin, children: children)
    guard u.x.isFinite && u.y.isFinite && u.z.isFinite && u.w.isFinite,
      u.z > u.x && u.w > u.y
    else {
      return nil
    }
    let sigma = (begin.params.z.isFinite && begin.params.z > 0.0) ? min(begin.params.z, 256.0) : 0.0
    let angle = begin.border.y.isFinite ? begin.border.y : 0.0
    let scaleInfo = decodeLayerScale(begin)
    let world: SIMD4<Float>
    if sigma > 0.05 || angle != 0.0 || scaleInfo != nil {
      let pad = sigma > 0.05 ? (sigma * 3.0).rounded(.up) + 1.0 : 1.0
      let ox = (u.x - pad).rounded(.down)
      let oy = (u.y - pad).rounded(.down)
      let x1 = (u.z + pad).rounded(.up)
      let y1 = (u.w + pad).rounded(.up)
      var dst = SIMD4<Float>(ox, oy, max(x1 - ox, 0.0), max(y1 - oy, 0.0))
      if let info = scaleInfo {
        dst = scaledLayerRect(src: dst, pivot: info.pivot, scale: info.scale).dst
      }
      let pivot = SIMD2(
        begin.border.z.isFinite ? begin.border.z : 0.0,
        begin.border.w.isFinite ? begin.border.w : 0.0
      )
      world = rotatedRectBounds(
        minX: dst.x, minY: dst.y, maxX: dst.x + dst.z, maxY: dst.y + dst.w,
        angle: angle, pivot: pivot
      )
    } else {
      world = u
    }
    return intersectClip(world: world, clip: begin.clip)
  }

  static func intersectClip(world: SIMD4<Float>, clip: SIMD4<Float>) -> SIMD4<Float>? {
    guard world.x.isFinite && world.y.isFinite && world.z.isFinite && world.w.isFinite,
      clip.x.isFinite && clip.y.isFinite && clip.z.isFinite && clip.w.isFinite,
      clip.z > clip.x && clip.w > clip.y
    else {
      return nil
    }
    let minX = max(world.x, clip.x - 1.0)
    let minY = max(world.y, clip.y - 1.0)
    let maxX = min(world.z, clip.z + 1.0)
    let maxY = min(world.w, clip.w + 1.0)
    return (maxX > minX && maxY > minY) ? SIMD4(minX, minY, maxX, maxY) : nil
  }

  static func computeLayerBounds(
    begin: GPUInstance,
    children: [GPUInstance],
    origin: SIMD2<Float>,
    viewportRect: PixelRect
  ) -> PixelRect {
    let u = unionWorldBounds(begin: begin, children: children)
    if !u.x.isFinite || !u.y.isFinite || !u.z.isFinite || !u.w.isFinite
      || u.z <= u.x || u.w <= u.y
    {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    return clipAndConvert(world: u, clip: begin.clip, origin: origin, viewport: viewportRect)
  }

  static func computeBounds(
    for i: GPUInstance,
    kind: PrimitiveKind,
    origin: SIMD2<Float>,
    viewportRect: PixelRect
  ) -> PixelRect {
    guard let wb = worldBounds(for: i, kind: kind) else {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    return clipAndConvert(world: wb, clip: i.clip, origin: origin, viewport: viewportRect)
  }

  static func clipAndConvert(
    world: SIMD4<Float>,
    clip: SIMD4<Float>,
    origin: SIMD2<Float>,
    viewport: PixelRect
  ) -> PixelRect {
    guard let clipped = intersectClip(world: world, clip: clip) else {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    return PixelRect(
      x0: UberSDF.clampedInt(
        (clipped.x - origin.x).rounded(.down), min: viewport.x0, max: viewport.x1),
      y0: UberSDF.clampedInt(
        (clipped.y - origin.y).rounded(.down), min: viewport.y0, max: viewport.y1),
      x1: UberSDF.clampedInt(
        (clipped.z - origin.x).rounded(.up), min: viewport.x0, max: viewport.x1),
      y1: UberSDF.clampedInt(
        (clipped.w - origin.y).rounded(.up), min: viewport.y0, max: viewport.y1)
    )
  }

  static func worldBounds(for i: GPUInstance, kind: PrimitiveKind) -> SIMD4<Float>? {
    switch kind {
    case .segment:
      guard i.params.x.isFinite && i.params.x > 0.0,
        i.radii.x.isFinite && i.radii.y.isFinite && i.radii.z.isFinite && i.radii.w.isFinite
      else {
        return nil
      }
      let pad = min(max(i.params.x, 0.5), 4096.0) + 1.5
      return SIMD4(
        min(i.radii.x, i.radii.z) - pad, min(i.radii.y, i.radii.w) - pad,
        max(i.radii.x, i.radii.z) + pad, max(i.radii.y, i.radii.w) + pad
      )
    case .triangle:
      let area2 =
        (i.radii.z - i.radii.x) * (i.uv.y - i.radii.y)
        - (i.radii.w - i.radii.y) * (i.uv.x - i.radii.x)
      guard area2.isFinite && abs(area2) > 1e-6 else { return nil }
      let pad: Float = 1.5
      return SIMD4(
        min(min(i.radii.x, i.radii.z), i.uv.x) - pad,
        min(min(i.radii.y, i.radii.w), i.uv.y) - pad,
        max(max(i.radii.x, i.radii.z), i.uv.x) + pad,
        max(max(i.radii.y, i.radii.w), i.uv.y) + pad
      )
    case .shadow:
      guard validRect(i.rect) && i.params.z.isFinite else { return nil }
      let sigma = min(max(i.params.z, 0.0), 512.0)
      let g = sigma * 3.0 + 1.0
      return SIMD4(i.rect.x - g, i.rect.y - g, i.rect.x + i.rect.z + g, i.rect.y + i.rect.w + g)
    case .glyph:
      guard validRect(i.rect) else { return nil }
      let turn = i.params.x.isFinite ? i.params.x : 0.0
      if turn != 0.0 {
        let c = SIMD2(i.rect.x + i.rect.z * 0.5, i.rect.y + i.rect.w * 0.5)
        let rb = rotatedRectBounds(
          minX: i.rect.x, minY: i.rect.y, maxX: i.rect.x + i.rect.z, maxY: i.rect.y + i.rect.w,
          angle: turn, pivot: c
        )
        return SIMD4(rb.x - 1.0, rb.y - 1.0, rb.z + 1.0, rb.w + 1.0)
      }
      let g: Float = i.radii.w > 0.0 ? 1.0 : 0.0
      return SIMD4(i.rect.x - g, i.rect.y - g, i.rect.x + i.rect.z + g, i.rect.y + i.rect.w + g)
    case .insetShadow, .image, .backdropBlur:
      guard validRect(i.rect) else { return nil }
      return SIMD4(
        i.rect.x - 1.0, i.rect.y - 1.0, i.rect.x + i.rect.z + 1.0, i.rect.y + i.rect.w + 1.0)
    case .effect:
      guard validRect(i.rect) else { return nil }
      return SIMD4(
        i.rect.x - 1.0, i.rect.y - 1.0, i.rect.x + i.rect.z + 1.0, i.rect.y + i.rect.w + 1.0)
    case .rect, .verticalGradient, .dashedBorder, .radialGradient:
      guard validRect(i.rect) else { return nil }
      let soft = i.params.z.isFinite ? min(max(i.params.z, 0.0), 512.0) : 0.0
      let g = 1.0 + soft * 2.0
      return SIMD4(i.rect.x - g, i.rect.y - g, i.rect.x + i.rect.z + g, i.rect.y + i.rect.w + g)
    case .layer, .layerEnd:
      return nil
    }
  }

  static func decodeEffectPayload(
    _ instance: GPUInstance,
    in payloads: [GPUEffectPayload]
  ) -> GPUEffectPayload? {
    let raw = Double(instance.params.x)
    guard raw.isFinite && raw >= -0.5 && raw < Double(payloads.count) else { return nil }
    let idx = Int(raw.rounded())
    guard idx >= 0 && idx < payloads.count else { return nil }
    return payloads[idx]
  }

  static func computeEffectBounds(
    payload: GPUEffectPayload,
    instance: GPUInstance,
    origin: SIMD2<Float>,
    viewportRect: PixelRect
  ) -> PixelRect {
    let db = payload.drawBounds
    guard db.z > 0.0 && db.w > 0.0 else {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    let world = SIMD4(db.x, db.y, db.x + db.z, db.y + db.w)
    let clip = payload.clip.z > payload.clip.x ? payload.clip : instance.clip
    return clipAndConvert(world: world, clip: clip, origin: origin, viewport: viewportRect)
  }

  private static func validRect(_ rect: SIMD4<Float>) -> Bool {
    rect.x.isFinite && rect.y.isFinite && rect.z.isFinite && rect.w.isFinite
      && rect.z > 0.0 && rect.w > 0.0
  }

  static func rotatedRectBounds(
    minX: Float,
    minY: Float,
    maxX: Float,
    maxY: Float,
    angle: Float,
    pivot: SIMD2<Float>
  ) -> SIMD4<Float> {
    if angle == 0.0 { return SIMD4(minX - 1.0, minY - 1.0, maxX + 1.0, maxY + 1.0) }
    let c = cosf(angle)
    let s = sinf(angle)
    let xs = [minX, maxX, maxX, minX]
    let ys = [minY, minY, maxY, maxY]
    var loX = Float.greatestFiniteMagnitude
    var loY = Float.greatestFiniteMagnitude
    var hiX = -Float.greatestFiniteMagnitude
    var hiY = -Float.greatestFiniteMagnitude
    for k in 0..<4 {
      let qx = xs[k] - pivot.x
      let qy = ys[k] - pivot.y
      let rx = pivot.x + c * qx - s * qy
      let ry = pivot.y + s * qx + c * qy
      loX = min(loX, rx)
      loY = min(loY, ry)
      hiX = max(hiX, rx)
      hiY = max(hiY, ry)
    }
    return SIMD4(loX - 1.0, loY - 1.0, hiX + 1.0, hiY + 1.0)
  }
}
