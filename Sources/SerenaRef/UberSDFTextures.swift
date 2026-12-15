internal import SerenaCore
import SerenaRender

extension UberSDF {
  private static let quarterTurn: Float = 1.5707964

  static func evalDashedBorder(_ i: GPUInstance, at p: SIMD2<Float>) -> SIMD4<Float> {
    guard i.rect.z > 0.0 && i.rect.w > 0.0 && i.params.x.isFinite && i.params.x > 0.0 else {
      return .zero
    }
    let half = SIMD2(i.rect.z * 0.5, i.rect.w * 0.5)
    let center = SIMD2(i.rect.x + half.x, i.rect.y + half.y)
    let d = sdRounded(point: p - center, half: half, radii: i.radii)
    let soft = i.params.z.isFinite ? max(i.params.z, 0.5) : 0.5
    let bw = i.params.x
    let ring = clamp01(0.5 - d / (soft * 2.0)) - clamp01(0.5 - (d + bw) / (soft * 2.0))
    if ring <= 0.0 { return .zero }
    let t = clamp01((p.y - i.rect.y) / max(i.rect.w, 1.0))
    let (arcS, total) = ringArc(
      p: SIMD2(p.x - i.rect.x, p.y - i.rect.y),
      size: SIMD2(i.rect.z, i.rect.w),
      radii: i.radii,
      bw: bw
    )
    let dash = dashCoverage(arc: arcS, total: total, dash: i.uv.x, gap: i.uv.y, phase: i.uv.z)
    return mix4(i.fill, i.border, t: t) * (ring * dash)
  }

  private static func ringArc(
    p: SIMD2<Float>,
    size: SIMD2<Float>,
    radii: SIMD4<Float>,
    bw: Float
  ) -> (Float, Float) {
    let h = bw * 0.5
    let half = size * 0.5
    let m = min(half.x, half.y)
    let rc = SIMD4(
      max(min(abs(radii.x), m) - h, 0.0),
      max(min(abs(radii.y), m) - h, 0.0),
      max(min(abs(radii.z), m) - h, 0.0),
      max(min(abs(radii.w), m) - h, 0.0)
    )
    let e = rc + SIMD4(repeating: h)
    let arc = rc * quarterTurn
    let sTR = max(size.x - bw - rc.x - rc.y, 0.0)
    let sRight = sTR + arc.y
    let sBR = sRight + max(size.y - bw - rc.y - rc.z, 0.0)
    let sBottom = sBR + arc.z
    let sBL = sBottom + max(size.x - bw - rc.z - rc.w, 0.0)
    let sLeft = sBL + arc.w
    let sTL = sLeft + max(size.y - bw - rc.w - rc.x, 0.0)

    let top = p.x - e.x
    let right = sRight + p.y - e.y
    let bottom = sBottom + size.x - e.z - p.x
    let left = sLeft + size.y - e.w - p.y

    let s: Float
    if p.x > half.x {
      if p.y > half.y {
        let vx = p.x - (size.x - e.z)
        let vy = p.y - (size.y - e.z)
        s =
          (vx > 0.0 && vy > 0.0)
          ? (sBR + SerenaMath.atan2(vy, vx) * rc.z)
          : ((size.x - p.x < size.y - p.y) ? right : bottom)
      } else {
        let vx = p.x - (size.x - e.y)
        let vy = p.y - e.y
        s =
          (vx > 0.0 && vy < 0.0)
          ? (sTR + SerenaMath.atan2(vx, -vy) * rc.y)
          : ((size.x - p.x < p.y) ? right : top)
      }
    } else if p.y > half.y {
      let vx = p.x - e.w
      let vy = p.y - (size.y - e.w)
      s =
        (vx < 0.0 && vy > 0.0)
        ? (sBL + SerenaMath.atan2(-vx, vy) * rc.w)
        : ((p.x < size.y - p.y) ? left : bottom)
    } else {
      let vx = p.x - e.x
      let vy = p.y - e.x
      s =
        (vx < 0.0 && vy < 0.0)
        ? (sTL + SerenaMath.atan2(-vy, -vx) * rc.x)
        : ((p.x < p.y) ? left : top)
    }
    return (s, sTL + arc.x)
  }

  private static func dashCoverage(
    arc s: Float,
    total: Float,
    dash dashLen: Float,
    gap: Float,
    phase: Float
  ) -> Float {
    let nominal = max(dashLen + gap, 1e-4)
    let count = max((total / nominal + 0.5).rounded(.down), 1.0)
    let k = max(total, 0.001) / (count * nominal)
    let period = nominal * k
    let d = dashLen * k
    let a = s + phase * k - d * 0.5
    let m = a - period * (a / period + 0.5).rounded(.down)
    return clamp01(d * 0.5 - abs(m) + 0.5)
  }

}

extension UberSDF {
  private static func externalTexel(
    _ raw: SIMD4<Float>, premultiplied: Bool, encoded: Bool, srgbBlend: Bool
  ) -> SIMD4<Float> {
    guard raw.w > 0 else { return .zero }
    func channel(_ value: Float) -> Float {
      let straight = premultiplied ? value / raw.w : value
      if encoded == srgbBlend { return straight * raw.w }
      let converted =
        encoded
        ? RGBA8Framebuffer.srgbToLinear(straight)
        : RGBA8Framebuffer.linearToSRGB(straight)
      return converted * raw.w
    }
    return SIMD4(channel(raw.x), channel(raw.y), channel(raw.z), raw.w)
  }

  static func evalImage(
    _ i: GPUInstance,
    at p: SIMD2<Float>,
    globals: GlobalsUniform,
    resources: AtlasResources
  ) -> SIMD4<Float> {
    let page: RGBA8Framebuffer
    if let id = i.externalTextureID {
      guard let image = resources.externalImages[id] else { return .zero }
      page = image
    } else {
      let index = clampedInt(i.params.x, min: -1, max: resources.images.count)
      guard resources.images.indices.contains(index) else { return .zero }
      page = resources.images[index]
    }
    guard page.width > 0 && page.height > 0 && i.rect.z > 0.0 && i.rect.w > 0.0,
      i.uv.z.isFinite && i.uv.w.isFinite && i.uv.z > 0.0 && i.uv.w > 0.0
    else {
      return .zero
    }
    let half = SIMD2(i.rect.z * 0.5, i.rect.w * 0.5)
    let center = SIMD2(i.rect.x + half.x, i.rect.y + half.y)
    let cov = clamp01(0.5 - sdRounded(point: p - center, half: half, radii: i.radii))
    if cov <= 0.0 { return .zero }

    let flags = UInt32(clampedInt(i.params.z + 0.5, min: 0, max: 255))
    let premultiplied = (flags & 1) != 0
    let tinted = (flags & 2) != 0
    let nearest = (flags & 4) != 0
    let displayP3 = (flags & 8) != 0
    let srgbBlend = globals.flags.x > 0.5
    let wrap = UInt32(clampedInt(i.params.w + 0.5, min: 0, max: 16))

    var sampled = sampleImageRegion(
      i, at: p, page: page, premultiplied: premultiplied,
      nearest: nearest, displayP3: displayP3, srgbBlend: srgbBlend, wrap: wrap
    )
    if displayP3 && !tinted && !srgbBlend {
      let lin = p3ToSRGBLinear(SIMD3(sampled.x, sampled.y, sampled.z))
      sampled = SIMD4(lin.x, lin.y, lin.z, sampled.w)
    }
    return tinted ? (i.fill * (sampled.w * cov)) : (sampled * (i.fill.w * cov))
  }

  private static func sampleImageRegion(
    _ i: GPUInstance,
    at p: SIMD2<Float>,
    page: RGBA8Framebuffer,
    premultiplied: Bool,
    nearest: Bool,
    displayP3: Bool,
    srgbBlend: Bool,
    wrap: UInt32
  ) -> SIMD4<Float> {
    let loX = clampedInt(i.uv.x, min: 0, max: max(page.width - 1, 0))
    let loY = clampedInt(i.uv.y, min: 0, max: max(page.height - 1, 0))
    let hiX = clampedInt(i.uv.x + i.uv.z - 1.0, min: loX, max: max(page.width - 1, loX))
    let hiY = clampedInt(i.uv.y + i.uv.w - 1.0, min: loY, max: max(page.height - 1, loY))

    let external = i.params.x == -2
    let encoded = (clampedInt(i.params.z, min: 0, max: 255) & 16) != 0
    func fetch(_ tx: Int, _ ty: Int) -> SIMD4<Float> {
      if external {
        let raw = page.linearPixel(x: tx, y: ty, srgbDecode: false)
        return externalTexel(
          raw, premultiplied: premultiplied, encoded: encoded, srgbBlend: srgbBlend)
      }
      return imageTexel(
        page: page, x: tx, y: ty, premultiplied: premultiplied,
        displayP3: displayP3, srgbBlend: srgbBlend
      )
    }

    if wrap <= 1 {
      let uvX = (p.x - i.rect.x) * i.uv.z / i.rect.z
      let uvY = (p.y - i.rect.y) * i.uv.w / i.rect.w
      guard uvX.isFinite && uvY.isFinite else { return .zero }
      if nearest {
        return fetch(
          clampedInt(Float(loX) + uvX.rounded(.down), min: loX, max: hiX),
          clampedInt(Float(loY) + uvY.rounded(.down), min: loY, max: hiY)
        )
      }
      let lx = uvX - 0.5
      let ly = uvY - 0.5
      let bx = lx.rounded(.down)
      let by = ly.rounded(.down)
      let x0 = clampedInt(Float(loX) + bx, min: loX, max: hiX)
      let y0 = clampedInt(Float(loY) + by, min: loY, max: hiY)
      let x1 = clampedInt(Float(loX) + bx + 1.0, min: loX, max: hiX)
      let y1 = clampedInt(Float(loY) + by + 1.0, min: loY, max: hiY)
      let top = mix4(fetch(x0, y0), fetch(x1, y0), t: lx - bx)
      let bot = mix4(fetch(x0, y1), fetch(x1, y1), t: lx - bx)
      return mix4(top, bot, t: ly - by)
    }

    guard i.border.z > 0.0 && i.border.w > 0.0 else { return .zero }
    let dimX = hiX - loX + 1
    let dimY = hiY - loY + 1
    var uvX = (p.x - i.border.x) * i.uv.z / i.border.z
    var uvY = (p.y - i.border.y) * i.uv.w / i.border.w
    guard uvX.isFinite && uvY.isFinite else { return .zero }
    if wrap == 2 {
      uvX = min(max(uvX, -1.0), Float(dimX) + 1.0)
      uvY = min(max(uvY, -1.0), Float(dimY) + 1.0)
    } else {
      let scale: Float = wrap == 4 ? 2.0 : 1.0
      let px = Float(dimX) * scale
      let py = Float(dimY) * scale
      if abs(uvX) > 1_048_576.0 { uvX -= px * (uvX / px).rounded(.down) }
      if abs(uvY) > 1_048_576.0 { uvY -= py * (uvY / py).rounded(.down) }
    }
    if nearest {
      let ix = clampedInt(uvX.rounded(.down), min: -1_048_576, max: 1_048_576)
      let iy = clampedInt(uvY.rounded(.down), min: -1_048_576, max: 1_048_576)
      return fetch(
        loX + wrapTexel(ix, dim: dimX, mode: wrap),
        loY + wrapTexel(iy, dim: dimY, mode: wrap)
      )
    }
    let lx = uvX - 0.5
    let ly = uvY - 0.5
    let bx = clampedInt(lx.rounded(.down), min: -1_048_576, max: 1_048_576)
    let by = clampedInt(ly.rounded(.down), min: -1_048_576, max: 1_048_576)
    let tx0 = loX + wrapTexel(bx, dim: dimX, mode: wrap)
    let ty0 = loY + wrapTexel(by, dim: dimY, mode: wrap)
    let tx1 = loX + wrapTexel(bx + 1, dim: dimX, mode: wrap)
    let ty1 = loY + wrapTexel(by + 1, dim: dimY, mode: wrap)
    let top = mix4(fetch(tx0, ty0), fetch(tx1, ty0), t: lx - Float(bx))
    let bot = mix4(fetch(tx0, ty1), fetch(tx1, ty1), t: lx - Float(bx))
    return mix4(top, bot, t: ly - Float(by))
  }

}

extension UberSDF {
  static func evalGlyph(
    _ i: GPUInstance,
    at p: SIMD2<Float>,
    resources: AtlasResources
  ) -> SIMD4<Float> {
    guard i.rect.z > 0.0 && i.rect.w > 0.0 && i.params.w.isFinite else { return .zero }
    let gamma = i.params.w
    if i.radii.w > 0.0 {
      return evalOutlineGlyph(i, at: p, gamma: gamma, resources: resources)
    }
    let pageIndex = clampedInt(i.params.z, min: -1, max: resources.glyphPages.count)
    guard pageIndex >= 0 && pageIndex < resources.glyphPages.count else { return .zero }
    let page = resources.glyphPages[pageIndex]
    guard page.width > 0 && page.height > 0 else { return .zero }
    let turn = i.params.x.isFinite ? i.params.x : 0.0
    let rotated = turn != 0.0
    let filtered = i.uv.z > 0.0 || rotated
    let lcd = i.radii.x > 0.5 && !filtered

    let rawCov: Float
    if filtered {
      guard let c = sampleFilteredGlyph(i, at: p, page: page, turn: turn) else { return .zero }
      rawCov = c
    } else {
      guard
        p.x >= i.rect.x && p.y >= i.rect.y
          && p.x < i.rect.x + i.rect.z && p.y < i.rect.y + i.rect.w
      else {
        return .zero
      }
      let dx = clampedInt((p.x - i.rect.x).rounded(.down), min: 0, max: page.width)
      let dy = clampedInt((p.y - i.rect.y).rounded(.down), min: 0, max: page.height)
      let baseX = clampedInt(i.uv.x, min: -page.width, max: page.width)
      let baseY = clampedInt(i.uv.y, min: -page.height, max: page.height)
      if lcd {
        let tx = baseX + dx * 3
        let ty = baseY + dy
        let sum =
          Float(page.sample(x: tx, y: ty)) + Float(page.sample(x: tx + 1, y: ty))
          + Float(page.sample(x: tx + 2, y: ty))
        rawCov = sum / (3.0 * 255.0)
      } else {
        rawCov = Float(page.sample(x: baseX + dx, y: baseY + dy)) / 255.0
      }
    }
    if rawCov <= 0.0 { return .zero }
    if gamma < 0.0 {
      return SIMD4(repeating: (rawCov * 255.0).rounded(.toNearestOrEven) / 255.0)
    }
    return i.fill * (gamma == 1.0 ? rawCov : SerenaMath.pow(clamp01(rawCov), gamma))
  }

  private static func evalOutlineGlyph(
    _ i: GPUInstance,
    at p: SIMD2<Float>,
    gamma: Float,
    resources: AtlasResources
  ) -> SIMD4<Float> {
    guard gamma.isFinite && gamma >= 0.0 && i.radii.w.isFinite && i.radii.w > 0.0 else {
      return .zero
    }
    let cov: Float
    if let custom = resources.outlineEvaluator {
      cov = custom(i, p)
    } else if let store = resources.outlineStore {
      let z = i.radii.w
      let mode = UInt32(clampedInt(i.border.w + 0.5, min: 0, max: 16))
      let across: Float = mode == 3 ? 3.0 : 1.0
      let local = SIMD2((p.x - i.radii.x) / across / z, (i.radii.y - p.y) / z)
      let hw = 0.5 / z
      let recIdx = clampedInt(i.border.x, min: -1, max: store.records.count)
      cov = store.coverage(
        recordIndex: recIdx, local: local, scale: i.radii.z, hw: hw, hx: hw)
    } else {
      cov = 0.0
    }
    if !cov.isFinite || cov <= 0.0 { return .zero }
    return i.fill * (gamma == 1.0 ? clamp01(cov) : SerenaMath.pow(clamp01(cov), gamma))
  }

  private static func sampleFilteredGlyph(
    _ i: GPUInstance,
    at p: SIMD2<Float>,
    page: GlyphPage,
    turn: Float
  ) -> Float? {
    var sampleP = p
    if turn != 0.0 {
      let center = SIMD2(i.rect.x + i.rect.z * 0.5, i.rect.y + i.rect.w * 0.5)
      let d = p - center
      let c = SerenaMath.cos(turn)
      let s = SerenaMath.sin(turn)
      sampleP = SIMD2(center.x + c * d.x + s * d.y, center.y - s * d.x + c * d.y)
    }
    if sampleP.x < i.rect.x || sampleP.y < i.rect.y
      || sampleP.x >= i.rect.x + i.rect.z || sampleP.y >= i.rect.y + i.rect.w
    {
      return nil
    }
    let spanX = i.uv.z > 0.0 ? i.uv.z : i.rect.z
    let spanY = i.uv.z > 0.0 ? i.uv.w : i.rect.w
    guard spanX.isFinite && spanY.isFinite && spanX > 0.0 && spanY > 0.0 else { return nil }
    let loX = clampedInt(i.uv.x.rounded(.down), min: 0, max: max(page.width - 1, 0))
    let loY = clampedInt(i.uv.y.rounded(.down), min: 0, max: max(page.height - 1, 0))
    let hiX = clampedInt(
      (i.uv.x + spanX).rounded(.up) - 1.0, min: loX, max: max(page.width - 1, loX)
    )
    let hiY = clampedInt(
      (i.uv.y + spanY).rounded(.up) - 1.0, min: loY, max: max(page.height - 1, loY)
    )
    let lx = (sampleP.x - i.rect.x) * spanX / i.rect.z - 0.5
    let ly = (sampleP.y - i.rect.y) * spanY / i.rect.w - 0.5
    let bx = lx.rounded(.down)
    let by = ly.rounded(.down)
    let fx = lx - bx
    let fy = ly - by
    let x0 = clampedInt(i.uv.x + bx, min: loX, max: hiX)
    let y0 = clampedInt(i.uv.y + by, min: loY, max: hiY)
    let x1 = clampedInt(i.uv.x + bx + 1.0, min: loX, max: hiX)
    let y1 = clampedInt(i.uv.y + by + 1.0, min: loY, max: hiY)
    let s00 = Float(page.sample(x: x0, y: y0)) / 255.0
    let s10 = Float(page.sample(x: x1, y: y0)) / 255.0
    let s01 = Float(page.sample(x: x0, y: y1)) / 255.0
    let s11 = Float(page.sample(x: x1, y: y1)) / 255.0
    return (s00 * (1.0 - fx) + s10 * fx) * (1.0 - fy) + (s01 * (1.0 - fx) + s11 * fx) * fy
  }

  private static func imageTexel(
    page: RGBA8Framebuffer,
    x: Int,
    y: Int,
    premultiplied: Bool,
    displayP3: Bool,
    srgbBlend: Bool
  ) -> SIMD4<Float> {
    guard x >= 0 && x < page.width && y >= 0 && y < page.height else { return .zero }
    let linear = page.linearPixel(x: x, y: y, srgbDecode: true)
    if srgbBlend {
      if linear.w <= 0.0 { return .zero }
      let straight =
        premultiplied
        ? SIMD3(linear.x / linear.w, linear.y / linear.w, linear.z / linear.w)
        : SIMD3(linear.x, linear.y, linear.z)
      let srgbLin = displayP3 ? p3ToSRGBLinear(straight) : straight
      return SIMD4(
        RGBA8Framebuffer.linearToSRGB(srgbLin.x) * linear.w,
        RGBA8Framebuffer.linearToSRGB(srgbLin.y) * linear.w,
        RGBA8Framebuffer.linearToSRGB(srgbLin.z) * linear.w,
        linear.w
      )
    }
    return premultiplied
      ? linear
      : SIMD4(linear.x * linear.w, linear.y * linear.w, linear.z * linear.w, linear.w)
  }

  private static func wrapTexel(_ k: Int, dim n: Int, mode: UInt32) -> Int {
    guard n > 0 else { return 0 }
    if mode == 3 {
      var m = k % n
      if m < 0 { m += n }
      return m
    }
    if mode == 4 {
      let p = 2 * n
      var m = k % p
      if m < 0 { m += p }
      return m >= n ? (p - 1 - m) : m
    }
    return min(max(k, 0), n - 1)
  }

  private static func p3ToSRGBLinear(_ c: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(
      1.2249402 * c.x - 0.22494018 * c.y,
      -0.042056955 * c.x + 1.042057 * c.y,
      -0.019637555 * c.x - 0.07863605 * c.y + 1.0982736 * c.z
    )
  }
}
