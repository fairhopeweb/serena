internal import SerenaCore
package import SerenaRender

/// Captured backdrop pair (unblurred + coarse dual-filter blurred) for `PrimitiveKind.effect`.
package struct PreparedEffectBackdrop: Sendable {
  package let origin: SIMD2<Float>
  package let size: SIMD2<Float>
  package let backdrop: LinearFramebuffer
  package let blurred: LinearFramebuffer

  package init(
    origin: SIMD2<Float>,
    size: SIMD2<Float>,
    backdrop: LinearFramebuffer,
    blurred: LinearFramebuffer
  ) {
    self.origin = origin
    self.size = size
    self.backdrop = backdrop
    self.blurred = blurred
  }

  package func sampleBackdrop(at worldPoint: SIMD2<Float>) -> SIMD4<Float> {
    guard size.x > 0.0 && size.y > 0.0 else { return .zero }
    let u = min(max((worldPoint.x - origin.x) / size.x, 0.0), 1.0)
    let v = min(max((worldPoint.y - origin.y) / size.y, 0.0), 1.0)
    return backdrop.sampleBilinearUV(u: u, v: v, clampToEdge: true)
  }

  package func sampleBlurred(at worldPoint: SIMD2<Float>) -> SIMD4<Float> {
    guard size.x > 0.0 && size.y > 0.0 else { return .zero }
    let u = min(max((worldPoint.x - origin.x) / size.x, 0.0), 1.0)
    let v = min(max((worldPoint.y - origin.y) / size.y, 0.0), 1.0)
    return blurred.sampleBilinearUV(u: u, v: v, clampToEdge: true)
  }
}

/// Pure-Swift CPU reference evaluator for all `EffectKind` built-ins and custom `EffectRegistry`
/// hooks, matching `MetalShaders+Effects.swift` (MSL) and `ShadersWGSL+Effects.swift` (WGSL).
package enum EffectEvaluator {
  private static let pi: Float = 3.14159265
  private static let tau: Float = 6.28318530

  /// Evaluates `payload` at device-pixel center `point`, returning premultiplied linear RGBA.
  package static func evaluate(
    payload: GPUEffectPayload,
    at point: SIMD2<Float>,
    backdrop: PreparedEffectBackdrop? = nil,
    resources: AtlasResources = AtlasResources()
  ) -> SIMD4<Float> {
    guard
      payload.rect.x.isFinite && payload.rect.y.isFinite
        && payload.rect.z.isFinite && payload.rect.w.isFinite,
      payload.rect.z > 0.0 && payload.rect.w > 0.0,
      point.x.isFinite && point.y.isFinite
    else {
      return .zero
    }
    let opacity = UberSDF.clamp01(payload.timing.w)
    guard opacity > 0.0 else { return .zero }

    let half = SIMD2(payload.rect.z * 0.5, payload.rect.w * 0.5)
    let center = SIMD2(payload.rect.x + half.x, payload.rect.y + half.y)
    let local = point - center
    let uv = SIMD2(
      UberSDF.clamp01((point.x - payload.rect.x) / max(payload.rect.z, 1e-4)),
      UberSDF.clamp01((point.y - payload.rect.y) / max(payload.rect.w, 1e-4))
    )
    let d = UberSDF.sdRounded(point: local, half: half, radii: payload.radii)
    let shapeCov = UberSDF.clamp01(0.5 - d)

    switch payload.kind {
    case .meshGradient:
      return evalMeshGradient(payload, uv: uv, shapeCov: shapeCov, opacity: opacity)
    case .glow:
      return evalGlow(payload, local: local, distance: d, opacity: opacity)
    case .pulse:
      return evalPulse(payload, distance: d, opacity: opacity)
    case .grain:
      return evalGrain(payload, point: point, shapeCov: shapeCov, opacity: opacity)
    case .shimmer:
      return evalShimmer(payload, uv: uv, shapeCov: shapeCov, opacity: opacity)
    case .metaball, .liquidGlass:
      func render(_ values: Span<SIMD4<Float>>) -> SIMD4<Float> {
        if payload.kind == .metaball {
          guard values.count >= 3 else { return .zero }
          let surface = glassSDF(point: point, payload: payload, values: values)
          return surface.1 * (shapeCov * opacity * UberSDF.clamp01(0.5 - surface.0))
        }
        return evalLiquidGlass(
          payload, point: point, opacity: opacity, backdrop: backdrop, values: values)
      }
      return resources.effectArena?.withUniforms(for: payload, render) ?? render(.init())
    case .audioBars:
      return evalAudioBars(payload, point: point, shapeCov: shapeCov, opacity: opacity)
    case .custom:
      return evalCustom(
        payload, point: point, uv: uv, shapeCov: shapeCov, opacity: opacity,
        backdrop: backdrop, resources: resources
      )
    }
  }

  private static func evalMeshGradient(
    _ p: GPUEffectPayload,
    uv: SIMD2<Float>,
    shapeCov: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    if shapeCov <= 0.0 { return .zero }
    let speed = (p.params.x.isFinite && p.params.x != 0.0) ? p.params.x : 1.0
    let t = (p.timing.x.isFinite ? p.timing.x : 0.0) * speed
    let amp = min(max(p.timing.y.isFinite ? p.timing.y : 0.0, 0.0), 0.5)
    let wx = SerenaMath.sin(uv.y * pi + t) * SerenaMath.cos(uv.x * 2.0 - t * 0.7) * amp
    let wy = SerenaMath.cos(uv.x * pi - t * 0.8) * SerenaMath.sin(uv.y * 2.0 + t * 0.6) * amp
    let u = UberSDF.clamp01(uv.x + wx)
    let v = UberSDF.clamp01(uv.y + wy)
    let su = u * u * (3.0 - 2.0 * u)
    let sv = v * v * (3.0 - 2.0 * v)
    let top = mix4(p.color0, p.color1, su)
    let bot = mix4(p.color2, p.color3, su)
    return mix4(top, bot, sv) * (shapeCov * opacity)
  }

  private static func evalGlow(
    _ p: GPUEffectPayload,
    local: SIMD2<Float>,
    distance d: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    let radius = max(p.timing.z.isFinite ? p.timing.z : 1.0, 1.0)
    let intensity = max(p.timing.y.isFinite ? p.timing.y : 1.0, 0.0)
    let outside = max(d, 0.0)
    let cut = 1.0 - smoothstep(radius * 2.2, radius * 3.0, outside)
    if cut <= 0.0 { return .zero }

    let style = GlowStyle(rawValue: p.style) ?? .soft
    switch style {
    case .soft:
      let w = UberSDF.clamp01(SerenaMath.exp(-outside / radius) * cut * intensity)
      return p.color0 * (w * opacity)
    case .neon:
      let core = SerenaMath.exp(-abs(d) / max(radius * 0.18, 1.0))
      let halo = SerenaMath.exp(-outside / radius) * 0.55
      let w = UberSDF.clamp01((core + halo) * cut * intensity)
      let coreBoost = UberSDF.clamp01(core * 0.6 * intensity)
      let a = UberSDF.clamp01(p.color0.w * w)
      let boost = p.color0.w * coreBoost * 0.5
      let rgb = SIMD3<Float>(
        min(p.color0.x * w + boost, a),
        min(p.color0.y * w + boost, a),
        min(p.color0.z * w + boost, a)
      )
      return SIMD4(rgb.x, rgb.y, rgb.z, a) * opacity
    case .aura:
      let time = p.timing.x.isFinite ? p.timing.x : 0.0
      let angle = SerenaMath.atan2(local.y, local.x) + time * 1.2
      let mixT = 0.5 + 0.5 * SerenaMath.sin(angle * 2.0)
      let c2 =
        p.color1.w > 0.001
        ? p.color1
        : SIMD4(p.color0.z, p.color0.x, p.color0.y, p.color0.w)
      let tint = mix4(p.color0, c2, mixT)
      let halo = SerenaMath.exp(-outside / radius) * cut
      let rim = SerenaMath.exp(-abs(d) / max(radius * 0.35, 1.0)) * 0.4 * cut
      let w = UberSDF.clamp01((halo + rim) * intensity)
      return tint * (w * opacity)
    }
  }

  private static func evalPulse(
    _ p: GPUEffectPayload,
    distance d: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    let radius = max(p.timing.z.isFinite ? p.timing.z : 1.0, 1.0)
    let intensity = max(p.timing.y.isFinite ? p.timing.y : 1.0, 0.0)
    let time = max(p.timing.x.isFinite ? p.timing.x : 0.0, 0.0)
    let speed = (p.params.x.isFinite && p.params.x > 0.0) ? p.params.x : 1.0
    let phase = fract(time * speed)

    let style = PulseStyle(rawValue: p.style) ?? .radar
    switch style {
    case .radar:
      let ringDist = phase * radius
      let ringW = max(radius * 0.14, 2.0)
      let q = (d - ringDist) / ringW
      let band = SerenaMath.exp(-(q * q))
      let mask =
        (1.0 - phase) * smoothstep(-2.0, 0.5, d)
        * (1.0 - smoothstep(radius - 2.0, radius + 1.0, d))
      let w = UberSDF.clamp01(band * mask * intensity)
      return p.color0 * (w * opacity)
    case .breathe:
      let breath = 0.5 - 0.5 * SerenaMath.cos(time * speed * tau)
      let reach = max(radius * (0.35 + 0.65 * breath), 1.0)
      let outside = max(d, 0.0)
      let falloff =
        SerenaMath.exp(-outside / reach) * (1.0 - smoothstep(radius * 0.75, radius + 1.0, outside))
      let w = UberSDF.clamp01(falloff * (0.35 + 0.65 * breath) * intensity)
      return p.color0 * (w * opacity)
    case .ripple:
      let p1 = fract(phase + 0.5)
      let rw = max(radius * 0.12, 1.75)
      let q0 = (d - phase * radius) / rw
      let q1 = (d - p1 * radius) / rw
      let r0 = SerenaMath.exp(-(q0 * q0)) * (1.0 - phase)
      let r1 = SerenaMath.exp(-(q1 * q1)) * (1.0 - p1)
      let mask =
        smoothstep(-2.0, 0.5, d) * (1.0 - smoothstep(radius - 2.0, radius + 1.0, d))
      let w = UberSDF.clamp01((r0 + r1) * mask * intensity)
      return p.color0 * (w * opacity)
    }
  }

  private static func evalGrain(
    _ p: GPUEffectPayload,
    point: SIMD2<Float>,
    shapeCov: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    if shapeCov <= 0.0 { return .zero }
    let intensity = UberSDF.clamp01(p.timing.y)
    let rawTime = (p.timing.x.isFinite && p.timing.x > 0.0) ? min(p.timing.x, 100_000.0) : 0.0
    let safeX = min(max(point.x.rounded(.down), 0.0), 1_048_575.0)
    let safeY = min(max(point.y.rounded(.down), 0.0), 1_048_575.0)
    let safeT = min(max((rawTime * 24.0).rounded(.down), 0.0), 2_400_000.0)
    let hx = UInt32(safeX)
    let hy = UInt32(safeY)
    let ht = UInt32(safeT)
    var h = (hx &* 73_856_093) ^ (hy &* 19_349_663) ^ (ht &* 83_492_791)
    h = (h ^ (h >> 16)) &* 0x45d9_f3b
    h = (h ^ (h >> 16)) &* 0x45d9_f3b
    h = h ^ (h >> 16)
    let n = Float(h & 0xFFFF) / 65_535.0
    let tint = p.color0.w > 0.001 ? p.color0 : SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
    return tint * (n * intensity * shapeCov * opacity)
  }

  private static func evalShimmer(
    _ p: GPUEffectPayload,
    uv: SIMD2<Float>,
    shapeCov: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    if shapeCov <= 0.0 { return .zero }
    let time = max(p.timing.x.isFinite ? p.timing.x : 0.0, 0.0)
    let intensity = UberSDF.clamp01(p.timing.y)
    let speed = (p.params.x.isFinite && p.params.x > 0.0) ? p.params.x : 1.0
    let angle = p.params.y.isFinite ? p.params.y : 0.45
    let bandW =
      (p.timing.z.isFinite && p.timing.z > 0.0) ? min(max(p.timing.z, 0.05), 1.0) : 0.28
    let dir = SIMD2(SerenaMath.cos(angle), SerenaMath.sin(angle))
    let proj = (uv.x - 0.5) * dir.x + (uv.y - 0.5) * dir.y + 0.5
    let sweep = fract(time * speed) * 2.2 - 0.6
    let highlight = UberSDF.clamp01(1.0 - abs(proj - sweep) / bandW)
    let soft = highlight * highlight * (3.0 - 2.0 * highlight)
    let tint = p.color0.w > 0.001 ? p.color0 : SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
    return tint * (soft * intensity * shapeCov * opacity)
  }
}

extension EffectEvaluator {
  internal static func evalLiquidGlass(
    _ p: GPUEffectPayload,
    point: SIMD2<Float>,
    opacity: Float,
    backdrop: PreparedEffectBackdrop?, values: Span<SIMD4<Float>>
  ) -> SIMD4<Float> {
    let (d, tint) = glassSDF(point: point, payload: p, values: values)
    let cov = UberSDF.clamp01(0.5 - d)
    var shadow = SIMD4<Float>.zero
    if p.shadowColor.w > 0 && cov < 1 {
      let pos = point - SIMD2(p.shadowParams.x, p.shadowParams.y)
      let sd = glassSDF(point: pos, payload: p, values: values).0
      let extent = max(2 * p.shadowParams.z, 0.5)
      let t = UberSDF.clamp01(0.5 - sd / (2 * extent))
      shadow = p.shadowColor * (t * t * (3 - 2 * t) * (1 - cov))
    }
    if cov <= 0.0 { return shadow * opacity }

    let eps: Float = 0.75
    let gx =
      glassSDF(point: point + SIMD2(eps, 0.0), payload: p, values: values).0
      - glassSDF(point: point - SIMD2(eps, 0.0), payload: p, values: values).0
    let gy =
      glassSDF(point: point + SIMD2(0.0, eps), payload: p, values: values).0
      - glassSDF(point: point - SIMD2(0.0, eps), payload: p, values: values).0
    let glen = (gx * gx + gy * gy).squareRoot()
    let n = glen > 1e-4 ? SIMD2(gx / glen, gy / glen) : SIMD2<Float>(0.0, -1.0)

    let bevel = min(max(p.params.x > 0.0 ? p.params.x : 14.0, 2.0), 48.0)
    let intensity = min(max(p.timing.y.isFinite ? p.timing.y : 1.0, 0.0), 2.0)
    let edgeDepth = UberSDF.clamp01(-d / bevel)
    let slope = (1.0 - edgeDepth) * (1.0 - edgeDepth)
    let refractPx = n * (-slope * bevel * 0.55 * intensity)
    let dispPx = n * (slope * min(bevel * 0.14, 3.0) * intensity)

    let refracted = sampleRefractedGlass(
      point: point, refractPx: refractPx, dispPx: dispPx,
      edgeDepth: edgeDepth, style: p.style, backdrop: backdrop
    )
    let baseRGB = SIMD3(
      tint.x + refracted.x * (1.0 - tint.w),
      tint.y + refracted.y * (1.0 - tint.w),
      tint.z + refracted.z * (1.0 - tint.w)
    )
    let baseA = UberSDF.clamp01(tint.w + refracted.w * (1.0 - tint.w))

    let spec = computeGlassSpecular(
      payload: p, point: point, normal: n, distance: d,
      slope: slope, bevel: bevel, intensity: intensity
    )
    let rimCol =
      p.color1.w > 0.001
      ? SIMD3(p.color1.x, p.color1.y, p.color1.z)
      : SIMD3<Float>(1.0, 1.0, 1.0)
    let outA = UberSDF.clamp01(max(baseA, spec))
    let r = min(max(baseRGB.x + rimCol.x * spec * (1.0 - baseRGB.x * 0.35), 0.0), outA)
    let g = min(max(baseRGB.y + rimCol.y * spec * (1.0 - baseRGB.y * 0.35), 0.0), outA)
    let b = min(max(baseRGB.z + rimCol.z * spec * (1.0 - baseRGB.z * 0.35), 0.0), outA)
    return (SIMD4(r, g, b, outA) * cov + shadow) * opacity
  }

  private static func sampleRefractedGlass(
    point: SIMD2<Float>,
    refractPx: SIMD2<Float>,
    dispPx: SIMD2<Float>,
    edgeDepth: Float,
    style: UInt32,
    backdrop: PreparedEffectBackdrop?
  ) -> SIMD4<Float> {
    guard let backdrop else { return .zero }
    let frost: Float =
      (style == GlassVisualStyle.clear.rawValue)
      ? 0.25
      : (0.35 + (0.72 - 0.35) * edgeDepth)
    let pR = point + refractPx + dispPx
    let pG = point + refractPx
    let pB = point + refractPx - dispPx
    let sharpR = backdrop.sampleBackdrop(at: pR)
    let sharpG = backdrop.sampleBackdrop(at: pG)
    let sharpB = backdrop.sampleBackdrop(at: pB)
    let blurR = backdrop.sampleBlurred(at: pR)
    let blurG = backdrop.sampleBlurred(at: pG)
    let blurB = backdrop.sampleBlurred(at: pB)
    return SIMD4(
      sharpR.x + (blurR.x - sharpR.x) * frost,
      sharpG.y + (blurG.y - sharpG.y) * frost,
      sharpB.z + (blurB.z - sharpB.z) * frost,
      UberSDF.clamp01(sharpG.w + (blurG.w - sharpG.w) * frost)
    )
  }

  private static func computeGlassSpecular(
    payload p: GPUEffectPayload,
    point: SIMD2<Float>,
    normal n: SIMD2<Float>,
    distance d: Float,
    slope: Float,
    bevel: Float,
    intensity: Float
  ) -> Float {
    let n3 = normalize3(
      SIMD3(n.x * slope * 1.15, n.y * slope * 1.15, max(1.0 - slope * 0.65, 0.25)))
    let v3 = SIMD3<Float>(0.0, 0.0, 1.0)
    let ndotv = UberSDF.clamp01(n3.z)
    let fresnel = 0.04 + 0.96 * safePow(1.0 - ndotv, 4.0)
    let rimBand: Float = p.color1.w > 0 ? SerenaMath.exp(-abs(d + 0.75) * 0.9) : 0

    let dirLight = normalize3(SIMD3<Float>(-0.45, -0.75, 0.48))
    let dirHalf = normalize3(dirLight + v3)
    let dirSpec = safePow(max(dot3(n3, dirHalf), 0.0), 28.0) * (0.28 + 0.52 * slope)

    var ptrSpec: Float = 0.0
    var ptrSheen: Float = 0.0
    if p.params.z.isFinite && p.params.w.isFinite && p.params.z >= 0.0 && p.params.w >= 0.0 {
      let ptrBox = p.rect
      let ptrPx = SIMD2(ptrBox.x + p.params.z * ptrBox.z, ptrBox.y + p.params.w * ptrBox.w)
      let toPtr = ptrPx - point
      let ptrDist = (toPtr.x * toPtr.x + toPtr.y * toPtr.y).squareRoot()
      let denom = max(min(ptrBox.z, ptrBox.w) * 0.85, 24.0)
      let falloff = SerenaMath.exp(-ptrDist / denom)
      let ptrDir = normalize3(SIMD3(toPtr.x, toPtr.y, max(bevel * 2.5, 28.0)))
      let ptrHalf = normalize3(ptrDir + v3)
      ptrSpec = safePow(max(dot3(n3, ptrHalf), 0.0), 18.0) * falloff * 0.65
      ptrSheen = falloff * 0.14
    }
    return UberSDF.clamp01(
      (fresnel * 0.55 + rimBand * 0.32 + dirSpec + ptrSpec + ptrSheen) * intensity
    )
  }

  private static func glassSDF(
    point: SIMD2<Float>, payload p: GPUEffectPayload, values: Span<SIMD4<Float>>
  ) -> (Float, SIMD4<Float>) {
    let count = min(values.count / 3, 8)
    let k = p.params.y > 0 && p.params.y < 1e20 ? min(p.params.y, 4096) : 0
    var distance: Float = 0
    var tint = p.color0
    for i in 0..<max(1, count) {
      let rect = count > 0 ? values[i * 3] : p.rect
      let radii = count > 0 ? values[i * 3 + 1] : p.radii
      let color = count > 0 ? values[i * 3 + 2] : p.color0
      let half = SIMD2(rect.z, rect.w) * 0.5
      let d = UberSDF.sdRounded(
        point: point - (SIMD2(rect.x, rect.y) + half), half: half, radii: radii)
      if i == 0 || k == 0 {
        if i == 0 || d < distance {
          distance = d
          tint = color
        }
      } else {
        let h = UberSDF.clamp01(0.5 + 0.5 * (d - distance) / k)
        distance = d + (distance - d) * h - k * h * (1 - h)
        tint = mix4(color, tint, h)
      }
    }
    return (distance, tint)
  }

  internal static func evalAudioBars(
    _ p: GPUEffectPayload,
    point: SIMD2<Float>,
    shapeCov: Float,
    opacity: Float
  ) -> SIMD4<Float> {
    if shapeCov <= 0.0 { return .zero }
    let count = p.style > 0 ? Int(min(p.style, 16)) : 16
    let slotW = p.rect.z / Float(count)
    let rel = SIMD2(point.x - p.rect.x, point.y - p.rect.y)
    let rawIdx = (rel.x / max(slotW, 1e-4)).rounded(.down)
    let idx: Int
    if !rawIdx.isFinite || rawIdx <= 0.0 {
      idx = 0
    } else if rawIdx >= Float(count - 1) {
      idx = count - 1
    } else {
      idx = Int(rawIdx)
    }
    let level = UberSDF.clamp01(fetchBar(p, index: idx))
    let gapRatio =
      (p.params.x.isFinite && p.params.x > 0.0) ? min(max(p.params.x, 0.05), 0.8) : 0.32
    let barW = max(slotW * (1.0 - gapRatio), 1.0)
    let minH = min(barW, p.rect.w)
    let barH = minH + (p.rect.w - minH) * level
    let barCX = (Float(idx) + 0.5) * slotW
    let barCY = p.params.y > 0.5 ? (p.rect.w - barH * 0.5) : (p.rect.w * 0.5)
    let barHalf = SIMD2(barW * 0.5, barH * 0.5)
    let maxPill = min(barHalf.x, barHalf.y)
    let pillR = (p.timing.z > 0.0) ? min(p.timing.z, maxPill) : maxPill
    let bd = UberSDF.sdRounded(
      point: SIMD2(rel.x - barCX, rel.y - barCY),
      half: barHalf,
      radii: SIMD4(repeating: pillR)
    )
    let barCov = UberSDF.clamp01(0.5 - bd) * shapeCov
    if barCov <= 0.0 { return .zero }
    let gradT = UberSDF.clamp01(1.0 - (rel.y - (barCY - barHalf.y)) / max(barH, 1.0))
    let topCol = p.color1.w > 0.001 ? p.color1 : p.color0
    return mix4(p.color0, topCol, gradT) * (barCov * opacity)
  }

  internal static func evalCustom(
    _ p: GPUEffectPayload,
    point: SIMD2<Float>,
    uv: SIMD2<Float>,
    shapeCov: Float,
    opacity: Float,
    backdrop: PreparedEffectBackdrop?,
    resources: AtlasResources
  ) -> SIMD4<Float> {
    if p.customShaderID != 0,
      let shader = resources.effectRegistry?.shader(for: p.customShaderID)
        ?? EffectRegistry.shared.shader(for: p.customShaderID),
      let evaluator = shader.cpuEvaluator
    {
      let sampleBg: (SIMD2<Float>) -> SIMD4<Float> = { pt in
        backdrop?.sampleBackdrop(at: pt) ?? .zero
      }
      let sampleBlur: (SIMD2<Float>) -> SIMD4<Float> = { pt in
        backdrop?.sampleBlurred(at: pt) ?? .zero
      }
      func sampleTexture(_ slot: Int, _ uv: SIMD2<Float>) -> SIMD4<Float> {
        guard let id = p.auxiliary(slot) else { return .zero }
        return resources.sampleAuxiliary(id, uv: uv)
      }
      func evaluate(_ uniforms: Span<SIMD4<Float>>) -> SIMD4<Float> {
        var site = EffectSite(payload: p)
        // Raw overrides and malformed ranges have no usable arena slice.
        site.arenaCount = UInt16(uniforms.count)
        if uniforms.isEmpty { site.arenaOffset = 0 }
        return evaluator(point, site, sampleBg, sampleBlur, uniforms, sampleTexture)
          * (shapeCov * opacity)
      }
      return resources.effectArena?.withUniforms(for: p, evaluate) ?? evaluate(.init())
    }
    if shapeCov <= 0.0 { return .zero }
    let tint = mix4(p.color0, p.color1.w > 0.001 ? p.color1 : p.color0, uv.x)
    if p.phase == .backdrop, let backdrop {
      let bg = backdrop.sampleBackdrop(at: point)
      let w = UberSDF.clamp01(p.timing.y)
      return mix4(bg, tint, w) * (shapeCov * opacity)
    }
    return tint * (UberSDF.clamp01(p.timing.y) * shapeCov * opacity)
  }

  private static func fetchBar(_ p: GPUEffectPayload, index: Int) -> Float {
    let vec: SIMD4<Float> =
      switch index >> 2 {
      case 0: p.bars0
      case 1: p.bars1
      case 2: p.bars2
      default: p.bars3
      }
    return vec[index & 3]
  }

  internal static func mix4(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ t: Float) -> SIMD4<Float> {
    a + (b - a) * t
  }

  internal static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
    let denom = edge1 - edge0
    guard abs(denom) > 1e-6 else { return x >= edge1 ? 1.0 : 0.0 }
    let t = UberSDF.clamp01((x - edge0) / denom)
    return t * t * (3.0 - 2.0 * t)
  }

  internal static func fract(_ x: Float) -> Float {
    x - x.rounded(.down)
  }

  private static func safePow(_ x: Float, _ y: Float) -> Float {
    x > 0.0 ? SerenaMath.pow(x, y) : (y == 0.0 ? 1.0 : 0.0)
  }

  private static func dot3(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
    a.x * b.x + a.y * b.y + a.z * b.z
  }

  private static func normalize3(_ v: SIMD3<Float>) -> SIMD3<Float> {
    let len = (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
    return len > 1e-6 ? (v * (1.0 / len)) : SIMD3(0.0, 0.0, 1.0)
  }
}
