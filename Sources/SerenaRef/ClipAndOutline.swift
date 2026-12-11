internal import SerenaRender

/// Decoded soft-edge rectangular and rounded/continuous clip mask (`clip.wgsl`).
package struct ClipEvaluator: Sendable, Equatable {
  package let rect: SIMD4<Float>
  package let fadeWidths: SIMD4<Float>
  package let offsets: SIMD4<Float>
  package let stopFlags: SIMD4<UInt32>
  package let stopTs: SIMD4<Float>
  package let stopYs: SIMD4<Float>
  package let radii: SIMD4<Float>?

  package init(clip: SIMD4<Float>, fade: SIMD4<UInt32>, fadeStops: SIMD2<Float> = .zero) {
    self.rect = clip
    if (fade.x | fade.y) != 0 {
      let xy = GPUInstance.unpackFloat16x2(fade.x)
      let zw = GPUInstance.unpackFloat16x2(fade.y)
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
    self.radii = fade.w == 0 ? nil : GPUInstance.unpackClipRadii(fade.w)
  }

  /// Returns clip coverage in `[0, 1]` at device-pixel center `point` (`clip_alpha_stops`).
  package func alpha(at point: SIMD2<Float>) -> Float {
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
  package static func ramp(distance d: Float, fade: Float) -> Float {
    guard d.isFinite && fade.isFinite else { return 0.0 }
    if fade == 0.0 {
      return clamp01(d + 0.5)
    }
    let x = clamp01(d / abs(fade))
    return fade < 0.0 ? x : (x * x * (3.0 - 2.0 * x))
  }

  package static func rampStops(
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

  package static func unpackFloat16(_ bits: UInt32) -> Float {
    GPUInstance.unpackFloat16(bits)
  }

  package static func unpackFloat16x2(_ packed: UInt32) -> SIMD2<Float> {
    GPUInstance.unpackFloat16x2(packed)
  }

  package static func packFloat16(_ value: Float) -> UInt16 {
    GPUInstance.packFloat16(value)
  }

  package static func packFade(
    widths: SIMD4<Float>,
    origins: SIMD4<Float>,
    clip: SIMD4<Float>,
    clipRadii: SIMD4<Float> = .zero
  ) -> SIMD4<UInt32> {
    GPUInstance.packFade(widths: widths, origins: origins, clip: clip, clipRadii: clipRadii)
  }

  package static func packClipRadii(clip: SIMD4<Float>, radii: SIMD4<Float>) -> UInt32 {
    GPUInstance.packClipRadii(clip: clip, radii: radii)
  }

  package static func unpackClipRadii(_ word: UInt32) -> SIMD4<Float> {
    GPUInstance.unpackClipRadii(word)
  }
}
