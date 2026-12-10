public import SerenaRender

/// R8 single-channel coverage atlas page for `PrimitiveKind.glyph`.
public struct GlyphPage: Sendable, Equatable {
  public let width: Int
  public let height: Int
  public var bytes: [UInt8]

  public init(width: Int, height: Int, bytes: [UInt8]) {
    precondition(width >= 0 && height >= 0, "GlyphPage dimensions must be non-negative")
    precondition(bytes.count == width * height, "GlyphPage expects width * height R8 bytes")
    self.width = width
    self.height = height
    self.bytes = bytes
  }

  @inlinable
  public func sample(x: Int, y: Int) -> UInt8 {
    guard x >= 0 && x < width && y >= 0 && y < height else { return 0 }
    return bytes[y * width + x]
  }
}

/// Single xy-monotone quadratic Bezier contour piece for Windfoil closed-form box coverage.
@frozen
public struct QuadraticOutlinePiece: BitwiseCopyable, Sendable, Equatable {
  public var p0: SIMD2<Float>
  public var p1: SIMD2<Float>
  public var p2: SIMD2<Float>

  @inlinable
  public init(p0: SIMD2<Float>, p1: SIMD2<Float>, p2: SIMD2<Float>) {
    self.p0 = p0
    self.p1 = p1
    self.p2 = p2
  }
}

/// Pure-Swift Windfoil quadratic outline glyph store mirroring Rune's `outline.wgsl` closed-form
/// box-filtered winding integral (`DesLauriers 2026`).
public struct WindfoilOutlineStore: Sendable, Equatable {
  public var records: [[QuadraticOutlinePiece]]

  public init(records: [[QuadraticOutlinePiece]] = []) {
    self.records = records
  }

  public mutating func register(_ pieces: [QuadraticOutlinePiece]) -> Int {
    let id = records.count
    records.append(pieces)
    return id
  }

  /// Evaluates exact Windfoil box-filtered coverage of record `recordIndex` over pixel box
  /// `[-hx, hx] × [-hw, hw]` around `local` (rest px from pen, y-up) at font `scale`.
  public func coverage(
    recordIndex: Int,
    local: SIMD2<Float>,
    scale: Float,
    hw: Float,
    hx: Float
  ) -> Float {
    guard recordIndex >= 0 && recordIndex < records.count else { return 0.0 }
    var acc: Float = 0.0
    for piece in records[recordIndex] {
      let q1 = piece.p0 * scale - local
      let q2 = piece.p1 * scale - local
      let q3 = piece.p2 * scale - local
      let lo = max(-hw, min(q1.y, q3.y))
      let hi = min(hw, max(q1.y, q3.y))
      if hi <= lo || max(q1.x, q3.x) <= -hx {
        continue
      }
      if min(q1.x, q3.x) >= hx {
        acc += 2.0 * hx * (min(max(q3.y, -hw), hw) - min(max(q1.y, -hw), hw))
        continue
      }
      acc += Self.integratePiece(q1: q1, q2: q2, q3: q3, lo: lo, hi: hi, hx: hx)
    }
    return min(abs(acc) / max(4.0 * hx * hw, 1e-6), 1.0)
  }

  private static func integrateInside(
    a2: SIMD2<Float>,
    a1: SIMD2<Float>,
    x0: Float,
    ta: Float,
    tb: Float,
    hx: Float
  ) -> Float {
    if tb <= ta {
      return 0.0
    }
    let tm = 0.5 * (ta + tb)
    let d = 0.5 * (tb - ta)
    let xMid = (a2.x * tm + a1.x) * tm + x0 + hx
    let dMid = 2.0 * a2 * tm + a1
    return 2.0 * d * xMid * dMid.y
      + (2.0 * d * d * d / 3.0) * (a2.x * dMid.y + 2.0 * a2.y * dMid.x)
  }

  private static func solveMonotoneRoot(
    a2: Float,
    a1: Float,
    p0: Float,
    p2: Float,
    target: Float,
    rising: Bool
  ) -> Float {
    let sg: Float = rising ? 1.0 : -1.0
    let c = p0 - target
    if c * sg >= 0.0 {
      return 0.0
    }
    if (p2 - target) * sg <= 0.0 {
      return 1.0
    }
    let sq = max(a1 * a1 - 4.0 * a2 * c, 0.0).squareRoot()
    let qq = -0.5 * (a1 + (a1 >= 0.0 ? sq : -sq))
    let useR1 = (a1 < 0.0) == rising
    let num = useR1 ? qq : c
    let den = useR1 ? a2 : qq
    return den == 0.0 ? 0.0 : min(max(num / den, 0.0), 1.0)
  }

  private static func integratePiece(
    q1: SIMD2<Float>,
    q2: SIMD2<Float>,
    q3: SIMD2<Float>,
    lo: Float,
    hi: Float,
    hx: Float
  ) -> Float {
    let a2 = q1 - 2.0 * q2 + q3
    let a1 = 2.0 * (q2 - q1)
    let yRising = q3.y >= q1.y
    let xRising = q3.x >= q1.x
    let ty0 = solveMonotoneRoot(
      a2: a2.y, a1: a1.y, p0: q1.y, p2: q3.y, target: yRising ? lo : hi, rising: yRising
    )
    let ty1 = solveMonotoneRoot(
      a2: a2.y, a1: a1.y, p0: q1.y, p2: q3.y, target: yRising ? hi : lo, rising: yRising
    )
    if ty1 <= ty0 {
      return 0.0
    }
    let txLo = solveMonotoneRoot(
      a2: a2.x, a1: a1.x, p0: q1.x, p2: q3.x, target: -hx, rising: xRising
    )
    let txHi = solveMonotoneRoot(
      a2: a2.x, a1: a1.x, p0: q1.x, p2: q3.x, target: hx, rising: xRising
    )
    let tc0 = min(max(txLo, ty0), ty1)
    let tc1 = min(max(txHi, ty0), ty1)
    let t1 = xRising ? tc0 : tc1
    let t2 = max(xRising ? tc1 : tc0, t1)

    var acc = integrateInside(a2: a2, a1: a1, x0: q1.x, ta: t1, tb: t2, hx: hx)
    let rab0 = xRising ? t2 : ty0
    let rab1 = xRising ? ty1 : t1
    let d = max(rab1 - rab0, 0.0)
    let tm = 0.5 * (rab0 + rab1)
    acc += d * (2.0 * a2.y * tm + a1.y) * (2.0 * hx)
    return acc
  }
}

/// Immutable atlas resources referenced by `UberSDF` during tile rasterization.
public struct AtlasResources: Sendable {
  public var images: [RGBA8Framebuffer]
  public var glyphPages: [GlyphPage]
  public var outlineStore: WindfoilOutlineStore?
  public var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)?
  public var effectPayloads: [GPUEffectPayload]
  public var effectRegistry: EffectRegistry?

  public init(
    images: [RGBA8Framebuffer] = [],
    glyphPages: [GlyphPage] = [],
    outlineStore: WindfoilOutlineStore? = nil,
    outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)? = nil,
    effectPayloads: [GPUEffectPayload] = [],
    effectRegistry: EffectRegistry? = nil
  ) {
    self.images = images
    self.glyphPages = glyphPages
    self.outlineStore = outlineStore
    self.outlineEvaluator = outlineEvaluator
    self.effectPayloads = effectPayloads
    self.effectRegistry = effectRegistry
  }
}

/// Decoded soft-edge rectangular and rounded/continuous clip mask (`clip.wgsl`).
public struct ClipEvaluator: Sendable, Equatable {
  public let rect: SIMD4<Float>
  public let fadeWidths: SIMD4<Float>
  public let offsets: SIMD4<Float>
  public let stopFlags: SIMD4<UInt32>
  public let stopTs: SIMD4<Float>
  public let stopYs: SIMD4<Float>
  public let radii: SIMD4<Float>?

  public init(clip: SIMD4<Float>, fade: SIMD4<UInt32>, fadeStops: SIMD2<Float> = .zero) {
    self.rect = clip
    if (fade.x | fade.y) != 0 {
      let xy = UberSDF.unpackFloat16x2(fade.x)
      let zw = UberSDF.unpackFloat16x2(fade.y)
      self.fadeWidths = SIMD4(xy.x, xy.y, zw.x, zw.y)
    } else {
      self.fadeWidths = .zero
    }
    let z = fade.z
    self.offsets = SIMD4(
      Float(z & 0x7F) / 127.0,
      Float((z >> 8) & 0x7F) / 127.0,
      Float((z >> 16) & 0x7F) / 127.0,
      Float((z >> 24) & 0x7F) / 127.0
    )
    self.stopFlags = SIMD4(
      (z & 0x80) != 0 ? 1 : 0,
      ((z >> 8) & 0x80) != 0 ? 1 : 0,
      ((z >> 16) & 0x80) != 0 ? 1 : 0,
      ((z >> 24) & 0x80) != 0 ? 1 : 0
    )
    if (z & 0x8080_8080) != 0 {
      let lo = UInt32(UberSDF.clampedInt(fadeStops.x + 0.5, min: 0, max: 16_777_215))
      let hi = UInt32(UberSDF.clampedInt(fadeStops.y + 0.5, min: 0, max: 16_777_215))
      let inv200: Float = 1.0 / 200.0
      self.stopTs = SIMD4(
        Float(lo & 0xFF) * inv200,
        Float((lo >> 16) & 0xFF) * inv200,
        Float((hi >> 8) & 0xFF) * inv200,
        1.0
      )
      self.stopYs = SIMD4(
        Float((lo >> 8) & 0xFF) * inv200,
        Float(hi & 0xFF) * inv200,
        Float((hi >> 16) & 0xFF) * inv200,
        1.0
      )
    } else {
      self.stopTs = SIMD4(0.0, 0.0, 0.0, 1.0)
      self.stopYs = SIMD4(0.0, 0.0, 0.0, 1.0)
    }
    self.radii = fade.w == 0 ? nil : UberSDF.unpackClipRadii(fade.w)
  }

  /// Returns clip coverage in `[0, 1]` at device-pixel center `point` (`clip_alpha_stops`).
  public func alpha(at point: SIMD2<Float>) -> Float {
    guard rect.x.isFinite && rect.y.isFinite && rect.z.isFinite && rect.w.isFinite,
      rect.z > rect.x && rect.w > rect.y,
      point.x.isFinite && point.y.isFinite
    else {
      return 0.0
    }
    let hard = SIMD4(point.x - rect.x, point.y - rect.y, rect.z - point.x, rect.w - point.y)
    var coverage: Float = 1.0
    for edge in 0..<4 {
      let d = hard[edge]
      let f = fadeWidths[edge]
      let o = offsets[edge]
      let isStops = stopFlags[edge] != 0
      let a: Float
      if o >= 1.0 {
        a = UberSDF.ramp(distance: d, fade: 0.0)
      } else if o > 0.0 {
        let shifted = d + o * abs(f)
        let r =
          isStops
          ? UberSDF.rampStops(distance: shifted, fade: f, ts: stopTs, ys: stopYs)
          : UberSDF.ramp(distance: shifted, fade: f)
        a = min(UberSDF.ramp(distance: d, fade: 0.0), r)
      } else if isStops {
        a = UberSDF.rampStops(distance: d, fade: f, ts: stopTs, ys: stopYs)
      } else {
        a = UberSDF.ramp(distance: d, fade: f)
      }
      coverage *= a
      if coverage <= 0.0 {
        return 0.0
      }
    }
    if let r = radii {
      let half = SIMD2((rect.z - rect.x) * 0.5, (rect.w - rect.y) * 0.5)
      let local = SIMD2(point.x - rect.x - half.x, point.y - rect.y - half.y)
      coverage *= UberSDF.clamp01(0.5 - UberSDF.sdRounded(point: local, half: half, radii: r))
    }
    return coverage
  }
}

extension UberSDF {
  public static func ramp(distance d: Float, fade: Float) -> Float {
    guard d.isFinite && fade.isFinite else { return 0.0 }
    if fade == 0.0 {
      return clamp01(d + 0.5)
    }
    let x = clamp01(d / abs(fade))
    return fade < 0.0 ? x : (x * x * (3.0 - 2.0 * x))
  }

  public static func rampStops(
    distance d: Float,
    fade: Float,
    ts: SIMD4<Float>,
    ys: SIMD4<Float>
  ) -> Float {
    guard d.isFinite && fade.isFinite else { return 0.0 }
    if fade == 0.0 {
      return clamp01(d + 0.5)
    }
    let w = abs(fade)
    if d >= w { return 1.0 }
    if d <= 0.0 { return 0.0 }
    let x = d / w
    var px: Float = 0.0
    var py: Float = 0.0
    for k in 0..<4 {
      let nx = ts[k]
      let ny = ys[k]
      if x <= nx {
        let span = nx - px
        return span > 1e-6 ? (py + (ny - py) * ((x - px) / span)) : ny
      }
      px = nx
      py = ny
    }
    return 1.0
  }

  /// IEEE-754 binary16 decode matching `unpack_f16` in `clip.wgsl`.
  public static func unpackFloat16(_ bits: UInt32) -> Float {
    let h = bits & 0xFFFF
    let sign = (h & 0x8000) << 16
    let exp = (h >> 10) & 0x1F
    let mant = h & 0x03FF
    if exp == 0 {
      let sub = Float(mant) * (1.0 / 16_777_216.0)
      return Float(bitPattern: sign | sub.bitPattern)
    }
    if exp == 31 {
      return Float(bitPattern: sign | 0x7F80_0000 | (mant << 13) | (mant != 0 ? 0x0040_0000 : 0))
    }
    return Float(bitPattern: sign | ((exp + 112) << 23) | (mant << 13))
  }

  public static func unpackFloat16x2(_ packed: UInt32) -> SIMD2<Float> {
    SIMD2(unpackFloat16(packed & 0xFFFF), unpackFloat16(packed >> 16))
  }

  public static func packFloat16(_ value: Float) -> UInt16 {
    guard value.isFinite else { return 0 }
    let clamped = min(max(value, -65_504.0), 65_504.0)
    let bits = clamped.bitPattern
    let sign = UInt16((bits >> 16) & 0x8000)
    let exp = Int((bits >> 23) & 0xFF) - 127
    let mant = bits & 0x007F_FFFF
    if exp < -24 {
      return sign
    }
    if exp < -14 {
      let sub = (mant | 0x0080_0000) >> (-exp - 1)
      return sign | UInt16(sub)
    }
    return sign | ((UInt16(exp + 15) << 10) + UInt16((mant + 0x0000_1000) >> 13))
  }

  /// Packs `[left, top, right, bottom]` soft-edge fade widths and clip origins into `fade`.
  public static func packFade(
    widths: SIMD4<Float>,
    origins: SIMD4<Float>,
    clip: SIMD4<Float>,
    clipRadii: SIMD4<Float> = .zero
  ) -> SIMD4<UInt32> {
    let h0 = UInt32(packFloat16(widths.x))
    let h1 = UInt32(packFloat16(widths.y))
    let h2 = UInt32(packFloat16(widths.z))
    let h3 = UInt32(packFloat16(widths.w))
    var offsets: UInt32 = 0
    for edge in 0..<4 {
      let distance = edge < 2 ? (clip[edge] - origins[edge]) : (origins[edge] - clip[edge])
      let w = widths[edge].isFinite ? abs(widths[edge]) : 0.0
      let offset = (w > 0.0 && distance.isFinite) ? clamp01(distance / w) : 0.0
      let byte = UInt32(clampedInt(offset * 127.0 + 0.5, min: 0, max: 127))
      offsets |= byte << (UInt32(edge) * 8)
    }
    return SIMD4(
      h0 | (h1 << 16), h2 | (h3 << 16), offsets, packClipRadii(clip: clip, radii: clipRadii))
  }

  /// Packs per-corner signed clip radii `[tl, tr, br, bl]` into `fade.w` (`pack_clip_radii`).
  public static func packClipRadii(clip: SIMD4<Float>, radii: SIMD4<Float>) -> UInt32 {
    guard clip.x.isFinite && clip.y.isFinite && clip.z.isFinite && clip.w.isFinite,
      clip.z > clip.x && clip.w > clip.y
    else {
      return 0
    }
    let mixedTag: UInt32 = 0x6000_0000
    let uniformMax = Float(bitPattern: mixedTag - 1)
    let half = max(min(clip.z - clip.x, clip.w - clip.y) * 0.5, 0.0)
    var clamped = SIMD4<Float>.zero
    for idx in 0..<4 {
      let raw = radii[idx].isFinite ? radii[idx] : 0.0
      let r = min(min(abs(raw), half), uniformMax)
      clamped[idx] = (raw < 0.0 && r > 0.0) ? -r : r
    }
    if clamped.x == clamped.y && clamped.y == clamped.z && clamped.z == clamped.w {
      return clamped.x == 0.0 ? 0 : clamped.x.bitPattern
    }
    let continuous = clamped.x < 0.0 || clamped.y < 0.0 || clamped.z < 0.0 || clamped.w < 0.0
    let maxR = max(max(abs(clamped.x), abs(clamped.y)), max(abs(clamped.z), abs(clamped.w)))
    let coarse = maxR > 63.5
    let invStep: Float = coarse ? 0.5 : 2.0
    var bits = mixedTag | (continuous ? 0x8000_0000 : 0) | (coarse ? 0x1000_0000 : 0)
    for idx in 0..<4 {
      let q = UInt32(clampedInt((abs(clamped[idx]) * invStep).rounded(), min: 0, max: 127))
      bits |= q << (UInt32(idx) * 7)
    }
    return bits
  }

  /// Unpacks `fade.w` into four signed clip corner radii (`unpack_clip_radii` in `clip.wgsl`).
  public static func unpackClipRadii(_ word: UInt32) -> SIMD4<Float> {
    if word == 0 { return .zero }
    if (word & 0x6000_0000) != 0x6000_0000 {
      return SIMD4(repeating: Float(bitPattern: word))
    }
    let step: Float = (word & 0x1000_0000) != 0 ? 2.0 : 0.5
    let sign: Float = (word & 0x8000_0000) != 0 ? -1.0 : 1.0
    let scale = step * sign
    let q0 = word & 0x7F
    let q1 = (word >> 7) & 0x7F
    let q2 = (word >> 14) & 0x7F
    let q3 = (word >> 21) & 0x7F
    return SIMD4(
      q0 == 0 ? 0.0 : Float(q0) * scale,
      q1 == 0 ? 0.0 : Float(q1) * scale,
      q2 == 0 ? 0.0 : Float(q2) * scale,
      q3 == 0 ? 0.0 : Float(q3) * scale
    )
  }
}
