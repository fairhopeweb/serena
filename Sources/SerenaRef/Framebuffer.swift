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

/// Single tightly-packed 8-bit RGBA pixel.
@frozen
public struct RGBA8Pixel: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var r: UInt8
  public var g: UInt8
  public var b: UInt8
  public var a: UInt8

  @inlinable
  public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
    self.r = r
    self.g = g
    self.b = b
    self.a = a
  }

  @inlinable public static var clear: Self { Self(r: 0, g: 0, b: 0, a: 0) }
  @inlinable public static var black: Self { Self(r: 0, g: 0, b: 0, a: 255) }
  @inlinable public static var white: Self { Self(r: 255, g: 255, b: 255, a: 255) }
}

private let srgbByteToLinearTable: [Float] = (0..<256).map { index in
  RGBA8Framebuffer.srgbToLinear(Float(index) / 255.0)
}

/// Tightly-packed RGBA8 CPU framebuffer with IEC 61966-2-1 sRGB conversion and premultiplied
/// source-over blending matching GPU `Rgba8UnormSrgb` and `Rgba8Unorm` targets.
public struct RGBA8Framebuffer: Sendable, Equatable {
  public let width: Int
  public let height: Int
  public var bytes: [UInt8]

  public init(width: Int, height: Int, clear: RGBA8Pixel = .clear) {
    precondition(width >= 0 && height >= 0, "Framebuffer dimensions must be non-negative")
    self.width = width
    self.height = height
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    if clear != .clear {
      var offset = 0
      while offset < buffer.count {
        buffer[offset] = clear.r
        buffer[offset + 1] = clear.g
        buffer[offset + 2] = clear.b
        buffer[offset + 3] = clear.a
        offset += 4
      }
    }
    self.bytes = buffer
  }

  public init(width: Int, height: Int, bytes: [UInt8]) {
    precondition(width >= 0 && height >= 0, "Framebuffer dimensions must be non-negative")
    precondition(
      bytes.count == width * height * 4,
      "RGBA8Framebuffer expects exactly width * height * 4 bytes"
    )
    self.width = width
    self.height = height
    self.bytes = bytes
  }

  public mutating func clear(to pixel: RGBA8Pixel) {
    if pixel == .clear {
      bytes = [UInt8](repeating: 0, count: width * height * 4)
      return
    }
    var offset = 0
    while offset < bytes.count {
      bytes[offset] = pixel.r
      bytes[offset + 1] = pixel.g
      bytes[offset + 2] = pixel.b
      bytes[offset + 3] = pixel.a
      offset += 4
    }
  }

  public mutating func clear(linear color: SIMD4<Float>, srgbEncode: Bool = true) {
    clear(to: srgbEncode ? Self.encodeSRGB(color) : Self.quantizeRaw(color))
  }

  @inlinable
  public func pixel(x: Int, y: Int) -> RGBA8Pixel {
    precondition(x >= 0 && x < width && y >= 0 && y < height, "Pixel coordinates out of bounds")
    let o = (y * width + x) * 4
    return RGBA8Pixel(r: bytes[o], g: bytes[o + 1], b: bytes[o + 2], a: bytes[o + 3])
  }

  @inlinable
  public mutating func setPixel(x: Int, y: Int, _ pixel: RGBA8Pixel) {
    precondition(x >= 0 && x < width && y >= 0 && y < height, "Pixel coordinates out of bounds")
    let o = (y * width + x) * 4
    bytes[o] = pixel.r
    bytes[o + 1] = pixel.g
    bytes[o + 2] = pixel.b
    bytes[o + 3] = pixel.a
  }

  public func linearPixel(x: Int, y: Int, srgbDecode: Bool = true) -> SIMD4<Float> {
    let px = pixel(x: x, y: y)
    if srgbDecode {
      return Self.decodeSRGB(px)
    }
    return SIMD4(
      Float(px.r) / 255.0,
      Float(px.g) / 255.0,
      Float(px.b) / 255.0,
      Float(px.a) / 255.0
    )
  }

  public mutating func setLinearPixel(
    x: Int,
    y: Int,
    _ color: SIMD4<Float>,
    srgbEncode: Bool = true
  ) {
    setPixel(x: x, y: y, srgbEncode ? Self.encodeSRGB(color) : Self.quantizeRaw(color))
  }

  /// Premultiplied source-over blend (`src + dst * (1 - src.a)`).
  ///
  /// When `srgbTarget` is `true`, mimics WebGPU `Rgba8UnormSrgb` linear-light blending; when
  /// `false`, mimics direct 8-bit `Rgba8Unorm` blending (`srgbBlend` mode).
  public mutating func blendOver(
    x: Int,
    y: Int,
    source: SIMD4<Float>,
    srgbTarget: Bool = true
  ) {
    guard source.x.isFinite && source.y.isFinite && source.z.isFinite && source.w.isFinite else {
      return
    }
    if source.w <= 0.0 && source.x <= 0.0 && source.y <= 0.0 && source.z <= 0.0 {
      return
    }
    let o = (y * width + x) * 4
    let alpha = min(max(source.w, 0.0), 1.0)
    if alpha >= 1.0 {
      let encoded = srgbTarget ? Self.encodeSRGB(source) : Self.quantizeRaw(source)
      bytes[o] = encoded.r
      bytes[o + 1] = encoded.g
      bytes[o + 2] = encoded.b
      bytes[o + 3] = encoded.a
      return
    }
    let keep = 1.0 - alpha
    if srgbTarget {
      let out = SIMD4(
        source.x + srgbByteToLinearTable[Int(bytes[o])] * keep,
        source.y + srgbByteToLinearTable[Int(bytes[o + 1])] * keep,
        source.z + srgbByteToLinearTable[Int(bytes[o + 2])] * keep,
        alpha + (Float(bytes[o + 3]) / 255.0) * keep
      )
      let encoded = Self.encodeSRGB(out)
      bytes[o] = encoded.r
      bytes[o + 1] = encoded.g
      bytes[o + 2] = encoded.b
      bytes[o + 3] = encoded.a
    } else {
      let sr = Self.quantizeSteps(source.x)
      let sg = Self.quantizeSteps(source.y)
      let sb = Self.quantizeSteps(source.z)
      let sa = Self.quantizeSteps(alpha)
      let stepKeep = 1.0 - sa / 255.0
      bytes[o] = Self.quantize255(sr + Float(bytes[o]) * stepKeep)
      bytes[o + 1] = Self.quantize255(sg + Float(bytes[o + 1]) * stepKeep)
      bytes[o + 2] = Self.quantize255(sb + Float(bytes[o + 2]) * stepKeep)
      bytes[o + 3] = Self.quantize255(sa + Float(bytes[o + 3]) * stepKeep)
    }
  }

  /// Destination-in alpha mask blend (`dst = dst * clamp(alpha, 0, 1)`).
  public mutating func blendDstIn(
    x: Int,
    y: Int,
    alpha: Float,
    srgbTarget: Bool = true
  ) {
    let a = alpha.isFinite ? min(max(alpha, 0.0), 1.0) : 0.0
    let o = (y * width + x) * 4
    if a <= 0.0 {
      bytes[o] = 0
      bytes[o + 1] = 0
      bytes[o + 2] = 0
      bytes[o + 3] = 0
      return
    }
    if a >= 1.0 {
      return
    }
    if srgbTarget {
      let dst = SIMD4(
        srgbByteToLinearTable[Int(bytes[o])],
        srgbByteToLinearTable[Int(bytes[o + 1])],
        srgbByteToLinearTable[Int(bytes[o + 2])],
        Float(bytes[o + 3]) / 255.0
      )
      let encoded = Self.encodeSRGB(dst * a)
      bytes[o] = encoded.r
      bytes[o + 1] = encoded.g
      bytes[o + 2] = encoded.b
      bytes[o + 3] = encoded.a
    } else {
      bytes[o] = Self.quantize255(Float(bytes[o]) * a)
      bytes[o + 1] = Self.quantize255(Float(bytes[o + 1]) * a)
      bytes[o + 2] = Self.quantize255(Float(bytes[o + 2]) * a)
      bytes[o + 3] = Self.quantize255(Float(bytes[o + 3]) * a)
    }
  }

  /// Extracts a cropped sub-rectangle clamped within `[0, width) × [0, height)`.
  public func cropped(x: Int, y: Int, width cropWidth: Int, height cropHeight: Int) -> Self {
    let x0 = min(max(x, 0), width)
    let y0 = min(max(y, 0), height)
    let x1 = min(max(x + cropWidth, x0), width)
    let y1 = min(max(y + cropHeight, y0), height)
    let outW = x1 - x0
    let outH = y1 - y0
    var result = Self(width: outW, height: outH)
    if outW == 0 || outH == 0 {
      return result
    }
    let rowBytes = outW * 4
    for row in 0..<outH {
      let srcStart = ((y0 + row) * width + x0) * 4
      let dstStart = row * rowBytes
      result.bytes.replaceSubrange(
        dstStart..<(dstStart + rowBytes),
        with: bytes[srcStart..<(srcStart + rowBytes)]
      )
    }
    return result
  }

  public static func linearToSRGB(_ linear: Float) -> Float {
    guard linear.isFinite else { return 0.0 }
    let v = min(max(linear, 0.0), 1.0)
    return v <= 0.0031308 ? (v * 12.92) : (1.055 * powf(v, 1.0 / 2.4) - 0.055)
  }

  public static func srgbToLinear(_ srgb: Float) -> Float {
    guard srgb.isFinite else { return 0.0 }
    let v = min(max(srgb, 0.0), 1.0)
    return v <= 0.04045 ? (v / 12.92) : powf((v + 0.055) / 1.055, 2.4)
  }

  public static func encodeSRGB(_ linear: SIMD4<Float>) -> RGBA8Pixel {
    RGBA8Pixel(
      r: quantizeByte(linearToSRGB(linear.x)),
      g: quantizeByte(linearToSRGB(linear.y)),
      b: quantizeByte(linearToSRGB(linear.z)),
      a: quantizeByte(linear.w)
    )
  }

  public static func decodeSRGB(_ pixel: RGBA8Pixel) -> SIMD4<Float> {
    SIMD4(
      srgbByteToLinearTable[Int(pixel.r)],
      srgbByteToLinearTable[Int(pixel.g)],
      srgbByteToLinearTable[Int(pixel.b)],
      Float(pixel.a) / 255.0
    )
  }

  public static func quantizeRaw(_ color: SIMD4<Float>) -> RGBA8Pixel {
    RGBA8Pixel(
      r: quantizeByte(color.x),
      g: quantizeByte(color.y),
      b: quantizeByte(color.z),
      a: quantizeByte(color.w)
    )
  }

  @inlinable
  public static func quantizeByte(_ value: Float) -> UInt8 {
    guard value.isFinite else { return 0 }
    return UInt8((min(max(value, 0.0), 1.0) * 255.0).rounded(.toNearestOrEven))
  }

  @inlinable
  static func quantize255(_ value: Float) -> UInt8 {
    guard value.isFinite else { return 0 }
    return UInt8(min(max(value, 0.0), 255.0).rounded(.toNearestOrEven))
  }

  private static func quantizeSteps(_ value: Float) -> Float {
    guard value.isFinite else { return 0.0 }
    return min(max(value * 255.0, 0.0), 255.0).rounded(.toNearestOrEven)
  }
}

/// Premultiplied linear `SIMD4<Float>` intermediate framebuffer for isolated `Layer`/`LayerEnd`
/// targets, `LayerBlur` Gaussian passes, and `BackdropBlur` dual-filter pyramids.
public struct LinearFramebuffer: Sendable, Equatable {
  public let width: Int
  public let height: Int
  public var pixels: [SIMD4<Float>]

  public init(width: Int, height: Int, clear: SIMD4<Float> = .zero) {
    precondition(width >= 0 && height >= 0, "LinearFramebuffer dimensions must be non-negative")
    self.width = width
    self.height = height
    self.pixels = [SIMD4<Float>](repeating: clear, count: width * height)
  }

  public mutating func clear(to color: SIMD4<Float> = .zero) {
    pixels = [SIMD4<Float>](repeating: color, count: width * height)
  }

  @inlinable
  public func pixel(x: Int, y: Int) -> SIMD4<Float> {
    pixels[y * width + x]
  }

  @inlinable
  public mutating func setPixel(x: Int, y: Int, _ color: SIMD4<Float>) {
    pixels[y * width + x] = color
  }

  @inlinable
  public func clampedPixel(x: Int, y: Int) -> SIMD4<Float> {
    guard width > 0 && height > 0 else { return .zero }
    return pixels[min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)]
  }

  @inlinable
  public func zeroExtendedPixel(x: Int, y: Int, saturateUnit: Bool = false) -> SIMD4<Float> {
    guard x >= 0 && x < width && y >= 0 && y < height else { return .zero }
    let c = pixels[y * width + x]
    return saturateUnit ? c.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 1.0)) : c
  }

  @inlinable
  public mutating func blendOver(x: Int, y: Int, source: SIMD4<Float>, additive: Bool = false) {
    guard source.x.isFinite && source.y.isFinite && source.z.isFinite && source.w.isFinite else {
      return
    }
    let idx = y * width + x
    if additive {
      pixels[idx] += source
      return
    }
    if source.w <= 0.0 && source.x <= 0.0 && source.y <= 0.0 && source.z <= 0.0 {
      return
    }
    let keep = 1.0 - min(max(source.w, 0.0), 1.0)
    pixels[idx] = source + pixels[idx] * keep
  }

  /// Destination-in alpha mask blend (`dst = dst * clamp(alpha, 0, 1)`).
  @inlinable
  public mutating func blendDstIn(x: Int, y: Int, alpha: Float) {
    let a = alpha.isFinite ? min(max(alpha, 0.0), 1.0) : 0.0
    pixels[y * width + x] *= a
  }

  public func sampleBilinearUV(
    u: Float,
    v: Float,
    clampToEdge: Bool = true,
    saturateUnit: Bool = false
  ) -> SIMD4<Float> {
    guard width > 0 && height > 0 else { return .zero }
    return sampleBilinearPixel(
      x: u * Float(width) - 0.5,
      y: v * Float(height) - 0.5,
      clampToEdge: clampToEdge,
      saturateUnit: saturateUnit
    )
  }

  public func sampleBilinearPixel(
    x: Float,
    y: Float,
    clampToEdge: Bool = true,
    saturateUnit: Bool = false
  ) -> SIMD4<Float> {
    guard width > 0 && height > 0 && x.isFinite && y.isFinite else { return .zero }
    let fx0 = x.rounded(.down)
    let fy0 = y.rounded(.down)
    let tx = x - fx0
    let ty = y - fy0
    if !clampToEdge
      && (fx0 < -2.0 || fy0 < -2.0 || fx0 > Float(width) + 1.0 || fy0 > Float(height) + 1.0)
    {
      return .zero
    }
    let x0 = UberSDF.clampedInt(fx0, min: -2, max: width + 1)
    let y0 = UberSDF.clampedInt(fy0, min: -2, max: height + 1)

    func fetch(_ ix: Int, _ iy: Int) -> SIMD4<Float> {
      if clampToEdge {
        let c = clampedPixel(x: ix, y: iy)
        return saturateUnit ? c.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 1.0)) : c
      }
      return zeroExtendedPixel(x: ix, y: iy, saturateUnit: saturateUnit)
    }

    let top = fetch(x0, y0) * (1.0 - tx) + fetch(x0 + 1, y0) * tx
    let bot = fetch(x0, y0 + 1) * (1.0 - tx) + fetch(x0 + 1, y0 + 1) * tx
    return top * (1.0 - ty) + bot * ty
  }

  public func toRGBA8(srgbEncode: Bool = true) -> RGBA8Framebuffer {
    var out = RGBA8Framebuffer(width: width, height: height)
    for y in 0..<height {
      for x in 0..<width {
        let c = pixel(x: x, y: y)
        out.setPixel(
          x: x,
          y: y,
          srgbEncode ? RGBA8Framebuffer.encodeSRGB(c) : RGBA8Framebuffer.quantizeRaw(c)
        )
      }
    }
    return out
  }

  public static func fromRGBA8(_ framebuffer: RGBA8Framebuffer, srgbDecode: Bool = true) -> Self {
    var out = Self(width: framebuffer.width, height: framebuffer.height)
    for y in 0..<framebuffer.height {
      for x in 0..<framebuffer.width {
        out.setPixel(x: x, y: y, framebuffer.linearPixel(x: x, y: y, srgbDecode: srgbDecode))
      }
    }
    return out
  }
}

/// Exact pixel-diff oracle comparing two `RGBA8Framebuffer` images for GPU/CPU parity testing.
public struct PixelDiff: Sendable, Equatable {
  public let width: Int
  public let height: Int
  public let maxChannelDelta: UInt8
  public let mismatchedPixels: Int
  public let totalPixels: Int
  public let meanAbsError: Double
  public let psnr: Double
  private let absDeltas: [UInt8]

  public static func compare(
    _ lhs: RGBA8Framebuffer,
    _ rhs: RGBA8Framebuffer,
    channelTolerance: UInt8 = 0
  ) -> Self {
    precondition(
      lhs.width == rhs.width && lhs.height == rhs.height,
      "PixelDiff requires framebuffers with matching dimensions"
    )
    let count = lhs.bytes.count
    var maxDelta: UInt8 = 0
    var mismatched = 0
    var absSum: UInt64 = 0
    var sqSum: UInt64 = 0
    var deltas = [UInt8](repeating: 0, count: count)

    var o = 0
    while o < count {
      let dr = absDiff(lhs.bytes[o], rhs.bytes[o])
      let dg = absDiff(lhs.bytes[o + 1], rhs.bytes[o + 1])
      let db = absDiff(lhs.bytes[o + 2], rhs.bytes[o + 2])
      let da = absDiff(lhs.bytes[o + 3], rhs.bytes[o + 3])
      deltas[o] = dr
      deltas[o + 1] = dg
      deltas[o + 2] = db
      deltas[o + 3] = da

      let pixelMax = max(max(dr, dg), max(db, da))
      if pixelMax > maxDelta {
        maxDelta = pixelMax
      }
      if pixelMax > channelTolerance {
        mismatched += 1
      }
      let idr = UInt64(dr)
      let idg = UInt64(dg)
      let idb = UInt64(db)
      let ida = UInt64(da)
      absSum += idr + idg + idb + ida
      sqSum += idr * idr + idg * idg + idb * idb + ida * ida
      o += 4
    }

    let channels = max(Double(count), 1.0)
    let mse = Double(sqSum) / channels
    let psnrValue: Double = mse == 0.0 ? .infinity : 10.0 * log10((255.0 * 255.0) / mse)
    return Self(
      width: lhs.width,
      height: lhs.height,
      maxChannelDelta: maxDelta,
      mismatchedPixels: mismatched,
      totalPixels: lhs.width * lhs.height,
      meanAbsError: Double(absSum) / channels,
      psnr: psnrValue,
      absDeltas: deltas
    )
  }

  /// Generates a visual diff image: exact matches are black, mismatches scaled by `amplification`.
  public func diffImage(amplification: Int = 4) -> RGBA8Framebuffer {
    let scale = max(amplification, 1)
    var out = RGBA8Framebuffer(width: width, height: height, clear: .black)
    var o = 0
    while o < absDeltas.count {
      let dr = Int(absDeltas[o])
      let dg = Int(absDeltas[o + 1])
      let db = Int(absDeltas[o + 2])
      let da = Int(absDeltas[o + 3])
      if dr != 0 || dg != 0 || db != 0 || da != 0 {
        out.bytes[o] = UInt8(min(max(dr, da) * scale, 255))
        out.bytes[o + 1] = UInt8(min(dg * scale, 255))
        out.bytes[o + 2] = UInt8(min(max(db, da) * scale, 255))
        out.bytes[o + 3] = 255
      }
      o += 4
    }
    return out
  }

  private static func absDiff(_ a: UInt8, _ b: UInt8) -> UInt8 {
    a >= b ? (a - b) : (b - a)
  }
}
