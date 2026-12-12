internal import SerenaRender

extension PackageIconSynthesizer {
  internal static func fittedSubrectDimensions(
    srcWidth: Int,
    srcHeight: Int,
    targetSize: Int
  ) -> (width: Int, height: Int) {
    if srcWidth >= srcHeight {
      let scaledH = max(
        Int((Double(srcHeight) * Double(targetSize) / Double(srcWidth)).rounded()),
        1
      )
      return (targetSize, min(scaledH, targetSize))
    }
    let scaledW = max(
      Int((Double(srcWidth) * Double(targetSize) / Double(srcHeight)).rounded()),
      1
    )
    return (min(scaledW, targetSize), targetSize)
  }

  internal static func resampleHorizontal(
    _ src: [SIMD4<Float>],
    srcWidth: Int,
    height: Int,
    dstWidth: Int
  ) -> [SIMD4<Float>] {
    if srcWidth == dstWidth {
      return src
    }
    var dst = [SIMD4<Float>](repeating: .zero, count: dstWidth * height)
    let scale = Float(srcWidth) / Float(dstWidth)
    if srcWidth > dstWidth {
      for y in 0..<height {
        let srcRow = y * srcWidth
        let dstRow = y * dstWidth
        for dx in 0..<dstWidth {
          let x0 = Float(dx) * scale
          let x1 = Float(dx + 1) * scale
          let sxStart = max(Int(x0.rounded(.down)), 0)
          let sxEnd = min(Int(x1.rounded(.up)), srcWidth)
          var accum = SIMD4<Float>.zero
          var weightSum: Float = 0.0
          for sx in sxStart..<sxEnd {
            let wx = min(Float(sx + 1), x1) - max(Float(sx), x0)
            guard wx > 0 else { continue }
            accum += src[srcRow + sx] * wx
            weightSum += wx
          }
          dst[dstRow + dx] = weightSum > 1e-6 ? (accum / weightSum) : .zero
        }
      }
      return dst
    }
    let maxCoord = Float(srcWidth - 1)
    for y in 0..<height {
      let srcRow = y * srcWidth
      let dstRow = y * dstWidth
      for dx in 0..<dstWidth {
        let fx = min(max((Float(dx) + 0.5) * scale - 0.5, 0.0), maxCoord)
        let x0 = Int(fx.rounded(.down))
        let x1 = min(x0 + 1, srcWidth - 1)
        let tx = fx - Float(x0)
        dst[dstRow + dx] = src[srcRow + x0] * (1.0 - tx) + src[srcRow + x1] * tx
      }
    }
    return dst
  }

  internal static func resampleVertical(
    _ src: [SIMD4<Float>],
    width: Int,
    srcHeight: Int,
    dstHeight: Int
  ) -> [SIMD4<Float>] {
    if srcHeight == dstHeight {
      return src
    }
    var dst = [SIMD4<Float>](repeating: .zero, count: width * dstHeight)
    let scale = Float(srcHeight) / Float(dstHeight)
    if srcHeight > dstHeight {
      for dy in 0..<dstHeight {
        let y0 = Float(dy) * scale
        let y1 = Float(dy + 1) * scale
        let syStart = max(Int(y0.rounded(.down)), 0)
        let syEnd = min(Int(y1.rounded(.up)), srcHeight)
        let dstRow = dy * width
        for x in 0..<width {
          var accum = SIMD4<Float>.zero
          var weightSum: Float = 0.0
          for sy in syStart..<syEnd {
            let wy = min(Float(sy + 1), y1) - max(Float(sy), y0)
            guard wy > 0 else { continue }
            accum += src[sy * width + x] * wy
            weightSum += wy
          }
          dst[dstRow + x] = weightSum > 1e-6 ? (accum / weightSum) : .zero
        }
      }
      return dst
    }
    let maxCoord = Float(srcHeight - 1)
    for dy in 0..<dstHeight {
      let fy = min(max((Float(dy) + 0.5) * scale - 0.5, 0.0), maxCoord)
      let y0 = Int(fy.rounded(.down))
      let y1 = min(y0 + 1, srcHeight - 1)
      let ty = fy - Float(y0)
      let row0 = y0 * width
      let row1 = y1 * width
      let dstRow = dy * width
      for x in 0..<width {
        dst[dstRow + x] = src[row0 + x] * (1.0 - ty) + src[row1 + x] * ty
      }
    }
    return dst
  }

  internal static func blitFittedIntoSquare(
    _ linear: [SIMD4<Float>],
    dstW: Int,
    dstH: Int,
    squareSize: Int
  ) -> RGBA8Framebuffer {
    var out = [UInt8](repeating: 0, count: squareSize * squareSize * 4)
    let offsetX = (squareSize - dstW) / 2
    let offsetY = (squareSize - dstH) / 2
    for y in 0..<dstH {
      let srcRow = y * dstW
      let dstRow = (y + offsetY) * squareSize + offsetX
      for x in 0..<dstW {
        var c = linear[srcRow + x]
        if c.w > 1e-6 {
          let invA = 1.0 / c.w
          c = SIMD4(c.x * invA, c.y * invA, c.z * invA, c.w)
        } else {
          c = .zero
        }
        let px = RGBA8Framebuffer.encodeSRGB(c)
        let o = (dstRow + x) * 4
        out[o] = px.r
        out[o + 1] = px.g
        out[o + 2] = px.b
        out[o + 3] = px.a
      }
    }
    return RGBA8Framebuffer(width: squareSize, height: squareSize, bytes: out)
  }

  internal static func shadeDefaultIconPixel(
    nx: Float,
    ny: Float,
    aaWidth: Float
  ) -> RGBA8Pixel {
    let halfExtent: Float = 0.84
    let cornerRadius: Float = 0.36
    let qx = abs(nx) - (halfExtent - cornerRadius)
    let qy = abs(ny) - (halfExtent - cornerRadius)
    let outsideDist = (max(qx, 0) * max(qx, 0) + max(qy, 0) * max(qy, 0)).squareRoot()
    let insideDist = min(max(qx, qy), 0)
    let tileSDF = outsideDist + insideDist - cornerRadius
    let tileAlpha = Self.clamp01(0.5 - tileSDF / aaWidth)
    if tileAlpha <= 0.001 {
      return .clear
    }

    let gradT = Self.clamp01(0.5 * (nx * 0.55 + ny * 0.85) + 0.5)
    var r = 0.09 + 0.17 * (1.0 - gradT) + 0.04 * gradT
    var g = 0.11 + 0.10 * (1.0 - gradT) + 0.25 * gradT
    var b = 0.26 + 0.32 * (1.0 - gradT) + 0.30 * gradT

    let radialDist = (nx * nx + ny * ny).squareRoot()
    let glow = max(1.0 - radialDist * 1.15, 0.0)
    let glowSq = glow * glow
    r += 0.14 * glowSq
    g += 0.22 * glowSq
    b += 0.30 * glowSq

    let borderMask = Self.clamp01(1.0 - abs(tileSDF + 0.025) / (0.022 + aaWidth)) * 0.28
    r += borderMask * 0.65
    g += borderMask * 0.80
    b += borderMask * 1.00

    let ax = abs(nx)
    let ay = abs(ny)
    let starDist = (ax.squareRoot() + ay.squareRoot()) - 0.74
    let starMask = Self.clamp01(0.5 - starDist / (aaWidth * 1.6))
    let coreDist = (ax + ay) - 0.22
    let coreMask = Self.clamp01(0.5 - coreDist / (aaWidth * 1.4))

    r = r * (1.0 - starMask) + (0.94 + 0.06 * coreMask) * starMask
    g = g * (1.0 - starMask) + (0.97 + 0.03 * coreMask) * starMask
    b = b * (1.0 - starMask) + 1.00 * starMask

    return RGBA8Pixel(
      r: UInt8(Self.clamp01(r) * 255.0 + 0.5),
      g: UInt8(Self.clamp01(g) * 255.0 + 0.5),
      b: UInt8(Self.clamp01(b) * 255.0 + 0.5),
      a: UInt8(tileAlpha * 255.0 + 0.5)
    )
  }

  internal static func decodePremultipliedLinear(_ fb: RGBA8Framebuffer) -> [SIMD4<Float>] {
    let count = fb.width * fb.height
    var linear = [SIMD4<Float>](repeating: .zero, count: count)
    for i in 0..<count {
      let o = i * 4
      let px = RGBA8Pixel(
        r: fb.bytes[o],
        g: fb.bytes[o + 1],
        b: fb.bytes[o + 2],
        a: fb.bytes[o + 3]
      )
      let c = RGBA8Framebuffer.decodeSRGB(px)
      linear[i] = SIMD4(c.x * c.w, c.y * c.w, c.z * c.w, c.w)
    }
    return linear
  }

  internal static func downsampleByHalf(_ source: RGBA8Framebuffer) -> RGBA8Framebuffer {
    let dstSize = max(source.width >> 1, 1)
    let srcLinear = Self.decodePremultipliedLinear(source)
    var dstLinear = [SIMD4<Float>](repeating: .zero, count: dstSize * dstSize)
    let srcSize = source.width
    for y in 0..<dstSize {
      let sy = y << 1
      let row0 = sy * srcSize
      let row1 = (sy + 1) * srcSize
      let dstRow = y * dstSize
      for x in 0..<dstSize {
        let sx = x << 1
        let sum =
          srcLinear[row0 + sx]
          + srcLinear[row0 + sx + 1]
          + srcLinear[row1 + sx]
          + srcLinear[row1 + sx + 1]
        dstLinear[dstRow + x] = sum * 0.25
      }
    }
    return Self.blitFittedIntoSquare(dstLinear, dstW: dstSize, dstH: dstSize, squareSize: dstSize)
  }

  private static func clamp01(_ value: Float) -> Float {
    min(max(value, 0.0), 1.0)
  }
}
