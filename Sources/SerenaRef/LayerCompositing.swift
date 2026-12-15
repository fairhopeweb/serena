internal import SerenaRender

extension GPUInstance {
  func adjustedLayerColor(_ color: SIMD4<Float>) -> SIMD4<Float> {
    guard fill.x != 0 else { return color }
    var result = color
    for i in 0..<3 { result[i] = min(max(color[i] + fill.x * color.w, 0), color.w) }
    return result
  }
}

extension LinearFramebuffer {
  mutating func composite(x: Int, y: Int, source: SIMD4<Float>, mode: LayerBlendMode) {
    switch mode {
    case .normal: blendOver(x: x, y: y, source: source)
    case .plusLighter:
      let sum = source + pixel(x: x, y: y)
      setPixel(x: x, y: y, sum.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 1)))
    case .destinationIn: blendDstIn(x: x, y: y, alpha: source.w)
    case .destinationOut: blendDstIn(x: x, y: y, alpha: 1 - source.w)
    }
  }
}

extension RGBA8Framebuffer {
  mutating func composite(
    x: Int, y: Int, source: SIMD4<Float>, mode: LayerBlendMode, srgb: Bool
  ) {
    switch mode {
    case .normal: blendOver(x: x, y: y, source: source, srgbTarget: srgb)
    case .plusLighter:
      let sum = source + linearPixel(x: x, y: y, srgbDecode: srgb)
      setPixel(x: x, y: y, srgb ? Self.encodeSRGB(sum) : Self.quantizeRaw(sum))
    case .destinationIn: blendDstIn(x: x, y: y, alpha: source.w, srgbTarget: srgb)
    case .destinationOut: blendDstIn(x: x, y: y, alpha: 1 - source.w, srgbTarget: srgb)
    }
  }
}

extension LinearFramebuffer {
  /// Box-prefilter alpha into the same lattice as the hardware area pass. The last
  /// partial cell is zero-padded so the sample centers do not move for odd sizes.
  mutating func applyShadow(_ shadow: LayerShadow) {
    let step = shadow.stride
    var mask = LinearFramebuffer(
      width: (width + step - 1) / step, height: (height + step - 1) / step)
    for y in 0..<mask.height {
      for x in 0..<mask.width {
        var sum: Float = 0
        for j in (y * step)..<min(height, (y + 1) * step) {
          for i in (x * step)..<min(width, (x + 1) * step) {
            sum += pixel(x: i, y: j).w
          }
        }
        mask.setPixel(x: x, y: y, SIMD4(repeating: sum / Float(step * step)))
      }
    }
    let blurred = mask.gaussianBlur(sigma: shadow.sigma / Float(step))
    let map = shadow.mapping
    for y in 0..<height {
      for x in 0..<width {
        let src = pixel(x: x, y: y)
        let alpha = blurred.sampleBilinearPixel(
          x: (Float(x) + 0.5) * map.x + map.z - 0.5,
          y: (Float(y) + 0.5) * map.y + map.w - 0.5, clampToEdge: false
        ).w
        setPixel(x: x, y: y, src + shadow.color * (alpha * (1 - src.w)))
      }
    }
  }
}
