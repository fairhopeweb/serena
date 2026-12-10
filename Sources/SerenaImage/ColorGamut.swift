public import SerenaRef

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

/// Row-major 3×3 color conversion matrix.
@frozen
public struct Matrix3x3: BitwiseCopyable, Sendable, Equatable {
  public var m00: Float
  public var m01: Float
  public var m02: Float
  public var m10: Float
  public var m11: Float
  public var m12: Float
  public var m20: Float
  public var m21: Float
  public var m22: Float

  public static let identity = Matrix3x3(
    m00: 1, m01: 0, m02: 0,
    m10: 0, m11: 1, m12: 0,
    m20: 0, m21: 0, m22: 1
  )

  public init(
    m00: Float, m01: Float, m02: Float,
    m10: Float, m11: Float, m12: Float,
    m20: Float, m21: Float, m22: Float
  ) {
    self.m00 = m00
    self.m01 = m01
    self.m02 = m02
    self.m10 = m10
    self.m11 = m11
    self.m12 = m12
    self.m20 = m20
    self.m21 = m21
    self.m22 = m22
  }

  public func multiply(_ v: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3<Float>(
      m00 * v.x + m01 * v.y + m02 * v.z,
      m10 * v.x + m11 * v.y + m12 * v.z,
      m20 * v.x + m21 * v.y + m22 * v.z
    )
  }

  public func multiplied(by rhs: Matrix3x3) -> Matrix3x3 {
    Matrix3x3(
      m00: m00 * rhs.m00 + m01 * rhs.m10 + m02 * rhs.m20,
      m01: m00 * rhs.m01 + m01 * rhs.m11 + m02 * rhs.m21,
      m02: m00 * rhs.m02 + m01 * rhs.m12 + m02 * rhs.m22,
      m10: m10 * rhs.m00 + m11 * rhs.m10 + m12 * rhs.m20,
      m11: m10 * rhs.m01 + m11 * rhs.m11 + m12 * rhs.m21,
      m12: m10 * rhs.m02 + m11 * rhs.m12 + m12 * rhs.m22,
      m20: m20 * rhs.m00 + m21 * rhs.m10 + m22 * rhs.m20,
      m21: m20 * rhs.m01 + m21 * rhs.m11 + m22 * rhs.m21,
      m22: m20 * rhs.m02 + m21 * rhs.m12 + m22 * rhs.m22
    )
  }

  public func inverted() -> Matrix3x3? {
    let a = Double(m00)
    let b = Double(m01)
    let c = Double(m02)
    let d = Double(m10)
    let e = Double(m11)
    let f = Double(m12)
    let g = Double(m20)
    let h = Double(m21)
    let i = Double(m22)

    let c00 = e * i - f * h
    let c01 = -(d * i - f * g)
    let c02 = d * h - e * g
    let det = a * c00 + b * c01 + c * c02
    guard det.isFinite && abs(det) > 1e-12 else { return nil }
    let inv = 1.0 / det
    return Matrix3x3(
      m00: Float(c00 * inv),
      m01: Float(-(b * i - c * h) * inv),
      m02: Float((b * f - c * e) * inv),
      m10: Float(c01 * inv),
      m11: Float((a * i - c * g) * inv),
      m12: Float(-(a * f - c * d) * inv),
      m20: Float(c02 * inv),
      m21: Float(-(a * h - b * g) * inv),
      m22: Float((a * e - b * d) * inv)
    )
  }

  /// Derives a linear RGB -> CIE XYZ matrix from CIE 1931 `(x, y)` primaries and white point.
  public static func rgbToXYZ(
    red: SIMD2<Float>,
    green: SIMD2<Float>,
    blue: SIMD2<Float>,
    white: SIMD2<Float>
  ) -> Matrix3x3? {
    guard red.y > 1e-6 && green.y > 1e-6 && blue.y > 1e-6 && white.y > 1e-6 else {
      return nil
    }
    let xr = red.x / red.y
    let zr = (1 - red.x - red.y) / red.y
    let xg = green.x / green.y
    let zg = (1 - green.x - green.y) / green.y
    let xb = blue.x / blue.y
    let zb = (1 - blue.x - blue.y) / blue.y
    let xw = white.x / white.y
    let zw = (1 - white.x - white.y) / white.y

    let primaries = Matrix3x3(
      m00: xr, m01: xg, m02: xb,
      m10: 1, m11: 1, m12: 1,
      m20: zr, m21: zg, m22: zb
    )
    guard let invP = primaries.inverted() else { return nil }
    let s = invP.multiply(SIMD3<Float>(xw, 1, zw))
    guard s.x.isFinite && s.y.isFinite && s.z.isFinite else { return nil }
    return Matrix3x3(
      m00: s.x * xr, m01: s.y * xg, m02: s.z * xb,
      m10: s.x, m11: s.y, m12: s.z,
      m20: s.x * zr, m21: s.y * zg, m22: s.z * zb
    )
  }

  /// Bradford chromatic adaptation matrix mapping CIE XYZ from `sourceWhite` to `destWhite`.
  public static func bradfordAdaptation(
    from sourceWhite: SIMD3<Float>,
    to destWhite: SIMD3<Float>
  ) -> Matrix3x3 {
    let bfd = Matrix3x3(
      m00: 0.8951, m01: 0.2664, m02: -0.1614,
      m10: -0.7502, m11: 1.7135, m12: 0.0367,
      m20: 0.0389, m21: -0.0685, m22: 1.0296
    )
    guard let invBfd = bfd.inverted() else { return .identity }
    let srcCone = bfd.multiply(sourceWhite)
    let dstCone = bfd.multiply(destWhite)
    guard abs(srcCone.x) > 1e-6 && abs(srcCone.y) > 1e-6 && abs(srcCone.z) > 1e-6 else {
      return .identity
    }
    let scale = Matrix3x3(
      m00: dstCone.x / srcCone.x, m01: 0, m02: 0,
      m10: 0, m11: dstCone.y / srcCone.y, m12: 0,
      m20: 0, m21: 0, m22: dstCone.z / srcCone.z
    )
    return invBfd.multiplied(by: scale).multiplied(by: bfd)
  }
}

/// Electro-optical / opto-electronic transfer function for RGB color channels.
public enum TransferCurve: Sendable, Equatable {
  case linear
  case srgb
  case bt2020
  case gamma(Float)
  /// ICC `para` parametric transfer curve (types 0–4):
  /// `y = (a * x + b)^g + e` for `x >= d`, else `c * x + f`.
  case parametric(g: Float, a: Float, b: Float, c: Float, d: Float, e: Float, f: Float)
  /// ICC `curv` 1D lookup table with entries normalized to `[0, 1]`.
  case lut([Float])

  /// Evaluates the EOTF (encoded `[0, 1]` -> linear light).
  public func toLinear(_ value: Float) -> Float {
    guard value.isFinite else { return 0 }
    let x = min(max(value, 0), 1)
    switch self {
    case .linear:
      return x
    case .srgb:
      return x <= 0.04045 ? (x / 12.92) : powf((x + 0.055) / 1.055, 2.4)
    case .bt2020:
      let alpha: Float = 1.0992968
      let beta: Float = 0.018053968
      return x < 4.5 * beta ? (x / 4.5) : powf((x + alpha - 1.0) / alpha, 1.0 / 0.45)
    case .gamma(let g):
      guard g.isFinite && g > 0 else { return x }
      return powf(x, g)
    case .parametric(let g, let a, let b, let c, let d, let e, let f):
      let result: Float
      if x >= d {
        let base = max(a * x + b, 0)
        result = powf(base, g) + e
      } else {
        result = c * x + f
      }
      return result.isFinite ? max(result, 0) : 0
    case .lut(let table):
      return evalLUT(table, at: x)
    }
  }

  /// Evaluates the inverse transfer curve (linear light -> encoded).
  public func fromLinear(_ value: Float, clamp: Bool = true) -> Float {
    guard value.isFinite else { return 0 }
    let v = clamp ? min(max(value, 0), 1) : value
    switch self {
    case .linear:
      return v
    case .srgb:
      let s = min(max(v, 0), 1)
      return s <= 0.0031308 ? (s * 12.92) : (1.055 * powf(s, 1.0 / 2.4) - 0.055)
    case .bt2020:
      let alpha: Float = 1.0992968
      let beta: Float = 0.018053968
      let s = min(max(v, 0), 1)
      return s < beta ? (4.5 * s) : (alpha * powf(s, 0.45) - (alpha - 1.0))
    case .gamma(let g):
      guard g.isFinite && g > 1e-6 else { return min(max(v, 0), 1) }
      return powf(min(max(v, 0), 1), 1.0 / g)
    case .parametric, .lut:
      return invertMonotonic(target: min(max(v, 0), 1))
    }
  }

  private func evalLUT(_ table: [Float], at x: Float) -> Float {
    guard !table.isEmpty else { return x }
    if table.count == 1 {
      let val = table[0]
      return val.isFinite ? min(max(val, 0), 1) : 0
    }
    let scaled = x * Float(table.count - 1)
    let lo = min(max(Int(scaled), 0), table.count - 1)
    let hi = min(lo + 1, table.count - 1)
    let frac = scaled - Float(lo)
    let val = table[lo] * (1.0 - frac) + table[hi] * frac
    return val.isFinite ? min(max(val, 0), 1) : 0
  }

  private func invertMonotonic(target: Float) -> Float {
    var lo: Float = 0
    var hi: Float = 1
    for _ in 0..<20 {
      let mid = 0.5 * (lo + hi)
      if toLinear(mid) < target {
        lo = mid
      } else {
        hi = mid
      }
    }
    return 0.5 * (lo + hi)
  }
}

/// Matrix + TRC RGB color space profile relative to the CIE 1931 D65 white point.
public struct ColorSpaceProfile: Sendable, Equatable {
  public static let d65WhiteXYZ = SIMD3<Float>(0.95045593, 1.0, 1.08905775)
  public static let d50WhiteXYZ = SIMD3<Float>(0.96420288, 1.0, 0.82490540)

  public let name: String
  public let toXYZD65: Matrix3x3
  public let fromXYZD65: Matrix3x3
  public let redTRC: TransferCurve
  public let greenTRC: TransferCurve
  public let blueTRC: TransferCurve
  public let isExtendedRange: Bool

  public init(
    name: String,
    toXYZD65: Matrix3x3,
    fromXYZD65: Matrix3x3,
    redTRC: TransferCurve,
    greenTRC: TransferCurve,
    blueTRC: TransferCurve,
    isExtendedRange: Bool = false
  ) {
    self.name = name
    self.toXYZD65 = toXYZD65
    self.fromXYZD65 = fromXYZD65
    self.redTRC = redTRC
    self.greenTRC = greenTRC
    self.blueTRC = blueTRC
    self.isExtendedRange = isExtendedRange
  }

  /// Standard IEC 61966-2-1 sRGB color space.
  public static let srgb: ColorSpaceProfile = makeStandard(
    name: "sRGB",
    red: SIMD2(0.6400, 0.3300),
    green: SIMD2(0.3000, 0.6000),
    blue: SIMD2(0.1500, 0.0600),
    white: SIMD2(0.3127, 0.3290),
    trc: .srgb,
    extended: false
  )

  /// Apple Display P3 (D65 white point, P3 primaries, sRGB transfer curve).
  public static let displayP3: ColorSpaceProfile = makeStandard(
    name: "Display P3",
    red: SIMD2(0.6800, 0.3200),
    green: SIMD2(0.2650, 0.6900),
    blue: SIMD2(0.1500, 0.0600),
    white: SIMD2(0.3127, 0.3290),
    trc: .srgb,
    extended: false
  )

  /// ITU-R BT.2020 wide-gamut RGB color space.
  public static let bt2020: ColorSpaceProfile = makeStandard(
    name: "BT.2020",
    red: SIMD2(0.7080, 0.2920),
    green: SIMD2(0.1700, 0.7970),
    blue: SIMD2(0.1310, 0.0460),
    white: SIMD2(0.3127, 0.3290),
    trc: .bt2020,
    extended: false
  )

  /// Unclamped linear sRGB (scRGB / EDR working space for `RGBA16Float` pipelines).
  public static let extendedLinearSRGB: ColorSpaceProfile = makeStandard(
    name: "Extended Linear sRGB",
    red: SIMD2(0.6400, 0.3300),
    green: SIMD2(0.3000, 0.6000),
    blue: SIMD2(0.1500, 0.0600),
    white: SIMD2(0.3127, 0.3290),
    trc: .linear,
    extended: true
  )

  internal static func makeStandard(
    name: String,
    red: SIMD2<Float>,
    green: SIMD2<Float>,
    blue: SIMD2<Float>,
    white: SIMD2<Float>,
    trc: TransferCurve,
    extended: Bool
  ) -> ColorSpaceProfile {
    let toXYZ =
      Matrix3x3.rgbToXYZ(red: red, green: green, blue: blue, white: white) ?? .identity
    let fromXYZ = toXYZ.inverted() ?? .identity
    return ColorSpaceProfile(
      name: name,
      toXYZD65: toXYZ,
      fromXYZD65: fromXYZ,
      redTRC: trc,
      greenTRC: trc,
      blueTRC: trc,
      isExtendedRange: extended
    )
  }
}

/// Converts `RGBA8Framebuffer` images and RGB pixels between Display P3, BT.2020, custom ICC,
/// sRGB, and extended linear sRGB color spaces with NaN-free clamping.
public enum ColorGamutConverter {
  /// Converts a single normalized RGB triplet from `source` to `destination`.
  public static func convertPixel(
    _ rgb: SIMD3<Float>,
    from source: ColorSpaceProfile,
    to destination: ColorSpaceProfile
  ) -> SIMD3<Float> {
    if source == destination {
      return sanitize(rgb, clamp: !destination.isExtendedRange)
    }
    let linearSrc = SIMD3<Float>(
      source.redTRC.toLinear(rgb.x),
      source.greenTRC.toLinear(rgb.y),
      source.blueTRC.toLinear(rgb.z)
    )
    let transform = destination.fromXYZD65.multiplied(by: source.toXYZD65)
    let linearDst = transform.multiply(linearSrc)
    let clamp = !destination.isExtendedRange
    return sanitize(
      SIMD3<Float>(
        destination.redTRC.fromLinear(linearDst.x, clamp: clamp),
        destination.greenTRC.fromLinear(linearDst.y, clamp: clamp),
        destination.blueTRC.fromLinear(linearDst.z, clamp: clamp)
      ),
      clamp: clamp
    )
  }

  /// Converts an `RGBA8Framebuffer` from `source` color space into `destination` (default `.srgb`),
  /// preserving alpha and clamping cleanly with zero NaNs.
  public static func convert(
    _ framebuffer: RGBA8Framebuffer,
    from source: ColorSpaceProfile,
    to destination: ColorSpaceProfile = .srgb
  ) -> RGBA8Framebuffer {
    if source == destination { return framebuffer }
    let transform = destination.fromXYZD65.multiplied(by: source.toXYZD65)
    let clamp = !destination.isExtendedRange
    var rLUT = [Float](repeating: 0, count: 256)
    var gLUT = [Float](repeating: 0, count: 256)
    var bLUT = [Float](repeating: 0, count: 256)
    for i in 0..<256 {
      let f = Float(i) / 255.0
      rLUT[i] = source.redTRC.toLinear(f)
      gLUT[i] = source.greenTRC.toLinear(f)
      bLUT[i] = source.blueTRC.toLinear(f)
    }

    var out = framebuffer.bytes
    let count = framebuffer.width * framebuffer.height
    for p in 0..<count {
      let base = p * 4
      let linSrc = SIMD3<Float>(
        rLUT[Int(out[base])],
        gLUT[Int(out[base + 1])],
        bLUT[Int(out[base + 2])]
      )
      let linDst = transform.multiply(linSrc)
      let encR = destination.redTRC.fromLinear(linDst.x, clamp: clamp)
      let encG = destination.greenTRC.fromLinear(linDst.y, clamp: clamp)
      let encB = destination.blueTRC.fromLinear(linDst.z, clamp: clamp)
      out[base] = quantizeByte(encR)
      out[base + 1] = quantizeByte(encG)
      out[base + 2] = quantizeByte(encB)
    }
    return RGBA8Framebuffer(width: framebuffer.width, height: framebuffer.height, bytes: out)
  }

  /// Converts an `RGBA8Framebuffer` from `source` into a linear `LinearFramebuffer` in
  /// `destination` (default `.extendedLinearSRGB`, preserving out-of-sRGB-gamut values for EDR).
  public static func convertToLinear(
    _ framebuffer: RGBA8Framebuffer,
    from source: ColorSpaceProfile,
    to destination: ColorSpaceProfile = .extendedLinearSRGB
  ) -> LinearFramebuffer {
    let transform = destination.fromXYZD65.multiplied(by: source.toXYZD65)
    let clamp = !destination.isExtendedRange
    var rLUT = [Float](repeating: 0, count: 256)
    var gLUT = [Float](repeating: 0, count: 256)
    var bLUT = [Float](repeating: 0, count: 256)
    for i in 0..<256 {
      let f = Float(i) / 255.0
      rLUT[i] = source.redTRC.toLinear(f)
      gLUT[i] = source.greenTRC.toLinear(f)
      bLUT[i] = source.blueTRC.toLinear(f)
    }

    let count = framebuffer.width * framebuffer.height
    var pixels = [SIMD4<Float>](repeating: .zero, count: count)
    for p in 0..<count {
      let base = p * 4
      let linSrc = SIMD3<Float>(
        rLUT[Int(framebuffer.bytes[base])],
        gLUT[Int(framebuffer.bytes[base + 1])],
        bLUT[Int(framebuffer.bytes[base + 2])]
      )
      let dst = sanitize(transform.multiply(linSrc), clamp: clamp)
      let alpha = Float(framebuffer.bytes[base + 3]) / 255.0
      pixels[p] = SIMD4<Float>(dst.x, dst.y, dst.z, alpha)
    }
    var fb = LinearFramebuffer(width: framebuffer.width, height: framebuffer.height)
    fb.pixels = pixels
    return fb
  }

  private static func sanitize(_ v: SIMD3<Float>, clamp: Bool) -> SIMD3<Float> {
    let rx = v.x.isFinite ? v.x : 0
    let ry = v.y.isFinite ? v.y : 0
    let rz = v.z.isFinite ? v.z : 0
    if !clamp { return SIMD3(rx, ry, rz) }
    return SIMD3(min(max(rx, 0), 1), min(max(ry, 0), 1), min(max(rz, 0), 1))
  }

  private static func quantizeByte(_ value: Float) -> UInt8 {
    guard value.isFinite else { return 0 }
    if value <= 0 { return 0 }
    if value >= 1 { return 255 }
    return UInt8(value * 255.0 + 0.5)
  }
}
