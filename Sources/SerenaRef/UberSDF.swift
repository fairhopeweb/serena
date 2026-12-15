internal import SerenaCore
package import SerenaRender

/// Pure-Swift scalar evaluator for Serena's 128-byte uber-quad SDF ABI, mirroring Rune's
/// `shader.wgsl` and `clip.wgsl` function for function in `Float`.
package enum UberSDF {
  /// Apple continuous squircle tangent constant (`K·r` distance from corner along each edge).
  package static let continuousK = ContinuousCorner.extent
  /// Peak interior shadow value of the 4-sample ±3σ midpoint quadrature (`3*(g(0.75)+g(2.25))`).
  package static let shadowInside: Float = 0.99863125
  private static let continuousPi: Float = 3.14159265
  private static let invTau: Float = 0.159154943

  // MARK: - Signed Distance Fields

  /// Apple continuous corner SDF (`sd_continuous` in `clip.wgsl`).
  package static func sdContinuous(
    point: SIMD2<Float>,
    half: SIMD2<Float>,
    radius: Float
  ) -> Float {
    let e = continuousK * radius
    let q = SIMD2(half.x - abs(point.x), half.y - abs(point.y))
    let v = SIMD2(e - q.x, e - q.y)
    if v.x <= 0.0 || v.y <= 0.0 {
      return max(-q.x, -q.y)
    }
    let poly = ContinuousCorner.radius(at: SerenaMath.atan2(v.y, v.x))
    return length2(v) - e * poly
  }

  /// Rounded rectangle SDF (`sd_rounded` in `clip.wgsl`). Negative radius selects squircle curve.
  package static func sdRounded(
    point: SIMD2<Float>,
    half: SIMD2<Float>,
    radii: SIMD4<Float>
  ) -> Float {
    guard point.x.isFinite && point.y.isFinite && half.x.isFinite && half.y.isFinite else {
      return Float.greatestFiniteMagnitude
    }
    let rawR =
      point.x > 0.0
      ? (point.y > 0.0 ? radii.z : radii.y)
      : (point.y > 0.0 ? radii.w : radii.x)
    let r = rawR.isFinite ? rawR : 0.0
    let maxRadius = max(min(half.x, half.y), 0.0)
    if r < 0.0 {
      return sdContinuous(point: point, half: half, radius: min(-r, maxRadius))
    }
    let clamped = min(r, maxRadius)
    let q = SIMD2(abs(point.x) - half.x + clamped, abs(point.y) - half.y + clamped)
    return min(max(q.x, q.y), 0.0) + length2(SIMD2(max(q.x, 0.0), max(q.y, 0.0))) - clamped
  }

  // MARK: - Analytic Gaussian Shadow

  package static func erfApprox(_ x: Float) -> Float {
    let s: Float = x > 0.0 ? 1.0 : (x < 0.0 ? -1.0 : 0.0)
    let a = abs(x)
    if a >= 5.5 { return s }
    var r = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a
    r = r * r
    return s - s / (r * r)
  }

  private static func gaussian(_ x: Float, sigma: Float) -> Float {
    SerenaMath.exp(-(x * x) / (2.0 * sigma * sigma)) / ((2.0 * continuousPi).squareRoot() * sigma)
  }

  private static func shadowX(
    x: Float,
    y: Float,
    sigma: Float,
    radii: SIMD4<Float>,
    half: SIMD2<Float>
  ) -> Float {
    let cl = y > 0.0 ? radii.w : radii.x
    let cr = y > 0.0 ? radii.z : radii.y
    let dl = min(half.y - cl - abs(y), 0.0)
    let dr = min(half.y - cr - abs(y), 0.0)
    let left = half.x - cl + max(0.0, cl * cl - dl * dl).squareRoot()
    let right = half.x - cr + max(0.0, cr * cr - dr * dr).squareRoot()
    let k = Float(0.5).squareRoot() / sigma
    return (0.5 + 0.5 * erfApprox((x + left) * k)) - (0.5 + 0.5 * erfApprox((x - right) * k))
  }

  /// Evan Wallace's analytic 4-sample Gaussian rounded-box shadow with 6σ interior short-circuit.
  package static func analyticShadow(
    point: SIMD2<Float>,
    half: SIMD2<Float>,
    sigma: Float,
    radii: SIMD4<Float>
  ) -> Float {
    guard point.x.isFinite && point.y.isFinite,
      half.x.isFinite && half.y.isFinite && half.x > 0.0 && half.y > 0.0,
      sigma.isFinite
    else {
      return 0.0
    }
    let maxR = min(half.x, half.y)
    let cleanRadii = SIMD4(
      radii.x.isFinite ? min(abs(radii.x), maxR) : 0.0,
      radii.y.isFinite ? min(abs(radii.y), maxR) : 0.0,
      radii.z.isFinite ? min(abs(radii.z), maxR) : 0.0,
      radii.w.isFinite ? min(abs(radii.w), maxR) : 0.0
    )
    if sigma <= 0.0 {
      return clamp01(0.5 - sdRounded(point: point, half: half, radii: cleanRadii))
    }
    let corner = max(max(cleanRadii.x, cleanRadii.y), max(cleanRadii.z, cleanRadii.w))
    if abs(point.x) <= half.x - 6.0 * sigma && abs(point.y) <= half.y - corner - 6.0 * sigma {
      return shadowInside
    }
    let lo = point.y - half.y
    let hi = point.y + half.y
    if lo > hi || !lo.isFinite || !hi.isFinite {
      return 0.0
    }
    let start = min(max(-3.0 * sigma, lo), hi)
    let end = min(max(3.0 * sigma, lo), hi)
    let step = (end - start) * 0.25
    var y = start + step * 0.5
    var acc: Float = 0.0
    for _ in 0..<4 {
      acc +=
        shadowX(x: point.x, y: point.y - y, sigma: sigma, radii: cleanRadii, half: half)
        * gaussian(y, sigma: sigma) * step
      y += step
    }
    return acc
  }

  // MARK: - Primitive Shading Entry Point

  /// Evaluates a single `GPUInstance` at device-pixel center `point`, returning premultiplied RGBA.
  package static func evaluate(
    instance: GPUInstance,
    at point: SIMD2<Float>,
    clip: ClipEvaluator,
    globals: GlobalsUniform = GlobalsUniform(viewport: .zero),
    resources: AtlasResources = AtlasResources()
  ) -> SIMD4<Float> {
    guard instance.params.y.isFinite else { return .zero }
    let rawKind = clampedInt(instance.params.y + 0.5, min: 0, max: 255)
    guard let kind = PrimitiveKind(rawValue: UInt8(rawKind)) else {
      return .zero
    }
    let unclipped = evaluateUnclipped(
      instance: instance, kind: kind, at: point, globals: globals, resources: resources
    )
    if unclipped == .zero { return .zero }
    let clipCoverage = clip.alpha(at: point)
    return clipCoverage <= 0.0 ? .zero : (unclipped * clipCoverage)
  }

  package static func evaluateUnclipped(
    instance: GPUInstance,
    kind: PrimitiveKind,
    at point: SIMD2<Float>,
    globals: GlobalsUniform = GlobalsUniform(viewport: .zero),
    resources: AtlasResources = AtlasResources()
  ) -> SIMD4<Float> {
    switch kind {
    case .rect: return evalRect(instance, at: point)
    case .shadow: return evalShadow(instance, at: point)
    case .insetShadow: return evalInsetShadow(instance, at: point)
    case .verticalGradient: return evalVerticalGradient(instance, at: point)
    case .radialGradient: return evalRadialGradient(instance, at: point)
    case .segment: return evalSegment(instance, at: point)
    case .triangle: return evalTriangle(instance, at: point)
    case .dashedBorder: return evalDashedBorder(instance, at: point)
    case .image: return evalImage(instance, at: point, globals: globals, resources: resources)
    case .glyph: return evalGlyph(instance, at: point, resources: resources)
    case .layer, .layerEnd, .effect, .backdropBlur: return .zero
    }
  }

  /// Layer composite round cutout hole (`hole_alpha` in `shader.wgsl`).
  package static func holeAlpha(at point: SIMD2<Float>, hole: SIMD4<Float>) -> Float {
    if hole.w <= 0.0 { return 1.0 }
    let d = length2(SIMD2(point.x - hole.x, point.y - hole.y))
    return clamp01((d - (hole.z + hole.w) * 0.5) / max(hole.w - hole.z, 1.0) + 0.5)
  }

  // MARK: - Geometric Primitive Evaluators

  private static func evalRect(_ i: GPUInstance, at p: SIMD2<Float>) -> SIMD4<Float> {
    guard i.rect.z > 0.0 && i.rect.w > 0.0 else { return .zero }
    let half = SIMD2(i.rect.z * 0.5, i.rect.w * 0.5)
    let center = SIMD2(i.rect.x + half.x, i.rect.y + half.y)
    let d = sdRounded(point: p - center, half: half, radii: i.radii)
    let soft = i.params.z.isFinite ? max(i.params.z, 0.5) : 0.5
    let bw = i.params.x.isFinite ? i.params.x : 0.0
    if bw <= 0.0 {
      return i.fill * clamp01(0.5 - d / (soft * 2.0))
    }
    let w = i.uv
    let hasSides = w.z >= 0.0 && w != .zero
    let innerCov: Float
    if hasSides {
      if (w.y + w.w) >= i.rect.z || (w.x + w.z) >= i.rect.w {
        innerCov = 0.0
      } else {
        let ih = SIMD2(max(half.x - (w.y + w.w) * 0.5, 0.0), max(half.y - (w.x + w.z) * 0.5, 0.0))
        let ic = SIMD2(center.x + (w.w - w.y) * 0.5, center.y + (w.x - w.z) * 0.5)
        let cut = SIMD4(max(w.x, w.w), max(w.x, w.y), max(w.z, w.y), max(w.z, w.w))
        let ir = SIMD4(
          copySign(max(abs(i.radii.x) - cut.x, 0.0), signOf: i.radii.x),
          copySign(max(abs(i.radii.y) - cut.y, 0.0), signOf: i.radii.y),
          copySign(max(abs(i.radii.z) - cut.z, 0.0), signOf: i.radii.z),
          copySign(max(abs(i.radii.w) - cut.w, 0.0), signOf: i.radii.w)
        )
        let innerD = sdRounded(point: p - ic, half: ih, radii: ir)
        innerCov = clamp01(0.5 - innerD / (soft * 2.0))
      }
    } else if bw >= min(half.x, half.y) {
      innerCov = 0.0
    } else {
      innerCov = clamp01(0.5 - (d + bw) / (soft * 2.0))
    }
    return borderOver(
      fill: i.fill, edge: i.border, d: d, innerCov: innerCov, soft: soft, opacity: i.params.w
    )
  }

  private static func evalShadow(_ i: GPUInstance, at p: SIMD2<Float>) -> SIMD4<Float> {
    guard i.rect.z > 0.0 && i.rect.w > 0.0 && i.params.z.isFinite else { return .zero }
    let half = SIMD2(i.rect.z * 0.5, i.rect.w * 0.5)
    let center = SIMD2(i.rect.x + half.x, i.rect.y + half.y)
    let sigma: Float = i.params.z <= 0.0 ? 0.0 : max(i.params.z, 0.01)
    let raw = i.uv.z > 0.0 ? SIMD4(repeating: i.radii.x) : i.radii
    var cov = analyticShadow(point: p - center, half: half, sigma: sigma, radii: raw)
    if i.uv.z > 0.0 && i.uv.w > 0.0 {
      let hole = SIMD2(i.uv.z * 0.5, i.uv.w * 0.5)
      let atHole = SIMD2(p.x - (i.rect.x + i.uv.x + hole.x), p.y - (i.rect.y + i.uv.y + hole.y))
      cov *= clamp01(0.5 + sdRounded(point: atHole, half: hole, radii: SIMD4(repeating: i.radii.w)))
    }
    return i.fill * cov
  }

  private static func evalInsetShadow(_ i: GPUInstance, at p: SIMD2<Float>) -> SIMD4<Float> {
    guard i.rect.z > 0.0 && i.rect.w > 0.0 && i.params.x.isFinite && i.params.z.isFinite else {
      return .zero
    }
    let half = SIMD2(i.rect.z * 0.5, i.rect.w * 0.5)
    let center = SIMD2(i.rect.x + half.x, i.rect.y + half.y)
    let spread = i.params.x
    let ih = SIMD2(max(half.x - spread, 0.0), max(half.y - spread, 0.0))
    let q = p - center - SIMD2(i.uv.x, i.uv.y)
    let lit: Float
    if ih.x <= 0.0 || ih.y <= 0.0 {
      lit = 0.0
    } else if i.params.z < 0.3 {
      let ir = SIMD4(
        copySign(max(abs(i.radii.x) - spread, 0.0), signOf: i.radii.x),
        copySign(max(abs(i.radii.y) - spread, 0.0), signOf: i.radii.y),
        copySign(max(abs(i.radii.z) - spread, 0.0), signOf: i.radii.z),
        copySign(max(abs(i.radii.w) - spread, 0.0), signOf: i.radii.w)
      )
      lit = boxCov(point: q, half: ih, radii: ir)
    } else {
      let m = min(ih.x, ih.y)
      let ir = SIMD4(
        max(min(abs(i.radii.x) - spread, m), 0.0),
        max(min(abs(i.radii.y) - spread, m), 0.0),
        max(min(abs(i.radii.z) - spread, m), 0.0),
        max(min(abs(i.radii.w) - spread, m), 0.0)
      )
      lit = analyticShadow(point: q, half: ih, sigma: i.params.z, radii: ir)
    }
    return i.fill * boxCov(point: p - center, half: half, radii: i.radii) * (1.0 - clamp01(lit))
  }

  private static func evalVerticalGradient(_ i: GPUInstance, at p: SIMD2<Float>) -> SIMD4<Float> {
    guard i.rect.z > 0.0 && i.rect.w > 0.0 else { return .zero }
    let half = SIMD2(i.rect.z * 0.5, i.rect.w * 0.5)
    let center = SIMD2(i.rect.x + half.x, i.rect.y + half.y)
    let d = sdRounded(point: p - center, half: half, radii: i.radii)
    let t = clamp01((p.y - i.rect.y) / max(i.rect.w, 1.0))
    let soft = i.params.z.isFinite ? max(i.params.z, 0.5) : 0.5
    let bw = i.params.x.isFinite ? i.params.x : 0.0
    if bw > 0.0 {
      let innerCov: Float =
        bw >= min(half.x, half.y) ? 0.0 : clamp01(0.5 - (d + bw) / (soft * 2.0))
      return borderOver(
        fill: i.fill, edge: mix4(i.border, i.uv, t: t), d: d,
        innerCov: innerCov, soft: soft, opacity: i.params.w
      )
    }
    return mix4(i.fill, i.uv, t: t) * clamp01(0.5 - d / (soft * 2.0))
  }

  private static func evalRadialGradient(_ i: GPUInstance, at p: SIMD2<Float>) -> SIMD4<Float> {
    guard i.rect.z > 0.0 && i.rect.w > 0.0 else { return .zero }
    let half = SIMD2(i.rect.z * 0.5, i.rect.w * 0.5)
    let center = SIMD2(i.rect.x + half.x, i.rect.y + half.y)
    let soft = i.params.z.isFinite ? max(i.params.z, 0.5) : 0.5
    let lowerOpen = i.params.x >= 1.5
    let upperOpen = i.params.w >= 1.5
    let t0 = lowerOpen ? (i.params.x - 2.0) : i.params.x
    let t1 = upperOpen ? (i.params.w - 2.0) : i.params.w
    let t: Float
    if i.params.z < 0 {
      let x = p.x - i.rect.x
      let y = p.y - i.rect.y
      let q = SIMD2(
        x * i.radii.x + y * i.radii.y + i.uv.x,
        x * i.radii.z + y * i.radii.w + i.uv.y)
      if i.params.z < -2.5 {
        let angle = q == .zero ? 0 : SerenaMath.atan2(q.y, q.x)
        let turn = (angle - i.uv.z) * invTau
        t = (turn - turn.rounded(.down)) * i.uv.w
      } else if i.params.z < -1.5 {
        t = (length2(q) - i.uv.z) * i.uv.w
      } else {
        t = q.x * i.uv.z + q.y * i.uv.w
      }
    } else if i.uv.z > 0.0 {
      guard i.uv.w != 0.0 && i.uv.z.isFinite && i.uv.w.isFinite else { return .zero }
      let dx = (p.x - i.rect.x - i.uv.x) / i.uv.z
      let dy = (p.y - i.rect.y - i.uv.y) / i.uv.w
      t = (dx * dx + dy * dy).squareRoot()
    } else if i.uv.z < 0.0 {
      let q = SIMD2(p.x - i.rect.x - i.uv.x, p.y - i.rect.y - i.uv.y)
      let rawAngle: Float =
        q.y == 0.0
        ? (q.x == 0.0 ? 0.0 : (q.x < 0.0 ? -1.57079633 : 1.57079633))
        : SerenaMath.atan2(q.x, -q.y)
      let turn = (rawAngle - i.uv.w) * invTau
      t = turn - turn.rounded(.down)
    } else {
      let q = p - center
      let bias = i.uv.w.isFinite ? i.uv.w : 0.0
      t = 0.5 + bias + q.x * i.uv.x + q.y * i.uv.y
    }
    if !t.isFinite || (lowerOpen && t < t0) || (upperOpen && t >= t1) {
      return .zero
    }
    let cov =
      i.params.z < 0
      ? 1 : clamp01(0.5 - sdRounded(point: p - center, half: half, radii: i.radii) / (soft * 2.0))
    let u = t1 <= t0 + 1e-6 ? (t >= t0 ? 1.0 : 0.0) : clamp01((t - t0) / (t1 - t0))
    return mix4(i.fill, i.border, t: u) * cov
  }
}

extension UberSDF {
  private static func evalSegment(_ i: GPUInstance, at p: SIMD2<Float>) -> SIMD4<Float> {
    let hw = i.params.x
    guard hw.isFinite && hw > 0.0 else { return .zero }
    let a = SIMD2(i.radii.x, i.radii.y)
    let b = SIMD2(i.radii.z, i.radii.w)
    guard a.x.isFinite && a.y.isFinite && b.x.isFinite && b.y.isFinite else { return .zero }
    let roundCap = i.params.z > 0.5
    let w = max(hw, 0.5)
    let weight = min(hw * 2.0, 1.0)
    let ab = b - a
    let len = length2(ab)
    let ap = p - a
    let d: Float
    if len < 1e-4 {
      if !roundCap { return .zero }
      d = length2(ap) - w
    } else {
      let dir = ab / len
      let along = ap.x * dir.x + ap.y * dir.y
      if roundCap {
        d = length2(ap - dir * min(max(along, 0.0), len)) - w
      } else {
        let across = abs(dir.x * ap.y - dir.y * ap.x)
        let q = SIMD2(abs(along - len * 0.5) - len * 0.5, across - w)
        d = min(max(q.x, q.y), 0.0) + length2(SIMD2(max(q.x, 0.0), max(q.y, 0.0)))
      }
    }
    return i.fill * (clamp01(0.5 - d) * weight)
  }

  private static func evalTriangle(_ i: GPUInstance, at p: SIMD2<Float>) -> SIMD4<Float> {
    let a = SIMD2(i.radii.x, i.radii.y)
    let b = SIMD2(i.radii.z, i.radii.w)
    let c = SIMD2(i.uv.x, i.uv.y)
    let area2 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    guard area2.isFinite && abs(area2) > 1e-6 else { return .zero }
    // Recomputing orientation relative to each edge can round to zero on thin triangles.
    // Use the same signed area for soft normals and canonical shared-edge ownership.
    let positive = area2 > 0
    let aa = UInt32(clampedInt(i.params.x + 0.5, min: 0, max: 31))
    func coverage(_ u: SIMD2<Float>, _ v: SIMD2<Float>, _ bit: UInt32) -> Float {
      if (aa & bit) != 0 { return softEdge(p: p, a: u, b: v, positive: positive) }
      return ownsEdge(p: p, a: u, b: v, positive: positive) ? 1 : 0
    }
    if aa & 16 == 0 {
      return i.fill * (coverage(a, b, 1) * coverage(b, c, 2) * coverage(c, a, 4))
    }
    let d = SIMD2(i.uv.z, i.uv.w)
    if d != c && !ownsEdge(p: p, a: c, b: a, positive: positive) { return .zero }
    // Each pair clips one pixel interval. Multiplying two opposing ramps would
    // overestimate the coverage of a band narrower than a device pixel.
    let opposite = d == c ? 1 : coverage(c, d, 4)
    let height = max(0, coverage(a, b, 1) + opposite - 1)
    let width = max(0, coverage(b, c, 2) + coverage(d, a, 8) - 1)
    return i.fill * (width * height)
  }
}

extension UberSDF {
  // MARK: - Internal Math Helpers

  private static func borderOver(
    fill: SIMD4<Float>,
    edge: SIMD4<Float>,
    d: Float,
    innerCov: Float,
    soft: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    let invSoft2 = 1.0 / (soft * 2.0)
    let cov = clamp01(0.5 - d * invSoft2)
    let ring = max(cov - innerCov, 0.0)
    let safeOpacity = opacity.isFinite ? min(max(opacity, 1e-6), 1.0) : 1.0
    let hide = clamp01(edge.w / safeOpacity)
    return edge * ring + fill * max(cov - hide * ring, 0.0)
  }

  private static func boxCov(
    point: SIMD2<Float>,
    half: SIMD2<Float>,
    radii: SIMD4<Float>
  ) -> Float {
    let r =
      point.x > 0.0
      ? (point.y > 0.0 ? radii.z : radii.y)
      : (point.y > 0.0 ? radii.w : radii.x)
    if r == 0.0 {
      let ex = clamp01(min(half.x, point.x + 0.5) - max(-half.x, point.x - 0.5))
      let ey = clamp01(min(half.y, point.y + 0.5) - max(-half.y, point.y - 0.5))
      return ex * ey
    }
    return clamp01(0.5 - sdRounded(point: point, half: half, radii: radii))
  }

  private static func ownsEdge(
    p: SIMD2<Float>,
    a: SIMD2<Float>,
    b: SIMD2<Float>,
    positive: Bool
  ) -> Bool {
    let swap = a.x > b.x || (a.x == b.x && a.y > b.y)
    let lo = swap ? b : a
    let hi = swap ? a : b
    let e = hi - lo
    let v = e.x * (p.y - lo.y) - e.y * (p.x - lo.x)
    return positive != swap ? (v >= 0.0) : (v < 0.0)
  }

  private static func softEdge(
    p: SIMD2<Float>,
    a: SIMD2<Float>,
    b: SIMD2<Float>,
    positive: Bool
  ) -> Float {
    let e = b - a
    let len = max(length2(e), 1e-6)
    let n = SIMD2(-e.y / len, e.x / len)
    let s: Float = positive ? 1.0 : -1.0
    let d = ((p.x - a.x) * n.x + (p.y - a.y) * n.y) * s
    let t = ((p.x - a.x) * e.x + (p.y - a.y) * e.y) / max(e.x * e.x + e.y * e.y, 1e-6)
    if t < 0.0 || t > 1.0 {
      return d >= 0.0 ? 1.0 : 0.0
    }
    return clamp01(d + 0.5)
  }

  @inlinable static func clamp01(_ x: Float) -> Float {
    x.isFinite ? min(max(x, 0.0), 1.0) : 0.0
  }
  @inlinable static func clampedInt(_ value: Float, min lo: Int, max hi: Int) -> Int {
    guard value.isFinite else { return lo }
    if value <= Float(lo) { return lo }
    if value >= Float(hi) { return hi }
    return Int(value)
  }
  @inlinable static func length2(_ v: SIMD2<Float>) -> Float {
    (v.x * v.x + v.y * v.y).squareRoot()
  }
  @inlinable static func mix4(_ a: SIMD4<Float>, _ b: SIMD4<Float>, t: Float) -> SIMD4<Float> {
    a * (1.0 - t) + b * t
  }
  @inlinable static func copySign(_ magnitude: Float, signOf signSource: Float) -> Float {
    signSource < 0.0 && magnitude > 0.0 ? -magnitude : magnitude
  }
}
