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

extension LinearFramebuffer {
  /// Standard deviations of each dual-filter pyramid level, matching Rune's `backdrop_blur.rs`.
  public static let dualFilterSigmas: [Float] = [1.58, 4.53, 9.62, 19.51, 39.15, 78.36, 156.2]

  /// Separable 1D Gaussian blur (`LayerBlur`) with transparent zero-extension at boundaries.
  public func gaussianBlur(sigma: Float, saturateSource: Bool = false) -> Self {
    guard width > 0 && height > 0 && sigma.isFinite && sigma > 0.05 else { return self }
    let radius = UberSDF.clampedInt((sigma * 3.0).rounded(.up), min: 1, max: 512)
    let weights = Self.gaussianKernel(radius: radius, sigma: sigma)

    var horizontal = Self(width: width, height: height)
    for y in 0..<height {
      for x in 0..<width {
        var acc = zeroExtendedPixel(x: x, y: y, saturateUnit: saturateSource) * weights[0]
        for k in 1...radius {
          let left = zeroExtendedPixel(x: x - k, y: y, saturateUnit: saturateSource)
          let right = zeroExtendedPixel(x: x + k, y: y, saturateUnit: saturateSource)
          acc += (left + right) * weights[k]
        }
        horizontal.setPixel(x: x, y: y, acc)
      }
    }

    var output = Self(width: width, height: height)
    for y in 0..<height {
      for x in 0..<width {
        var acc = horizontal.zeroExtendedPixel(x: x, y: y) * weights[0]
        for k in 1...radius {
          let up = horizontal.zeroExtendedPixel(x: x, y: y - k)
          let down = horizontal.zeroExtendedPixel(x: x, y: y + k)
          acc += (up + down) * weights[k]
        }
        output.setPixel(x: x, y: y, acc)
      }
    }
    return output
  }

  /// Fast separable multi-pass box blur with edge clamping.
  public func boxBlur(radius: Int, passes: Int = 3) -> Self {
    guard width > 0 && height > 0 && radius > 0 && passes > 0 else { return self }
    var current = self
    let invKernel = 1.0 / Float(radius * 2 + 1)
    for _ in 0..<passes {
      var temp = Self(width: width, height: height)
      for y in 0..<height {
        var sum = SIMD4<Float>.zero
        for dx in -radius...radius {
          sum += current.clampedPixel(x: dx, y: y)
        }
        for x in 0..<width {
          temp.setPixel(x: x, y: y, sum * invKernel)
          sum += current.clampedPixel(x: x + radius + 1, y: y)
          sum -= current.clampedPixel(x: x - radius, y: y)
        }
      }
      var next = Self(width: width, height: height)
      for x in 0..<width {
        var sum = SIMD4<Float>.zero
        for dy in -radius...radius {
          sum += temp.clampedPixel(x: x, y: dy)
        }
        for y in 0..<height {
          next.setPixel(x: x, y: y, sum * invKernel)
          sum += temp.clampedPixel(x: x, y: y + radius + 1)
          sum -= temp.clampedPixel(x: x, y: y - radius)
        }
      }
      current = next
    }
    return current
  }

  /// Dual-filter pyramid blur returning the half-resolution coarse pyramid output matching GPU
  /// `runDualFilterPyramid` before final bilinear composite sampling.
  public func dualFilterBlurCoarse(sigma: Float) -> Self {
    guard width > 0 && height > 0 && sigma.isFinite && sigma > 0.05 else { return self }
    let sigmas = Self.dualFilterSigmas
    let topMax = sigmas.count - 1
    let clampedSigma = min(max(sigma, sigmas[0]), sigmas[topMax])
    var targetLevel = topMax
    for level in 1...topMax {
      if clampedSigma <= sigmas[level] {
        targetLevel = level
        break
      }
    }
    let sigmaLo = sigmas[targetLevel - 1]
    let sigmaHi = sigmas[targetLevel]
    let denom = max(sigmaHi * sigmaHi - sigmaLo * sigmaLo, 1e-6)
    let share = min(max((clampedSigma * clampedSigma - sigmaLo * sigmaLo) / denom, 0.0), 1.0)

    var downChain: [Self] = []
    downChain.reserveCapacity(targetLevel + 1)
    for level in 0...targetLevel {
      let src = level == 0 ? self : downChain[level - 1]
      downChain.append(
        Self.downsample13Tap(
          src: src, dstWidth: max(src.width / 2, 1), dstHeight: max(src.height / 2, 1))
      )
    }

    var coarse = downChain[targetLevel]
    for level in stride(from: targetLevel - 1, through: 0, by: -1) {
      let weight: Float = (level + 1 == targetLevel) ? share : 1.0
      coarse = Self.upsample9TapTent(coarse: coarse, fine: downChain[level], weight: weight)
    }
    return coarse
  }

  /// Dual-filter pyramid blur matching Rune's `backdrop_blur.wgsl` (13-tap Jimenez downsample
  /// chain + 9-tap tent upsample chain with variance-linear level crossfade).
  public func dualFilterBlur(sigma: Float) -> Self {
    guard width > 0 && height > 0 && sigma.isFinite && sigma > 0.05 else { return self }
    let coarse = dualFilterBlurCoarse(sigma: sigma)
    var output = Self(width: width, height: height)
    let invW = 1.0 / Float(width)
    let invH = 1.0 / Float(height)
    for y in 0..<height {
      let v = (Float(y) + 0.5) * invH
      for x in 0..<width {
        output.setPixel(x: x, y: y, coarse.sampleBilinearUV(u: (Float(x) + 0.5) * invW, v: v))
      }
    }
    return output
  }

  private static func gaussianKernel(radius: Int, sigma: Float) -> [Float] {
    var weights = [Float](repeating: 0, count: radius + 1)
    let invTwoSigmaSq = 1.0 / (2.0 * sigma * sigma)
    var sum: Float = 1.0
    weights[0] = 1.0
    for k in 1...radius {
      let fk = Float(k)
      let w = expf(-(fk * fk) * invTwoSigmaSq)
      weights[k] = w
      sum += 2.0 * w
    }
    let invSum = 1.0 / sum
    for k in 0...radius {
      weights[k] *= invSum
    }
    return weights
  }

  private static func downsample13Tap(src: Self, dstWidth: Int, dstHeight: Int) -> Self {
    var out = Self(width: dstWidth, height: dstHeight)
    let tx = 1.0 / Float(max(src.width, 1))
    let ty = 1.0 / Float(max(src.height, 1))
    let invW = 1.0 / Float(dstWidth)
    let invH = 1.0 / Float(dstHeight)

    for y in 0..<dstHeight {
      let v = (Float(y) + 0.5) * invH
      for x in 0..<dstWidth {
        let u = (Float(x) + 0.5) * invW
        func s(_ dx: Float, _ dy: Float) -> SIMD4<Float> {
          src.sampleBilinearUV(u: u + dx * tx, v: v + dy * ty)
        }
        let a = s(-2, -2)
        let b = s(0, -2)
        let c = s(2, -2)
        let d = s(-1, -1)
        let e = s(1, -1)
        let f = s(-2, 0)
        let g = s(0, 0)
        let h = s(2, 0)
        let i = s(-1, 1)
        let j = s(1, 1)
        let k = s(-2, 2)
        let l = s(0, 2)
        let m = s(2, 2)

        let inner = (d + e + i + j) * 0.125
        let q0 = (a + b + g + f) * 0.03125
        let q1 = (b + c + h + g) * 0.03125
        let q2 = (f + g + l + k) * 0.03125
        let q3 = (g + h + m + l) * 0.03125
        out.setPixel(x: x, y: y, inner + q0 + q1 + q2 + q3)
      }
    }
    return out
  }

  private static func upsample9TapTent(coarse: Self, fine: Self, weight: Float) -> Self {
    var out = Self(width: fine.width, height: fine.height)
    let tx = 1.0 / Float(max(coarse.width, 1))
    let ty = 1.0 / Float(max(coarse.height, 1))
    let invW = 1.0 / Float(fine.width)
    let invH = 1.0 / Float(fine.height)

    for y in 0..<fine.height {
      let v = (Float(y) + 0.5) * invH
      for x in 0..<fine.width {
        let u = (Float(x) + 0.5) * invW
        func s(_ dx: Float, _ dy: Float) -> SIMD4<Float> {
          coarse.sampleBilinearUV(u: u + dx * tx, v: v + dy * ty)
        }
        let center = s(0, 0) * 4.0
        let axial = (s(1, 0) + s(-1, 0) + s(0, 1) + s(0, -1)) * 2.0
        let diag = s(1, 1) + s(-1, -1) + s(1, -1) + s(-1, 1)
        let tent = (center + axial + diag) * (1.0 / 16.0)
        out.setPixel(x: x, y: y, fine.pixel(x: x, y: y) * (1.0 - weight) + tent * weight)
      }
    }
    return out
  }
}
