extension GPUInstance {
  /// IEEE-754 binary16 decode matching `unpack_f16` in `clip.wgsl`.
  package static func unpackFloat16(_ bits: UInt32) -> Float {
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

  package static func unpackFloat16x2(_ packed: UInt32) -> SIMD2<Float> {
    SIMD2(unpackFloat16(packed & 0xFFFF), unpackFloat16(packed >> 16))
  }

  package static func packFloat16(_ value: Float) -> UInt16 {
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
  package static func packFade(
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
      let rawOffset = (w > 0.0 && distance.isFinite) ? (distance / w) : 0.0
      let offset = rawOffset.isFinite ? min(max(rawOffset, 0.0), 1.0) : 0.0
      let byte = UInt32(clampedInt(offset * 127.0 + 0.5, min: 0, max: 127))
      offsets |= byte << (UInt32(edge) * 8)
    }
    return SIMD4(
      h0 | (h1 << 16), h2 | (h3 << 16), offsets, packClipRadii(clip: clip, radii: clipRadii)
    )
  }

  /// Packs per-corner signed clip radii `[tl, tr, br, bl]` into `fade.w` (`pack_clip_radii`).
  package static func packClipRadii(clip: SIMD4<Float>, radii: SIMD4<Float>) -> UInt32 {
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
  package static func unpackClipRadii(_ word: UInt32) -> SIMD4<Float> {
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
