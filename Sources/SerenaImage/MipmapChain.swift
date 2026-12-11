public import SerenaRender

/// Full linear-light premultiplied mipmap pyramid from `width × height` down to `1 × 1`.
///
/// Downsampling operates strictly in premultiplied IEC 61966-2-1 linear light with exact
/// energy-conserving polyphase box weights for odd dimensions so scaled images never darken,
/// fringe, or shimmer.
public struct MipmapChain: Sendable, Equatable {
  public let levels: [RGBA8Framebuffer]
  public let baseWidth: Int
  public let baseHeight: Int

  public var levelCount: Int { levels.count }

  public var totalByteCount: Int {
    var total = 0
    for level in levels {
      total += level.bytes.count
    }
    return total
  }

  /// Generates all mipmap levels from `source` down to `1 × 1`.
  ///
  /// Set `premultiplied` to `true` when `source` RGB channels are already premultiplied by alpha
  /// in linear space; default `false` treats `source` as straight sRGB RGBA8 (PNG/JPEG/WebP).
  public init(source: RGBA8Framebuffer, premultiplied: Bool = false) {
    self.baseWidth = source.width
    self.baseHeight = source.height
    guard source.width > 0 && source.height > 0 else {
      self.levels = [source]
      return
    }
    var chain: [RGBA8Framebuffer] = [source]
    var currentLinear = Self.decodePremultipliedLinear(source, alreadyPremultiplied: premultiplied)
    var currentW = source.width
    var currentH = source.height
    while currentW > 1 || currentH > 1 {
      let nextW = max(currentW >> 1, 1)
      let nextH = max(currentH >> 1, 1)
      let downsampled = Self.downsampleLinear(
        currentLinear,
        srcWidth: currentW,
        srcHeight: currentH,
        dstWidth: nextW,
        dstHeight: nextH
      )
      chain.append(
        Self.encodeSRGB(
          downsampled,
          width: nextW,
          height: nextH,
          keepPremultiplied: premultiplied
        )
      )
      currentLinear = downsampled
      currentW = nextW
      currentH = nextH
    }
    self.levels = chain
  }

  /// Selects the mip level index best suited for rendering at `displaySize` without upscaling.
  public func levelIndex(forDisplaySize displaySize: (width: Int, height: Int)) -> Int {
    guard levels.count > 1 else { return 0 }
    if displaySize.width <= 0 || displaySize.height <= 0 {
      return levels.count - 1
    }
    var chosen = 0
    for idx in 1..<levels.count {
      let candidate = levels[idx]
      if candidate.width >= displaySize.width && candidate.height >= displaySize.height {
        chosen = idx
      } else {
        break
      }
    }
    return chosen
  }

  /// Returns the optimal mip level framebuffer for rendering at `displaySize`.
  public func level(forDisplaySize displaySize: (width: Int, height: Int)) -> RGBA8Framebuffer {
    levels[levelIndex(forDisplaySize: displaySize)]
  }

  private static func decodePremultipliedLinear(
    _ fb: RGBA8Framebuffer,
    alreadyPremultiplied: Bool
  ) -> [SIMD4<Float>] {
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
      let decoded = RGBA8Framebuffer.decodeSRGB(px)
      if alreadyPremultiplied {
        linear[i] = decoded
      } else {
        let a = decoded.w
        linear[i] = SIMD4(decoded.x * a, decoded.y * a, decoded.z * a, a)
      }
    }
    return linear
  }

  private static func encodeSRGB(
    _ linear: [SIMD4<Float>],
    width: Int,
    height: Int,
    keepPremultiplied: Bool
  ) -> RGBA8Framebuffer {
    var out = [UInt8](repeating: 0, count: width * height * 4)
    for i in 0..<linear.count {
      var c = linear[i]
      if !keepPremultiplied {
        if c.w > 1e-6 {
          let invA = 1.0 / c.w
          c = SIMD4(c.x * invA, c.y * invA, c.z * invA, c.w)
        } else {
          c = .zero
        }
      }
      let px = RGBA8Framebuffer.encodeSRGB(c)
      let o = i * 4
      out[o] = px.r
      out[o + 1] = px.g
      out[o + 2] = px.b
      out[o + 3] = px.a
    }
    return RGBA8Framebuffer(width: width, height: height, bytes: out)
  }

  private static func downsampleLinear(
    _ src: [SIMD4<Float>],
    srcWidth: Int,
    srcHeight: Int,
    dstWidth: Int,
    dstHeight: Int
  ) -> [SIMD4<Float>] {
    // Separable horizontal then vertical polyphase box filter (exact energy conservation).
    var horiz = [SIMD4<Float>](repeating: .zero, count: dstWidth * srcHeight)
    downsampleHorizontal(
      src,
      srcWidth: srcWidth,
      height: srcHeight,
      dstWidth: dstWidth,
      into: &horiz
    )
    var result = [SIMD4<Float>](repeating: .zero, count: dstWidth * dstHeight)
    downsampleVertical(
      horiz,
      width: dstWidth,
      srcHeight: srcHeight,
      dstHeight: dstHeight,
      into: &result
    )
    return result
  }

  private static func downsampleHorizontal(
    _ src: [SIMD4<Float>],
    srcWidth: Int,
    height: Int,
    dstWidth: Int,
    into dst: inout [SIMD4<Float>]
  ) {
    if srcWidth == dstWidth {
      dst = src
      return
    }
    let odd = (srcWidth & 1) == 1
    let invSrc = 1.0 / Float(srcWidth)
    for y in 0..<height {
      let srcRow = y * srcWidth
      let dstRow = y * dstWidth
      if !odd {
        for x in 0..<dstWidth {
          let sx = x << 1
          dst[dstRow + x] = (src[srcRow + sx] + src[srcRow + sx + 1]) * 0.5
        }
      } else {
        let wMid = Float(dstWidth) * invSrc
        for x in 0..<dstWidth {
          let sx = x << 1
          let w0 = Float(dstWidth - x) * invSrc
          let w2 = Float(x + 1) * invSrc
          dst[dstRow + x] =
            src[srcRow + sx] * w0
            + src[srcRow + sx + 1] * wMid
            + src[srcRow + sx + 2] * w2
        }
      }
    }
  }

  private static func downsampleVertical(
    _ src: [SIMD4<Float>],
    width: Int,
    srcHeight: Int,
    dstHeight: Int,
    into dst: inout [SIMD4<Float>]
  ) {
    if srcHeight == dstHeight {
      dst = src
      return
    }
    let odd = (srcHeight & 1) == 1
    let invSrc = 1.0 / Float(srcHeight)
    for y in 0..<dstHeight {
      let sy = y << 1
      let dstRow = y * width
      let row0 = sy * width
      let row1 = (sy + 1) * width
      if !odd {
        for x in 0..<width {
          dst[dstRow + x] = (src[row0 + x] + src[row1 + x]) * 0.5
        }
      } else {
        let row2 = (sy + 2) * width
        let w0 = Float(dstHeight - y) * invSrc
        let wMid = Float(dstHeight) * invSrc
        let w2 = Float(y + 1) * invSrc
        for x in 0..<width {
          dst[dstRow + x] =
            src[row0 + x] * w0
            + src[row1 + x] * wMid
            + src[row2 + x] * w2
        }
      }
    }
  }
}
